# Cockpia: releases

## Install Cockpia

On a fresh Ubuntu or Debian server, as root or with sudo:

```sh
curl -fsSL https://raw.githubusercontent.com/Schangiwalem/cockpia-releases/main/install.sh | sudo sh
```

`install.sh` downloads the latest release of Cockpia (the **Releases** of this repository: a ready
package, checked against its checksum), says what it will do before doing it, then installs Node.js
(its own copy, checked against its checksums), PostgreSQL, ntfy and Caddy (HTTPS by itself when a
domain points to the server), the system user `cockpia`, the cockpit and the worker as services,
and prints the address with a setup code. The first account, the second factor and the first steps
(the AI, the e-mails, the servers, the off-site backups) are done in the browser. It can be run
again: it updates without losing anything. Afterwards: `sudo cockpia status`, `logs`, `update`,
`rollback`, `setup-code`.

Options: `--domain <name>`, `--no-domain`, `--http` (the domain without a certificate: a local
network, a test machine), `--host-products yes|no` (this server also runs your products),
`--email`, `--name`, `--version x.y.z`, `--package <file>`, `--yes` (no question).

## The agent


The agent that Cockpia installs on the servers that run your products. Each folder is one
version:

- `install.sh`: the install script;
- `cockpia-agent.cjs`: the agent, in one file;
- `SHA256SUMS`: their checksums.

You do not run these by hand. When you add a server, Cockpia shows the command to paste on it,
with your Cockpia's key and a one-time token:

```sh
curl -fsSL https://raw.githubusercontent.com/Schangiwalem/cockpia-releases/agent-v0.7.0/agent-v0.7.0/install.sh | sh -s -- --cockpia-key "ssh-ed25519 …" --token ckpa_…
```

The script says what it will do before doing it. It installs its own Node.js and the agent, both
checked against their checksums, in `/opt/cockpia-agent`, and a systemd service, `cockpia-agent`.
It works as root or from an administrator account (it asks `sudo` for itself).

The agent is its own small SSH server, on port 7575. It accepts only your Cockpia's key and runs
a closed list of actions: examine the server against the server profile, report its metrics and
containers, apply a rule of the profile when you click "Corriger" in Cockpia (after showing what
will change), deploy your products (Cockpia sends the code of a commit; the agent builds it with
its Dockerfile, starts it next to the running version, checks its health page, then switches the
address in Caddy and keeps the previous image to go back to), run its databases (PostgreSQL,
MySQL or MariaDB, Redis or MongoDB, on a private network with the application, backed up every day
and kept 7 days), read the application's journal and the audience of its site (totals only, never
an address), give the application the files Cockpia shares with its users (the release notes, in
a read-only folder), and update itself. It never runs an arbitrary command. Everything it does is written to
`/var/log/cockpia-agent.log`.

To remove it:

```sh
sudo systemctl disable --now cockpia-agent
sudo rm -rf /opt/cockpia-agent /etc/cockpia-agent /etc/systemd/system/cockpia-agent.service
```
