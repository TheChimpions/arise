# Security model

These scripts log in to a server as root-equivalent, carry validator keypairs to it, and decide what its firewall lets through. This page says who they trust, what they hold to, where that stops, and what a review of the code found. [SECURITY.md](../SECURITY.md) covers how to report a problem, everything that is downloaded and how it is checked, and how to get a copy of the scripts you can verify.

## In short

| Question | Answer |
|---|---|
| What runs on my machine? | Bash scripts, readable in an afternoon. No binary, no daemon, no dependency beyond `ssh` (and `gh` for the two private Hexis clients). Nothing is sent anywhere except to the server you name and, for a release download, GitHub |
| What do they hold of mine? | Your SSH key (by path), your `staked_identity.json` while it is streamed to the server, and the admin sudo password while a run lasts. None is written to disk on your machine or passed as an argument on the server |
| What can the server do to my machine? | Nothing by design: every value read back from a host is checked for its shape before it is used, and nothing a host prints is executed here. A review found and fixed two places where that did not hold; see [Review](#review) |
| What can a stolen validator login do? | Read the keypairs that validator runs with. On a Jito or Agave host it cannot become root through anything installed here. On a Firedancer host it is root |
| What do I have to trust? | The client you install (source or release), GitHub, Ubuntu's archive, and the snapshot mirrors if you leave them on. Each is listed with how it is checked in [SECURITY.md](../SECURITY.md#what-is-downloaded-and-how-it-is-checked) |
| How do I know the scripts are the ones in this repository? | Releases are cut from signed tags; the tarball has a SHA-256 and a build provenance attestation you can verify. See [SECURITY.md](../SECURITY.md#getting-a-copy-you-can-trust) |

## Who is trusted with what

**Your machine is trusted completely.** It holds your SSH key and, for a moment, the validator keypairs and the sudo password. Nothing here protects against a compromised machine running the scripts.

**The server's accounts:**

| Account | Purpose | sudo | SSH |
|---|---|---|---|
| `monarch` (admin, `--admin-user`) | System changes, starting and stopping services | Yes, password required | Key only |
| `sol` | Runs the validator, holds the keypairs | **None** | Key only |
| `root` | — | — | Login disabled (unless `--keep-root-login`) |
| the login you bootstrap with (`--root-user ubuntu`, say) | Used once, to create the admin user | **Kept as it was**: these scripts do not remove it or its sudo | As it was, minus passwords |

**The validator user is not trusted with root, and not trusted by your machine.** What `sol` owns, `sol` can change: `validator.sh`, the flags file, the Firedancer config, the names of files in its home. The scripts read those to decide what to do, so each value is checked against a strict pattern before it goes into a command, and a command built from them is shown to you before it runs.

**The network is not trusted after the first connection**, and not on the first one either if you pass `--host-key-fingerprint`.

**Upstreams are trusted for what they publish.** A checksum published beside a file catches a damaged download, not a publisher who has been taken over.

## What the scripts hold to

- **On a Jito or Agave host, the validator account cannot become root through anything installed here.** `sol` has no sudo and is in no privileged group. `sol.service` runs with `NoNewPrivileges` and a read-only view of `/usr`, `/boot` and `/etc`. Root does not write, change the owner of, or run anything inside a directory `sol` owns: where a step has to touch `sol`'s files (its `authorized_keys`, the first snapshot) it runs as `sol`. `arise.sh` warns when `sol` can still use sudo through a rule it did not write.
- **A Firedancer host is different: there the validator account is as good as root.** See [A Firedancer host](#a-firedancer-host).
- **SSH is key-only, and it is checked.** The settings go in `/etc/ssh/sshd_config.d/00-arise.conf` so they win over cloud-init's defaults. The script then reads sshd's effective configuration and rolls back and stops if anything overrides them. A `Match` block that only applies to some users or addresses is not seen by that check.
- **With `--host-key-fingerprint`, the host has that key or nothing connects.** The key is compared before the first connection, and every connection of that run then accepts that key and no other, whatever else `known_hosts` holds for the host. The fingerprint comes from your provider's console, or `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the server. Without the flag, the first connection trusts the key it is shown and says so; a key that changes later is refused either way.
- **The firewall opens SSH and the validator's ports, and nothing else to the world.** On every host: the port(s) sshd listens on, 8000–8026 TCP and UDP (the minimum width Agave 4 accepts), and UDP 44880 on the `doublezero0` interface only. RPC is bound to `127.0.0.1`, kept out of gossip with `--private-rpc`, and not opened. With `--hexis`, the Control port (18082) to the one address Hexis operates. A Firedancer host adds UDP 8001, 8003, 8004, 8701, 8702, 9001 and 9007, and for the Hexis Concorde the Control port and the metrics port (7999) to Hexis's addresses only. Rules that were already in `ufw` are left as they are, apart from the old 8000–10000 one.
- **No secret is a file or an argument on the way to the server.** Scripts and the sudo password go over SSH stdin, no password appears in a process list on the server, and keypairs are created mode 600 from the first byte. `validator.sh` is mode 700. An identity already on the server is never overwritten.
- **Every value that reaches a command or a file on the server is checked for its shape first**: flags, release tags, and what is read back from `validator.sh` and the config files on the host. Root scripts in `arise.sh` take their values through `emit_vars` and a quoted heredoc.
- **Nothing a host prints is run on your machine, and nothing it prints can redraw your terminal.** What a host answers is stripped of control characters as it arrives, numbers are checked to be numbers before any arithmetic, and messages are printed as plain text. Commands the report suggests you paste are built only from checked values.
- **Flags read back from the host are run only after you have seen them.** `arise.sh` records the flags of a run in `/home/sol/.arise-flags` (no credential, no path on your machine), and `system.sh` reads them back to build the next `arise.sh` command. The validator user can edit that file, so only plain `--flag value` lines are taken, flags that would be dangerous to replay (`--confirm-format`, `--host`, `--admin-user` and the like) are never taken, and the command is shown and needs a `y` at a terminal. With nobody at a terminal it is printed and not run.
- **Nothing GitHub-related goes on the server.** Public clients are cloned over HTTPS. Private releases (Hexis, Firedancer) are downloaded on your machine with `gh` and streamed up after their SHA-256 matches the release's checksum file. A release with no checksum for the file is refused.
- **Nothing from the network is piped into a shell.** The Rust installer is a pinned release checked against a recorded SHA-256, and perch's installer is checked against its release checksums before it runs.
- **Security updates stay on.** `unattended-upgrades` is enabled and the validator's unit is excluded from the restarts `needrestart` does after an upgrade. CPU mitigations stay on. Both can be traded for performance with `--disable-auto-updates` and `--disable-cpu-mitigations`.
- **A validator is not stopped, started or restarted without being asked**, and the staked identity is not given to a second host until the first has let go of it and its `identity.json` no longer names it.
- **`arise.sh` stops at the first step that fails.** Every script it runs on the server runs under `set -euo pipefail`. A few best-effort steps (NIC ring tuning, `node_exporter`, telling perch about a restart) warn instead. `ascend.sh` and `reawaken.sh` set error handling step by step, and stop on a failure in anything that changes what the validator runs.

## What a stolen validator login can do

Anyone who can log in as `sol`, or run code as `sol`, on a Jito or Agave host:

- **Can** read the identity and vote keypairs the validator runs with. That is the loss that matters, and nothing on the host can prevent it: the validator needs them.
- **Can** change what the validator runs (`validator.sh` is theirs) and what `system.sh`'s report says about the host: the report is that login's own account of the machine.
- **Can, with XDP on (the default), use the capabilities the validator process holds**: `CAP_NET_ADMIN`, `CAP_NET_RAW`, `CAP_BPF` and `CAP_PERFMON`. `CAP_NET_ADMIN` is enough to change firewall rules, and `CAP_BPF` with `CAP_PERFMON` lets a process load tracing programs that read kernel memory. Treat a `sol` account that has been taken over, on a host with XDP on, as a host that has been taken over. `--no-xdp` leaves the capabilities out.
- **Cannot** use sudo, log in as the admin user, or get root to act on a file of its choosing through these scripts.
- **Cannot** run anything on your machine, or have a flag it wrote run unseen.

## A Firedancer host

Firedancer starts as root, and `firedancer.service` runs the binary and the config in `/home/sol/firedancer`, which the validator user owns. Anyone who can write there has root at the next start. This holds from the first `reawaken.sh stage` on, and it is wider than the one login:

- It applies to anything running as that user, not only to an SSH login, and to the user named with `--fd-user`.
- `reawaken.sh` and the unit's pre-start snapshot download do root work inside that user's directories.
- It does not end with a rollback to Agave: the unit, the pre-start script and the logrotate rule stay on the host.
- Root copies one value from the validator user's Firedancer config (the metrics address) into perch's config in `/etc/perch`.

On such a host, guard the validator user's SSH key the way you guard the admin's.

## What leaves the server and your machine

- The server asks `https://ipinfo.io/json` where it is, when the nearest Jito region has to be worked out because you did not name one.
- Your address, as the server sees it, is added to fail2ban's `ignoreip` so a run of the scripts cannot lock you out.
- On mainnet the server fetches its first snapshot from two mirrors (`snapshots.chimpions.art`, `snapshots.avorio.network`), and asks the known validators, and `api.mainnet-beta.solana.com` for their addresses, whether they serve the same one. `--no-snapshot-prefetch` turns it off; `--snapshot-mirror` names your own.
- The validator publishes the cluster metrics the Solana Foundation Delegation Program asks for.
- Your machine talks to the server, and to GitHub for a release. Nothing is reported to the authors of these scripts.

## Known limits

- **A compromised machine running the scripts.** It has everything.
- **The first connection, without `--host-key-fingerprint`.** It accepts the key it is shown, and the setup then sends the new admin password and the validator keypairs over it. Where `system.sh` offers to add your SSH key to a new server by password, that password goes over the same connection. `exchange.sh` takes no fingerprint: it is for two hosts you have already connected to.
- **A compromised upstream**: the client source (no tag signature is verified), a private release, or a publisher whose checksums ship beside the file they describe. The prebuilt Solana CLI installer is not pinned at all.
- **The snapshot.** The check that a known validator serves the same snapshot is on its name, asked over plain HTTP. The bytes are checked by the validator when it loads them, not by these scripts.
- **Your own shell history and process list**, for a Hexis credential given as a flag. Use `hexis.env`. `--dry-run` prints the files it would write, credentials included.
- **The addresses copied into the scripts**: Jito's tip programs and endpoints, cluster entrypoints and known validators, the DoubleZero shred receiver, the Hexis addresses. They are other people's and can change; check them before a mainnet install.
- **Leftovers.** A rollback from Firedancer can leave the firewall rules that were opened for it. Older setups left things these scripts report but do not remove (`system.sh` lists the ones it knows).
- **`ascend.sh` reads some facts about the host best-effort.** If the connection drops during one of those reads it is treated as "nothing found", which can skip a check (the mainnet-only test, the XDP flag rename) where it should stop.
- **Between the old host letting go and the new one taking the identity in `exchange.sh`, the identity runs nowhere.** A failure there is undone where the scripts can tell it is safe; an interrupted run (Ctrl-C, a closed laptop) is not, and tells you nothing. Finish or undo it by hand with the commands in [exchange.md](exchange.md).

## Review

The scripts were reviewed line by line in December 2026, before the first release meant for other operators: every script and library, against the guarantees on this page. It was a review by the maintainers with AI assistance, not an audit by an outside firm. What was found, and what was done:

| Found | Severity | Now |
|---|---|---|
| A host could run commands on the operator's machine: a value it reported went into shell arithmetic unchecked (`system.sh` report, `reawaken.sh` memory check) | High | Fixed: only digits reach arithmetic. Tested |
| On every `arise.sh` run, root appended to, and changed the owner of, `~sol/.ssh/authorized_keys`. A link there gave `sol` any file on the system | High | Fixed: done as `sol` |
| The first-snapshot download ran as root inside `sol`'s directories on Jito and Agave hosts | High | Fixed: runs as `sol` |
| Flags read back from the host could carry a never-kept flag (`--confirm-format`) as the value of another, and were run without a question when nobody was at a terminal | High | Fixed: such values are dropped, and the command runs only after a `y` at a terminal. Tested |
| `exchange.sh` ran, as root, a Firedancer binary whose path the validator user reported | Medium | Fixed: root first reads the unit itself and runs only what the unit runs. Tested |
| `exchange.sh` carried on when the old host's `identity.json` could not be repointed, so a later restart there would bring the staked identity up on two hosts | Medium | Fixed: the move is undone instead. Tested |
| `--host-key-fingerprint` added the right key but still accepted any other key `known_hosts` held for the host | Medium | Fixed: the run accepts the pinned key only |
| Text from the host was printed with escape sequences live, and file names from the host were pasted into suggested commands | Medium | Fixed: control characters are stripped, messages are printed plain, suggested commands carry only checked values. Tested |
| Rollback from Firedancer started Agave even when Firedancer had not stopped; the cutover check for a stray validator could not see `solana-validator` | Low | Fixed |
| A dropped connection was read as "no identity on the server yet"; a disk that could not be read was treated as blank; a leftover sudo rule for `sol` was not noticed; `validator.sh` was world-readable with a metrics credential in it; several values read from the host were used before they were checked; `--fix-metrics` put a password in a process list; the `/0` check on `--hexis-control-allow` could be got round | Low | Fixed |
| The items under [Known limits](#known-limits) | Low | Documented, not changed |

If you find something this missed, see [SECURITY.md](../SECURITY.md#reporting-a-vulnerability).

## Upgrading a server set up by an older version

Older versions gave `sol` sudo and docker access and left root login on. Run a client goal once with `-- --root-user sol` (for example `./system.sh jito --host <ip> --ssh-key <key> -- --root-user sol`): you will be asked for `sol`'s sudo password and for a new admin password. The script creates the admin user, then removes `sol`'s sudo and docker access, replaces the old 8000–10000 firewall rule, and disables root login. After this, use `ssh monarch@<host>` for anything that needs sudo, and `ascend.sh` / `reawaken.sh` ask for the admin user's sudo password (`--admin-user` if you named it something else).

It reports, but does not remove, leftovers such as an old GitHub key in `~sol/.ssh/github_key`, a `jag-snap` container, or `mitigations=off` in GRUB.
