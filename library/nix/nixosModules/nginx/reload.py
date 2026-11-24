# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

"""Reload nginx, or upgrade it when --binary points to another binary.

To reload, SIGHUP the master. To upgrade, SIGUSR2 makes the master exec its
argv[0] with the listening sockets inherited, then SIGQUIT makes the old
master finish its requests and exit. A child process stays until the old
master exits, and terminates nginx when the new master exits first.
"""

import os
import select
import signal
import subprocess
import time
from pathlib import Path
from typing import NamedTuple, Self

import click

PROC = Path("/proc")
CGROUP_ROOT = Path("/sys/fs/cgroup")
POLL_INTERVAL_SEC = 0.5
MASTER_TITLE_PREFIX = "nginx: master process "


@click.command()
@click.option(
    "--binary",
    required=True,
    type=click.Path(exists=True, dir_okay=False, path_type=Path),
    help="The path nginx was started with, i.e. its argv[0].",
)
@click.option(
    "--config",
    required=True,
    type=click.Path(exists=True, dir_okay=False, path_type=Path),
)
@click.option(
    "--pid-file",
    required=True,
    type=click.Path(dir_okay=False, path_type=Path),
)
@click.option(
    "--start-timeout",
    type=click.FloatRange(min=0),
    default=30.0,
    show_default=True,
    help="Seconds to wait for the new master.",
)
@click.option(
    "--drain-timeout",
    type=click.FloatRange(min=0),
    required=True,
    help=(
        "Seconds to wait for the old master of a previous upgrade to finish "
        "its requests."
    ),
)
@click.option(
    "--stopping-file",
    required=True,
    type=click.Path(dir_okay=False, path_type=Path),
    help="The file that exists once nginx is being stopped.",
)
def main(
    binary: Path,
    config: Path,
    pid_file: Path,
    start_timeout: float,
    drain_timeout: float,
    stopping_file: Path,
) -> None:
    new_bin = binary.resolve(strict=True)
    try:
        master = Process.from_pid_file(path=pid_file)
    except (OSError, ValueError) as error:
        raise click.ClickException(
            f"cannot find the master process from {pid_file}: {error}, "
            "nginx was not signaled"
        )
    command = f"{binary} -c {config}"
    if not master.started_as(command=command):
        raise click.ClickException(
            f"master process {master.pid} was not started as `{command}` "
            f"but as {master.cmdline!r}. This is expected on the first "
            "deploy that changes how nginx.service starts: a reload does "
            "not start nginx again, so the master from before the deploy "
            f"still runs. This master does not read {config} on a reload "
            "and it cannot change its binary. nginx was not signaled. "
            "Restart nginx.service to complete the migration."
        )
    check_config(binary=new_bin, config=config)
    if master.exe == new_bin:
        click.echo(f"reloading master process {master.pid}")
        master.send_signal(signum=signal.SIGHUP)
        return

    oldbin_pid_file = pid_file.with_name(f"{pid_file.name}.oldbin")
    wait_for_previous_upgrade(
        oldbin_pid_file=oldbin_pid_file,
        master=master,
        timeout=drain_timeout,
    )

    click.echo(
        f"upgrading master process {master.pid} "
        f"from {master.exe} to {new_bin}"
    )
    master.send_signal(signum=signal.SIGUSR2)
    new_master = wait_for_new_master(
        pid_file=pid_file, old_master=master, timeout=start_timeout
    )
    if new_master.exe != new_bin:
        new_master.send_signal(signum=signal.SIGQUIT)
        raise click.ClickException(
            f"new master process {new_master.pid} runs {new_master.exe} "
            f"instead of {new_bin}, stopped it, {master.exe} stays in place"
        )

    master.send_signal(signum=signal.SIGQUIT)
    click.echo(
        f"master process {new_master.pid} runs {new_bin}, "
        f"master process {master.pid} finishes its requests"
    )
    watch_drain(
        old_master=master,
        new_master=new_master,
        stopping_file=stopping_file,
    )


class Process(NamedTuple):
    pid: int
    pidfd: int
    exe: Path
    cgroup: str
    # The arguments, separated with spaces:
    cmdline: str

    @classmethod
    def from_pid_file(cls, path: Path) -> Self:
        return cls.from_pid(pid=int(path.read_text()))

    # Raise ProcessLookupError when the process does not exist.
    @classmethod
    def from_pid(cls, pid: int) -> Self:
        pidfd = os.pidfd_open(pid)
        proc_dir = PROC / str(pid)
        try:
            exe = (proc_dir / "exe").readlink()
            cgroup = (proc_dir / "cgroup").read_text()
            cmdline = (proc_dir / "cmdline").read_bytes()
        except FileNotFoundError as error:
            raise ProcessLookupError(f"process {pid} exited") from error
        arguments = cmdline.rstrip(b"\0").replace(b"\0", b" ")
        process = cls(
            pid=pid,
            pidfd=pidfd,
            exe=exe,
            cgroup=cgroup,
            cmdline=arguments.decode(errors="replace"),
        )
        # Else the process exited, and /proc/{pid} could be another process:
        if process.wait(timeout=0):
            raise ProcessLookupError(f"process {pid} exited")
        return process

    # A master started with another argv[0] execs that one on SIGUSR2, and
    # nginx ignores SIGUSR2 when its config does not make it daemonize.
    def started_as(self, command: str) -> bool:
        # Once it wrote its PID file, the master replaces its arguments with
        # a title that ends with them:
        return self.cmdline.removeprefix(MASTER_TITLE_PREFIX) == command

    def send_signal(self, signum: signal.Signals) -> None:
        signal.pidfd_send_signal(self.pidfd, signum)

    # Return True when the process exited before the timeout.
    def wait(self, timeout: float) -> bool:
        poller = select.poll()
        poller.register(self.pidfd, select.POLLIN)
        return len(poller.poll(timeout * 1000)) > 0


def wait_for_previous_upgrade(
    oldbin_pid_file: Path, master: Process, timeout: float
) -> None:
    try:
        old_master = Process.from_pid_file(path=oldbin_pid_file)
    except (FileNotFoundError, ProcessLookupError):
        return
    # The file is stale and its PID is now used by an unrelated process:
    if old_master.cgroup != master.cgroup:
        return

    click.echo(
        f"waiting up to {timeout}s for master process {old_master.pid} "
        "of the previous upgrade to finish its requests"
    )
    if not old_master.wait(timeout=timeout):
        raise click.ClickException(
            f"master process {old_master.pid} from {oldbin_pid_file} "
            f"still runs after {timeout}s, nginx refuses to upgrade until "
            "it exits"
        )


def check_config(binary: Path, config: Path) -> None:
    command = [str(binary), "-c", str(config), "-t"]
    if subprocess.run(command).returncode != 0:
        msg = f"{binary} rejects {config}, nginx was not signaled"
        raise click.ClickException(msg)


# Return the new master once it wrote its PID file.
def wait_for_new_master(
    pid_file: Path, old_master: Process, timeout: float
) -> Process:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        # The file is missing, or empty, until the new master writes it:
        try:
            pid = int(pid_file.read_text())
        except (FileNotFoundError, ValueError):
            pass
        else:
            if pid != old_master.pid:
                try:
                    return Process.from_pid(pid=pid)
                except ProcessLookupError:
                    msg = f"new master process {pid} exited during the upgrade"
                    raise click.ClickException(msg)
        if old_master.wait(timeout=POLL_INTERVAL_SEC):
            msg = f"master process {old_master.pid} exited during the upgrade"
            raise click.ClickException(msg)

    raise click.ClickException(
        f"no new master process after {timeout}s, {old_master.exe} stays "
        "in place, see the nginx error log"
    )


# The new master is not a child of systemd until the old master exits: when
# it exits first, systemd does not notice, and nginx.service stays active
# with workers and no master. Then terminate nginx.service from a process
# that outlives the reload, so that systemd restarts nginx.
def watch_drain(
    old_master: Process, new_master: Process, stopping_file: Path
) -> None:
    if os.fork() != 0:
        return

    poller = select.poll()
    poller.register(old_master.pidfd, select.POLLIN)
    poller.register(new_master.pidfd, select.POLLIN)
    poller.poll()
    if old_master.wait(timeout=0):
        os._exit(0)
    # The new master exited because nginx.service stops:
    if stopping_file.exists():
        os._exit(0)

    # systemd reads the prefix as the "err" log level:
    click.echo(
        f"<3>new master process {new_master.pid} exited while master "
        f"process {old_master.pid} finishes its requests, terminating all "
        "the nginx processes and their requests for systemd to restart nginx",
        err=True,
    )
    terminate_cgroup(cgroup=old_master.cgroup)
    os._exit(1)


# systemd restarts the unit once its cgroup is empty, with the result
# "success": it does not see the exit of the new master because the new
# master is a child of the old master, and systemd only gets the exit status
# of its own children. The "err" log line is the only report of the failure.
def terminate_cgroup(cgroup: str) -> None:
    # With cgroup v2, /proc/{pid}/cgroup is `0::/system.slice/nginx.service`:
    prefix = "0::/"
    if not cgroup.startswith(prefix):
        click.echo(
            f"<3>cannot terminate the nginx processes, {cgroup.strip()!r} "
            "from /proc is not a cgroup v2 path",
            err=True,
        )
        return
    procs = CGROUP_ROOT / cgroup.strip().removeprefix(prefix) / "cgroup.procs"
    for pid in map(int, procs.read_text().split()):
        if pid == os.getpid():
            continue
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass


if __name__ == "__main__":
    main()
