# SPDX-FileCopyrightText: 2024-2026 Louis Opter <louis@opter.org>
#
# SPDX-License-Identifier: GPL-3.0-only

"""Generate the cloud-init NoCloud seed ISO."""

import json
import os
import subprocess
import tempfile
from pathlib import Path

AUTOLOGIN_DROPIN = (
    "[Service]\n"
    "ExecStart=\n"
    "ExecStart=-/sbin/agetty"
    " --autologin root --noclear %I 115200 $TERM\n"
)


def main() -> None:
    runtime_dir = Path(os.environ["RUNTIME_DIRECTORY"])
    vm_name = os.environ["VM_NAME"]
    sshd_private_key_path = Path(os.environ["SSHD_PRIVATE_KEY_PATH"])
    sshd_public_key_path = Path(os.environ["SSHD_PUBLIC_KEY_PATH"])
    root_authorized_keys_file = Path(os.environ["ROOT_AUTHORIZED_KEYS_FILE"])

    sshd_private_key = sshd_private_key_path.read_text().strip()
    sshd_public_key = sshd_public_key_path.read_text().strip()
    root_authorized_keys = root_authorized_keys_file.read_text().splitlines()
    root_authorized_keys = (line.strip() for line in root_authorized_keys)
    root_authorized_keys = [line for line in root_authorized_keys if line]

    meta_data = {
        "instance-id": vm_name,
        "local-hostname": vm_name,
    }

    network_config = {
        "version": 2,
        "ethernets": {
            "id0": {
                "match": {"driver": "virtio_net"},
                "dhcp4": True,
                "dhcp6": False,
                "accept-ra": True,
            },
        },
    }

    user_data = {
        "hostname": vm_name,
        "manage_etc_hosts": True,
        "users": [
            {
                "name": "root",
                "lock_passwd": True,
            },
        ],
        "disable_root": False,
        "ssh_pwauth": False,
        "ssh_genkeytypes": ["ed25519"],
        "ssh_keys": {
            "ed25519_private": sshd_private_key,
            "ed25519_public": sshd_public_key,
        },
        "bootcmd": [
            "\n".join([
                "install -d -m 700 /root/.ssh",
                "cat > /root/.ssh/authorized_keys << 'AUTHORIZED_KEYS'",
                *root_authorized_keys,
                "AUTHORIZED_KEYS",
                "chmod 600 /root/.ssh/authorized_keys",
            ]),
        ],
        "write_files": [
            {
                "path": (
                    "/etc/systemd/system"
                    "/serial-getty@ttyS1.service.d"
                    "/autologin.conf"
                ),
                "content": AUTOLOGIN_DROPIN,
            },
        ],
        "runcmd": [
            "systemctl disable --now snapd.service snapd.socket snapd.seeded.service || true",
            "systemctl disable --now multipathd.service multipathd.socket || true",
            "systemctl disable --now ModemManager.service || true",
            "systemctl disable --now networkd-dispatcher.service || true",
            "apt-get purge -y snapd modemmanager || true",
            "systemctl daemon-reload",
            "systemctl enable --now serial-getty@ttyS1.service",
        ],
        "package_update": True,
        "package_upgrade": True,
        "packages": ["qemu-guest-agent"],
        "power_state": {
            "mode": "reboot",
            "condition": True,
        },
    }

    with tempfile.TemporaryDirectory() as work_dir:
        work = Path(work_dir)

        for name, data in [
            ("meta-data", meta_data),
            ("network-config", network_config),
        ]:
            with (work / name).open(mode="w") as f:
                json.dump(data, f)

        with (work / "user-data").open(mode="w") as f:
            _ = f.write("#cloud-config\n")
            json.dump(user_data, f)

        _ = subprocess.check_call(
            [
                "genisoimage",
                "-output",
                str(runtime_dir / "seed.iso"),
                "-volid", "cidata",
                "-joliet",
                "-rock",
                ".",
            ],
            cwd=work,
        )


main()
