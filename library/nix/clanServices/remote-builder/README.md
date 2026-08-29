# remote-builder

Runs Nix builds on the `server` machines of an instance on behalf of its
`client` machines.

The builder's capabilities (`systems`, `supportedFeatures`, `maxJobs`, and an
optional `sshHostname` override) are declared once, on the server's settings;
every client derives its `nix.buildMachines` entry, an ssh match block, and a
per-pair SSH keypair (a shared clan var) from them. The server collects each
pair's public key into the `nix-builder` user's `authorizedKeys`.

Clients can be NixOS or darwin machines; servers must be NixOS machines (the
server role emits no darwinModule).
