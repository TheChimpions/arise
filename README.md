```
 █████╗ ██████╗ ██╗███████╗███████╗
██╔══██╗██╔══██╗██║██╔════╝██╔════╝
███████║██████╔╝██║███████╗█████╗
██╔══██║██╔══██╗██║╚════██║██╔══╝
██║  ██║██║  ██║██║███████║███████╗
╚═╝  ╚═╝╚═╝  ╚═╝╚═╝╚══════╝╚══════╝
```

Scripts that take a Solana validator from a bare Ubuntu server to a running node and keep it moving afterwards: upgrades, a change of client, a move onto Firedancer, and a hand-over of the staked identity between two hosts.

> **"Arise."** — one command, and the validator rises from the shadows.

You run one script, `./system.sh`. It looks at the host, tells you what it runs and what can be done from there, asks for what it needs, and hands each step to the script that owns it.

**This is experimental software that formats disks, hardens SSH and restarts validators.** Read [Before you run it](#before-you-run-it) first, and try testnet before mainnet.

## Security

You are about to point this at a server that holds your validator's keys, so here is what you are trusting, in one screen. The full account is [docs/security-model.md](docs/security-model.md).

- **It is bash you can read.** Five scripts and four libraries, no binary, no daemon, nothing installed on your machine but the scripts themselves. Nothing is reported to anyone: your machine talks to your server, and to GitHub for a release.
- **Your keys go to your server and nowhere else.** The staked identity is streamed over SSH and created mode 600; the sudo password travels on SSH stdin. Neither is an argument, a temporary file or a line in a log, on either end.
- **The validator account is kept away from root.** `sol` runs the validator with no sudo; a separate admin user does the system work. SSH is key-only with root login off, the firewall opens SSH and the validator's ports, and RPC stays on localhost. On a Firedancer host this is weaker, because Firedancer starts as root: [the model says how](docs/security-model.md#a-firedancer-host).
- **The server is not trusted by your machine.** Everything read back from a host is checked for its shape before it is used, nothing a host prints is run here, and a command built from what a host recorded is shown to you before it runs.
- **Nothing from the network is piped into a shell.** Every download is listed with how it is checked, including the ones that are not: [SECURITY.md](SECURITY.md#what-is-downloaded-and-how-it-is-checked).
- **Releases can be verified.** Tags are signed, and each release tarball has a SHA-256 and a build provenance attestation: [how to check a copy](SECURITY.md#getting-a-copy-you-can-trust).
- **It has been reviewed line by line, and the findings are published**, the ones that were not flattering included: [what was found and fixed](docs/security-model.md#review), and [what it still does not protect against](docs/security-model.md#known-limits).

Found a problem? Report it privately: [SECURITY.md](SECURITY.md#reporting-a-vulnerability).

## Install

```bash
git clone https://github.com/TheChimpions/arise && cd arise
git tag -v v<version> && git checkout v<version>     # a signed release, not whatever main is
./system.sh --version
```

or, with Homebrew (macOS and Linux), which installs the same release as the command `arise`:

```bash
brew tap thechimpions/arise https://github.com/TheChimpions/arise
brew install arise
```

The examples below say `./system.sh`; with Homebrew, read `arise`. Verifying a download, and the release tarball without git, are in [SECURITY.md](SECURITY.md#getting-a-copy-you-can-trust).

## Quick start

You need, on your machine: the scripts (above), an SSH key the server accepts, and your `staked_identity.json` (with its vote account already created). On the server: Ubuntu 24.04 or 26.04, NVMe drives for the ledger and accounts, and a login with root or sudo (usually `root` on a new server).

**A new server**

```bash
./system.sh --host <ip> --ssh-key ~/.ssh/<key>
```

It sees there is no validator, asks which client to set up and for your staked identity file, vote account, cluster and Jito tip commission, shows the command those answers make, and runs it after a `y`. If the server does not know your key yet but takes a password, it offers to add the key first: ssh asks for the password once, and the setup then turns password logins off. To skip the questions, name the client and give the answers after `--`:

```bash
./system.sh jito --host <ip> --ssh-key ~/.ssh/<key> -- \
    --identity ~/keys/staked_identity.json --vote-account <pubkey> \
    --network mainnet --commission-bps 1000 --root-user root
```

The validator comes up on an **unstaked identity**, so nothing votes until you move the staked one onto it (below). A Jito or Agave service is enabled and left stopped for you to look `validator.sh` over; add `-- --start` to start it at the end of the run. Firedancer is staged, and the same goal run again starts it.

**A server that already runs a validator**

```bash
./system.sh --host <ip> --ssh-key ~/.ssh/<key>            # the report: changes nothing
./system.sh upgrade --host <ip> --ssh-key ~/.ssh/<key>    # a newer release of what it runs
./system.sh fireyuca --host <ip> --ssh-key ~/.ssh/<key>   # onto another client: the goal is the client
```

The report shows the client and release, whether the node is caught up and voting, the next leader slot, disks, clock, a pending reboot and whether the watchtower is running, then lists the moves possible from there. At a terminal you pick one from that list. Nothing stops or starts a validator without asking first.

**Moving the staked identity to another host**

```bash
./system.sh exchange --from <host that is voting> --to <standby> --dry-run   # reads both, changes nothing
./system.sh exchange --from <host that is voting> --to <standby>
```

It waits for a window with no leader slot, drops the old host to its unstaked identity, carries the vote history across through your machine, and gives the standby the staked identity. Neither validator restarts and neither host logs in to the other. Details: [docs/exchange.md](docs/exchange.md).

**Good to know**

- `--host` takes a `Host` alias from `~/.ssh/config`; the address and key then come from there: `./system.sh --host chimp_main`.
- `--print` shows the command a goal would run without running it. `-- --dry-run` runs it as a dry run.
- `--tag <tag>` picks a release other than the newest.
- When a script tells you what to run next, it is always a `./system.sh` command.

## Clients

The goal names the client the host should end up running. On a new server it sets that client up; on a host that already runs one, it works out the steps from what is there.

| Goal | Client | Where the binary comes from |
|---|---|---|
| `jito` | Jito (add `-- --bam` for [Jito BAM](https://bam.dev/validators/)) | Built on the server from `jito-foundation/jito-solana` |
| `agave` | Plain Agave | Built on the server from `anza-xyz/agave`. No Block Engine or tips |
| `agaveyuca` | AgaveYuca: Jito with the Yuca leader client | Public release of `yuca-gg/agaveyuca`, checksum verified. No BAM |
| `fireyuca` | FireYuca: Firedancer with the Yuca leader client | Public release of `yuca-gg/fireyuca`, checksum verified |
| `vanilla` | Vanilla Firedancer | A binary you built from `firedancer-io/firedancer`, which publishes source only; `--tag <tag>` builds it on the server instead |
| `firebam` | FireBAM: Jito's Firedancer with [BAM](https://bam.dev/validators/#firebam) | Built on the server from `jito-foundation/firebam`, which publishes source only. `-- --fd-binary` takes a build of yours instead |
| `hexis` | Jito with the Hexis arb client | Private Hexis release. Mainnet only |
| `firedancer` | Firedancer with the Hexis Concorde | Private Hexis release. Mainnet only |
| `upgrade` | Whatever the host runs now | The newest release of it |

- The two Yuca goals need the builder addresses the Yuca team gives you, once: [docs/yuca.md](docs/yuca.md).
- The two Hexis goals work only if Hexis has given you access to its releases, and need `gh` logged in to an account that can see them: [docs/hexis.md](docs/hexis.md), [docs/firedancer.md](docs/firedancer.md).
- From an Agave-family client to any Firedancer is two steps, stage then cutover, both through the same goal. Going back is the goal for the client it ran before.

## Monitoring

Every new server gets [perch](https://github.com/TheChimpions/perch-watchtower), a watchtower that pages you through your own PagerDuty and Telegram when the validator stops voting, falls behind, skips leader slots, fills a disk or runs a kernel with a known advisory. On a Firedancer host it also reads Firedancer's own metrics.

It is installed and pointed at the validator, but **not started**, because it needs alert secrets only you have. As the admin user on the server:

```bash
sudo vim /etc/perch/env                                         # Telegram / PagerDuty / heartbeat secrets
sudo vim /etc/perch/config.toml                                 # delete the section of any channel you do not use
sudo bash -c 'set -a; . /etc/perch/env; perch --check-config'
sudo systemctl enable --now perch

perch maint restart                                             # before a planned restart, so it does not page
```

For what it checks, how to configure it and how to run one instance for several validators, see perch's own [README](https://github.com/TheChimpions/perch-watchtower#readme), [deployment guide](https://github.com/TheChimpions/perch-watchtower/blob/main/docs/deployment.md) and [operations guide](https://github.com/TheChimpions/perch-watchtower/blob/main/docs/operations.md). What these scripts set up for it is in [docs/arise.md](docs/arise.md#turning-on-perch); `-- --no-perch` leaves it out.

Separately, the validator publishes the cluster metrics the Solana Foundation Delegation Program requires (`SOLANA_METRICS_CONFIG` for Agave-family clients, telemetry for Firedancer). Prometheus and Grafana are not set up.

## Before you run it

- **It formats drives.** Blank NVMe drives are picked for the ledger and accounts. A drive with partitions, a filesystem, a RAID/LVM signature or a mount is skipped, you are shown what was found, and you type `format` before anything is erased. If in doubt, pass `-- --no-auto-disks`, or name the disks with `--ledger-disk` / `--accounts-disk`.
- **It disables root SSH login and SSH passwords.** Afterwards you log in with your key as the admin user (`monarch`, holds sudo with a password) or as `sol` (runs the validator, no sudo). Pass `-- --keep-root-login` if your provider's rescue path needs root.
- **A Firedancer host is different: there the `sol` login is as good as root**, because Firedancer starts as root from files `sol` owns. Guard that key like the admin's.
- **Mainnet validators handle real stake.** A misconfigured validator can miss votes, go delinquent and lose delegations. Run a testnet deploy first.
- **Check `validator.sh` before starting a new Jito or Agave validator**: the Block Engine URL, shred receiver and commission, and `grep FILL_IN ~/validator.sh` for placeholders left when the Jito region could not be detected.
- **No warranty.** If this bricks your server or summons a shadow army, that's on you.

The full list of what the scripts trust, check and change is in [docs/security-model.md](docs/security-model.md); what is downloaded and how each download is verified is in [SECURITY.md](SECURITY.md).

Pass `--host-key-fingerprint SHA256:...` (from your provider's console) on the first run against a new server: without it, that first connection trusts whatever host key it is shown.

## The scripts

You run `system.sh`. These are what it hands each step to:

| Script | What it is | What it does |
|---|---|---|
| `system.sh` | The System: status window and quests | Reports what a host runs, asks for what a move needs, and runs the script that owns it |
| `arise.sh` | Raising a new shadow soldier | Sets a server up as a validator: users, disks, kernel tuning, the client, systemd, firewall, SSH hardening, perch. Also changes client on a Jito or Agave host |
| `reawaken.sh` | A Re-Awakening | Stages Firedancer (vanilla, FireBAM, FireYuca or the Hexis Concorde), cuts a running validator over to it, upgrades it there, and takes it back |
| `ascend.sh` | Levelling up | Upgrades the Hexis Agave client, or moves a Jito or plain Agave validator onto it |
| `exchange.sh` | Shadow Exchange | Moves the staked identity between two running hosts |

## Reference

- [docs/system.md](docs/system.md): the report, every goal and what it runs from each starting point, SSH aliases, the admin user, how a host's settings are recorded
- [docs/arise.md](docs/arise.md): every setup flag, what the setup does step by step, disks, XDP, what to check afterwards, troubleshooting
- [docs/exchange.md](docs/exchange.md): moving the staked identity
- [docs/yuca.md](docs/yuca.md): AgaveYuca and FireYuca
- [docs/firedancer.md](docs/firedancer.md): vanilla Firedancer, FireBAM and the Hexis Concorde, snapshots, cutover and rollback
- [docs/hexis.md](docs/hexis.md): the Hexis arb client; the same upgrade by hand is in [HEXIS-UPGRADE.md](HEXIS-UPGRADE.md)
- [docs/security-model.md](docs/security-model.md) and [SECURITY.md](SECURITY.md)

## What is not handled

- Creating the vote account (`solana create-vote-account`) and delegating stake
- perch's alert secrets, and Prometheus / Grafana
- Snapshot serving
- Installing and connecting DoubleZero (its shred receiver is carried over to Firedancer)
- Backup of tower files and identity keys, and disaster recovery

## Development

```
system.sh          the entry point: report, goals, questions, routing
arise.sh           set a server up as a validator
reawaken.sh        stage / cutover / rollback / upgrade for Firedancer
ascend.sh          upgrade / migrate / promote the Hexis Agave client
exchange.sh        move the staked identity between two hosts
lib/               remote.sh (SSH, sudo), hexis.sh (shared helpers), firedancer.sh, yuca.sh
test/run.sh        the test suite: no dependencies, touches no server
docs/              reference pages
```

The scripts source `lib/`, so they are run from a checkout or an installed release, never as a lone copied file. Script names follow Solo Leveling; a new script gets a name whose meaning matches what it does, and a goal in `system.sh`.

```bash
./test/run.sh              # everything, in about three minutes
./test/run.sh exchange     # only the sections whose name matches
```

`ssh`, `scp`, `gh` and `curl` are stubbed (`test/stubs/`), so the suite runs offline. The select list is driven on a pseudo-terminal by `test/pty-run.py`, which needs `python3`. CI runs the suite alongside `shellcheck`.

Bug reports and changes: [CONTRIBUTING.md](CONTRIBUTING.md). Security problems: [SECURITY.md](SECURITY.md).

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). Experimental: use at your own risk.
