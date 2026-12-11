# `arise.sh`: setting a server up

`arise.sh` turns a bare Ubuntu server into a validator, and sets an existing host up again for another client. You do not run it yourself: `./system.sh` does, with what it asked you for or with what you give after `--`. This page is the reference for what it takes and what it does. The short version is in the [README](../README.md).

```bash
# A new server. Everything after '--' goes to arise.sh; at a terminal, what you leave out is asked for
./system.sh jito --host 192.168.1.100 --ssh-key ~/.ssh/id_ed25519 -- \
  --identity ~/keys/staked_identity.json \
  --vote-account <VOTE_ACCOUNT_PUBKEY> \
  --network testnet \
  --root-user root \
  --client-version v4.4.1-jito
```

`--root-user` is only needed the first time. Later runs connect as the admin user and ask for its sudo password. Leave `--client-version` off and the script lists recent release tags to pick from.

The goal picks the client: `jito`, `agave`, `firedancer`, `agaveyuca` or `fireyuca` (see [Clients](../README.md#clients)). Hexis, Firedancer and Yuca installs have their own pages: [hexis.md](hexis.md), [firedancer.md](firedancer.md) and [yuca.md](yuca.md).

**Jito on either network.** `--client jito` writes the Block Engine URL, shred receiver,
tip programs and merkle root upload authority for the network you chose: testnet has its
own set of all of them, and no DoubleZero shred receiver. The values are Jito's, copied
into `arise.sh` with the date and the page they came from; check them against
[Jito's on-chain addresses](https://jito-foundation.gitbook.io/mev/mev-payment-and-distribution/on-chain-addresses)
before a mainnet install. The merkle root upload authority is Jito's, so Jito runs the
tip airdrop and claim for your stakers.

A validator set up by an older copy of this script carries the previous mainnet
authority, `GZctHpWX…xDib`, in its `validator.sh`. Jito now publishes `8F4jGUmx…g8Xt`.
Compare yours with the page above and ask Jito if you are unsure which your stakers'
claims depend on.

## Flags

**Required:**

| Flag               | Description                                                                                                                                                                                                              |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `--host`           | Server IP or hostname                                                                                                                                                                                                    |
| `--ssh-key`        | Path to SSH private key                                                                                                                                                                                                  |
| `--identity`       | Path to `staked_identity.json`                                                                                                                                                                                           |
| `--vote-account`   | Vote account pubkey                                                                                                                                                                                                      |
| `--commission-bps` | **Jito** commission in basis points — the cut of Jito MEV tips taken via the tip distribution program (e.g. `0` = 0%, `500` = 5%; asked for on mainnet, 0 on testnet unless given). This is the Jito tip commission, **not** the validator vote commission. |

**Access:**

| Flag | Description |
|---|---|
| `--root-user` | Existing user with root or sudo access (e.g. `root`). First run only — used to create the admin user, never again. |
| `--admin-user` | Name of the admin user that holds sudo (default: `monarch`) |
| `--keep-root-login` | Keep key-based root SSH login enabled (default: disabled) |
| `--host-key-fingerprint` | `SHA256:...` fingerprint of the server's SSH host key, from your provider's console. The host must have that key or nothing connects. Taken by all four scripts |

**Client:**

| Flag | Description |
|---|---|
| `--client` | `jito` (default), `agave` or `firedancer` — see [Choosing a client](../README.md#clients) |
| `--client-version` | Release tag to build for `jito` / `agave`. A different tag on a later run is built and `active_release` is switched to it |
| `--client-repo` | HTTPS git repo to build from (default: the client's public repo) |
| `--build-client` | Build from source even with `--hexis` (off by default — see below) |
| `--fd-tag` / `--fd-binary` | Firedancer release to stage with `--client firedancer` |
| `--fd-vanilla` | Vanilla Firedancer instead of the Hexis Concorde. Needs `--fd-binary`: see [docs/firedancer.md](firedancer.md#vanilla-firedancer) |
| `--concorde-tables` | Local copy of the Concorde config tables, instead of fetching them with `gh` (passed on to `reawaken.sh`) |
| `--start` | On a new server: start the validator at the end of the run. If the package upgrades left the server needing a reboot, it is rebooted first and the service comes up with it. Without this the service is enabled and left stopped. Does nothing where a validator already runs, and not for Firedancer, which the same goal starts once it is staged |
| `--restart` | On a host with a running validator: wait for a restart window and move it onto what was just installed. From or to Firedancer this hands over to `reawaken.sh`, which asks first |
| `--min-idle-time` | Minutes without a leader slot that `--restart` waits for (default: `20`) |
| `--max-delinquent-stake` | `--restart` does not go ahead while more than this percentage of stake is delinquent (default: `5`) |

**Monitoring and trade-offs:**

| Flag | Description |
|---|---|
| `--no-perch` | Do not install the perch watchtower (installed by default) |
| `--perch-version` | perch release to install, e.g. `v1.5.4` (default: `latest`) |
| `--perch-label` | Name used for this validator in alerts (default: the `--host` value) |
| `--confirm-format` | Skip the typed confirmation before formatting disks (for unattended runs) |
| `--disable-cpu-mitigations` | Add `mitigations=off` to the kernel command line (faster, less secure) |
| `--disable-auto-updates` | Turn off unattended security updates |

**Optional:**

| Flag               | Description                                                                                                                                                                     |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--network`        | `testnet` or `mainnet` (default: `testnet`)                                                                                                                                     |
| `--jito-region`    | Override auto-detection (e.g. `frankfurt`, `new-york`, `singapore`)                                                                                                             |
| `--bam` | Connect to [Jito BAM](https://bam.dev/validators/) (`--client jito` only). Adds `--bam-url` to `validator.sh` with the BAM node of the Jito region (`frankfurt` → `http://fra.mainnet.bam.jito.wtf`); the Block Engine flags stay |
| `--bam-url` | The same, with a BAM node you name |
| `--metrics-config` | `SOLANA_METRICS_CONFIG` exported by `validator.sh`. Defaults to the cluster metrics endpoint the SFDP requires (`mainnet-beta` or `tds` by network). Pass `""` to publish none. |
| `--ledger-disk`    | Explicit ledger disk (e.g. `/dev/nvme0n1`). Disables auto-detection.                                                                                                            |
| `--accounts-disk`  | Explicit accounts disk. Disables auto-detection.                                                                                                                                |
| `--no-auto-disks`  | Disable NVMe auto-discovery entirely                                                                                                                                            |
| `--swap-size`      | Swap file size (default: `128G`)                                                                                                                                                |
| `--dry-run`        | Print commands without executing them                                                                                                                                           |

**XDP (accelerated retransmit — [Anza XDP setup guide](https://www.anza.xyz/blog/agave-xdp-setup-guide)):**

XDP is **on by default**: it grants capabilities, tunes NIC ring sizes, and adds the experimental retransmit/PoH flags. Requires Agave **v3.0.9+** and kernel **6.8+** (**6.14+** for the `igb` driver).

| Flag                | Description                                                                                                                     |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `--no-xdp`          | Disable XDP setup entirely                                                                                                      |
| `--xdp-cpu-cores`   | Value for the validator's `--xdp-cpu-cores` (default: `1`)                                                                      |
| `--poh-pinned-core` | Value for the validator's `--poh-pinned-cpu-core` (default: `10`). Must be a **different physical core** than the XDP cores.    |
| `--xdp-interface`   | NIC to attach XDP to (default: auto-detect from the default route; bond members are resolved automatically)                     |
| `--xdp-zero-copy`   | `auto` \| `on` \| `off` (default: `auto`). Auto disables zero-copy for the `bnxt_en` and `ice` drivers, which don't support it. |

Agave 4.3 renamed the validator's XDP flags (`--experimental-retransmit-xdp-cpu-cores` → `--xdp-cpu-cores`, `--experimental-poh-pinned-cpu-core` → `--poh-pinned-cpu-core`, and the same for `-interface` and `-zero-copy`), and 4.4 removed the old names. `arise.sh` writes the new names when the installed validator accepts them and the old ones otherwise. `ascend.sh` renames them in an existing `validator.sh` when the release it activates takes the new names, and refuses `--restart` if it would leave names the new binary rejects.

**Hexis arb client:** the `--hexis` flags are listed in [docs/hexis.md](hexis.md#installing-with-arisesh---hexis).

## Disk selection priority

1. **Explicit** — `--ledger-disk` / `--accounts-disk` if passed (disables auto-detection)
2. **Auto-detection** (default) — scans for unused, unformatted NVMe drives
3. **Fallback** — `/home/sol/ledger` and `/home/sol/accounts` if no drives found

---

## What `arise.sh` does

1. **Bootstrap** — creates an admin user (`monarch`, sudo with password) and the `sol` service user (no sudo), and installs your SSH key for both
2. **System packages** — curl, build deps, monitoring tools
3. **Kernel tuning** — Anza-recommended sysctl settings, CPU governor, network buffers
4. **Disk setup** — auto-detects unused NVMe drives, formats and mounts them as `/mnt/ledger` and `/mnt/accounts`
5. **Swap** — creates a swap file (default 128G)
6. **NTP** — configures chrony with the Jito region's NTP server
7. **The validator client** (`--client`) — `jito` (default) and `agave` are built on the server from their public repos at the release tag you choose. With `--hexis`, or with `--client firedancer`, nothing is compiled: the binary comes from a private release and only the prebuilt Solana CLI is installed beside it
8. **Identity keypairs** — copies your staked identity, generates an unstaked identity, symlinks `identity.json`
9. **Validator script** — generates `validator.sh` with the region-specific Jito block engine and shred receiver (chosen from server geolocation) plus the DoubleZero shred receiver. RPC is bound to localhost and kept out of gossip
10. **systemd** — creates `sol.service` and `sol-fix-mounts.service` (enabled but not started)
11. **Log rotation, firewall, SSH hardening, fail2ban** — fail2ban is told not to ban the address the run comes from (`/etc/fail2ban/jail.d/arise-operator.local`), because the failed logins of a first run otherwise get it banned mid-install
12. **perch watchtower** — installs [perch](https://github.com/TheChimpions/perch-watchtower) and points it at this validator (on by default, `--no-perch` to skip; installed but not started)
13. **Hexis arb client** (off by default, `--hexis` to enable, mainnet only) — installs the Hexis `agave-validator` build into `/home/sol/hexis`, writes `arb-config.toml`, creates the revert-dump spool, opens the Control port to the Hexis fleet only, and drops an `arb-enable.sh` helper
14. **XDP** (on by default, `--no-xdp` to disable) — accelerated retransmit per the [Anza XDP setup guide](https://www.anza.xyz/blog/agave-xdp-setup-guide): detects the NIC/driver/kernel, tunes ring sizes to powers of 2 (persisted across reboots), grants the validator the required capabilities, and adds the experimental retransmit/PoH flags

---

## After a new server is set up

The validator service is **enabled but not started**. Do not start it until you've verified everything:

```bash
# SSH in as sol to review the generated validator script
ssh -i ~/.ssh/id_ed25519 sol@<host>
cat ~/validator.sh

# Look for any FILL_IN_ placeholders (means region detection failed)
grep FILL_IN ~/validator.sh

# Start the validator when ready — sol has no sudo, so this is done as the admin user
ssh -t -i ~/.ssh/id_ed25519 monarch@<host> 'sudo systemctl start sol'

# Back as sol: watch logs and monitor catchup
tail -f ~/logs/agave-validator.log
solana catchup --our-localhost
```

For Firedancer the same goal starts it once it is staged: see [firedancer.md](firedancer.md). To move the staked identity onto the new host, see [exchange.md](exchange.md).

## Turning on perch

[perch](https://github.com/TheChimpions/perch-watchtower) pages you when the validator stops voting. The script installs it with perch's own installer (which checks the download against the published checksum), fills in this validator's identity, vote account and cluster in `/etc/perch/config.toml`, and adds the admin user to the `perch` group. It is **not started**, because it needs alert secrets only you have. As the admin user:

```bash
sudo vim /etc/perch/env                                         # Telegram / PagerDuty / heartbeat secrets
sudo vim /etc/perch/config.toml                                 # delete the section of any channel you do not use
sudo bash -c 'set -a; . /etc/perch/env; perch --check-config'
sudo systemctl enable --now perch

perch maint restart                                             # before a planned restart, so it does not page
```

`sol` is deliberately not in the `perch` group: the validator account cannot silence the watchtower. The config uses perch's standalone layout with free public RPC endpoints. The script also installs `node_exporter` (answering on `127.0.0.1:9100` only) and gives perch a `[[hosts]]` entry for this machine, which turns on its disk and kernel-advisory checks. On a Firedancer host, `reawaken.sh cutover` adds Firedancer's own metrics to that same entry (perch 1.6.0 or newer). An existing perch config is never changed.

## Verifying XDP (unless `--no-xdp` was used)

```bash
# Confirm the capabilities and ring tuning landed
systemctl cat sol | grep -i capab
systemctl status xdp-nic-tuning.service

# Inspect the NIC the script picked up
sudo ethtool -i <nic_name>     # driver
sudo ethtool -g <nic_name>     # current vs max ring sizes (current should be a power of 2)

# Confirm the flags are in validator.sh, then watch retransmit-stage metrics after start
grep -E 'xdp|poh-pinned' ~/validator.sh
```

XDP and PoH must run on **separate physical cores** — verify `--xdp-cpu-cores` and
`--poh-pinned-core` don't collide on your CPU topology before going live.

## Cluster metrics (SFDP)

The Solana Foundation Delegation Program requires validators to publish cluster metrics,
so `validator.sh` exports `SOLANA_METRICS_CONFIG` pointing at `metrics.solana.com` —
`db=mainnet-beta` or `db=tds` depending on `--network`. With `--hexis` it also exports
`SOLANA_METRICS_CONFIG_ARB` for the arb; the two are independent and both are set.

---

## Changing client on a host that already runs one

`arise.sh` describes what a host should be, so changing client is the same command
with a different `--client`. Run it with the flags the host was set up with, the new
client, and `--restart`. `./system.sh jito` and `./system.sh agave` do exactly this with the
flags recorded on the host; by hand it is:

```bash
# Jito -> Agave
./arise.sh --host <ip> --ssh-key ~/.ssh/<key> --identity <staked_identity.json> \
    --vote-account <pubkey> --network mainnet \
    --client agave --client-version v4.4.1 --restart
```

It first reports what the host runs today. The new client is built beside the one that
is running (`releases/<tag>/`), `validator.sh` and the unit are rewritten for it, and
the running validator is not touched. `--restart` then checks that the new binary runs,
waits for a restart window (`--min-idle-time`, default 20 minutes;
`--max-delinquent-stake`, default 5%), declares the restart to perch if it is running,
and exits the validator through the binary it is executing; systemd brings it back on
the new setup. Without `--restart` the exact command is printed and nothing restarts.

| From | To | How |
|---|---|---|
| Jito | Agave, or back | `arise.sh --client <agave\|jito> --client-version <tag> --restart` |
| Jito or Agave | a newer version of the same | the same, with the new `--client-version` |
| Jito or Agave | Jito + Hexis | `ascend.sh migrate` (patches the `validator.sh` you have), or `arise.sh --hexis --hexis-tag <tag> --restart` |
| Jito + Hexis | plain Jito or Agave | `arise.sh` without `--hexis`, with `--client-version <tag> --restart`. The arb flags go and the Control port is closed; `/home/sol/hexis` is left on disk |
| Jito, Agave or Jito + Hexis | Firedancer | `reawaken.sh stage`, then `cutover` — or `arise.sh --client firedancer --fd-tag <tag> --restart`, which leaves the running `validator.sh` and unit alone, stages, and hands over to `cutover` |
| Firedancer | the Agave-family client it ran before | `reawaken.sh rollback` |
| Firedancer with the Hexis Concorde | vanilla Firedancer | `reawaken.sh upgrade --vanilla --fd-binary <path>`: one restart. The rules that let Hexis reach Control and metrics are removed; the arb signer is left on disk |
| Vanilla Firedancer | Firedancer with the Hexis Concorde | `reawaken.sh upgrade --fd-tag <tag>`: one restart. Reuses an arb signer left on the host, else `--hexis-signer` or `--generate-signer` |
| Firedancer | a different Agave-family client, or one at all on a host set up as Firedancer | `arise.sh --client <jito\|agave> --client-version <tag> --restart`. The client is installed beside Firedancer, `sol.service` is written but not enabled, and `--restart` hands over to `reawaken.sh rollback` |

`reawaken.sh` asks before it stops anything, including when `arise.sh` hands over to it.

Things to know:

- A source build takes the better part of an hour and uses every core. On a host with
  a live validator, expect it to be slower for that time.
- `active_release` is repointed when the build finishes, a little before `validator.sh`
  is rewritten. An unplanned restart in that gap fails to start and is retried by
  systemd until the rewrite lands, a matter of seconds.
- If XDP is on and the NIC's ring sizes are not yet powers of two, they are resized,
  which drops the link for a moment. The script warns when a validator is running. A
  NIC that is already right is not touched.
- Jito and Agave at matching versions share the ledger format, so the ledger, accounts
  and snapshots are reused as they are.

---

## Troubleshooting

**"Could not auto-detect Jito region"** — the script will warn and continue. Open `~/validator.sh` on the server and replace the `<FILL_IN_...>` placeholders with values from https://jito.network/docs or pass `--jito-region` on the next run.

**"Cannot SSH to ..."** — the line under it starting `Why:` says what ssh reported: no answer, a refused connection, a key the server did not accept, a key with a passphrase that is not in your agent (the scripts cannot prompt: `ssh-add <key>`), a host key that changed, or a name that does not resolve. When the admin user is the one refused on a fresh server, it does not exist yet: pass `--root-user root`, or `--root-user sol` on a server set up by an older version.

**"effective sshd config is missing ..."** — another file in `/etc/ssh/sshd_config.d/` that sorts before `00-arise.conf`, or a `Match` block, overrides the hardening. The change was rolled back; remove the conflicting setting and rerun.

**"Refusing to touch /dev/..."** — the disk has partitions, a mount, or is part of RAID/LVM. If it really is safe to erase, wipe it yourself with `wipefs -a` and rerun.

**Disks not detected** — check `lsblk` on the server. Auto-detection skips any drive that has partitions, a mount, or any existing filesystem or RAID signature. Use `--ledger-disk` / `--accounts-disk` to override.

**Build fails** — check that the tag exists in the repo (`git ls-remote --tags https://github.com/jito-foundation/jito-solana.git`) and that the server has enough RAM and disk for a release build.

Hexis and Firedancer problems are in the troubleshooting sections of [docs/hexis.md](hexis.md#troubleshooting) and [docs/firedancer.md](firedancer.md#troubleshooting).
