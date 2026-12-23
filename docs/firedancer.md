# Firedancer

`reawaken.sh` moves a validator onto Firedancer, upgrades it there, and takes it back to
Agave. It handles three builds; the third, **FireYuca** (Firedancer with the Yuca leader
client, a public release), has its own page: [yuca.md](yuca.md). The other two:

- **Firedancer with the Hexis Concorde**, which has the Hexis arb built in. It is released
  privately by Hexis, so it needs a GitHub account Hexis has given access to and the arb
  signer Hexis issues. Mainnet only. Most of this page describes it.
- **Vanilla Firedancer**, from [firedancer-io/firedancer](https://github.com/firedancer-io/firedancer).
  It needs nothing from Hexis, and runs on any cluster. The project publishes source only, so
  you build the binary yourself: see [Vanilla Firedancer](#vanilla-firedancer).

A fourth, **FireBAM**, is Jito's Firedancer with BAM. It is built on the server from Jito's
source at a release tag: see [FireBAM](#firebam).

You run all of this through `./system.sh`, which picks the command from what the host runs:
see [system.md](system.md). The `reawaken.sh` and `arise.sh` commands on this page are what
it runs, shown for when you need a flag it does not ask about.

**The validator user is as good as root on a Firedancer host.** Firedancer starts as root,
and `firedancer.service` runs the binary and the config in `/home/sol/firedancer`, which
the validator user owns. Anyone who can log in as `sol` can replace either and has root at
the next start. Guard that SSH key the way you guard the admin's. See the
[security model](security-model.md).

## Vanilla Firedancer

The Firedancer project has no prebuilt releases. Build it on the server it will run on, or on a machine
with the same CPU, since the build targets the CPU it runs on. It needs about 32 GiB of
free memory, so do not build beside a running validator that cannot spare it.

```bash
git clone https://github.com/firedancer-io/firedancer.git && cd firedancer
git checkout v26.11.1          # the release tag you want
./deps.sh                      # installs what the build needs
make -j                        # MACHINE=linux_gcc_x86_64 make -j for a build any x86-64 runs
ls build/native/gcc/*/bin/firedancer
```

These are the project's own steps, from its [getting started guide](https://docs.firedancer.io/guide/getting-started.html);
check there for the release you build. Nothing verifies the tag or what `deps.sh` fetches:
that trust is yours to extend. Copy the binary to the machine you run these scripts from,
then pass it with `--fd-binary` and say `--vanilla`:

```bash
# A new server (any --network)
./arise.sh --host <ip> --ssh-key ~/.ssh/<key> --identity <staked_identity.json> \
    --vote-account <pubkey> --network mainnet --commission-bps <bps> \
    --client firedancer --fd-vanilla --fd-binary ./firedancer

# A server that already runs Jito or Agave
./reawaken.sh stage   --host <ip> --ssh-key ~/.ssh/<key> --vanilla --fd-binary ./firedancer
./reawaken.sh cutover --host <ip> --ssh-key ~/.ssh/<key>

# Later: a newer build, the one before, or back to Agave
./reawaken.sh upgrade  --host <ip> --ssh-key ~/.ssh/<key> --fd-binary ./firedancer-new
./reawaken.sh upgrade  --host <ip> --ssh-key ~/.ssh/<key> --previous
./reawaken.sh rollback --host <ip> --ssh-key ~/.ssh/<key>
```

`--vanilla` is only needed the first time. After that the host is recognised by its
config, which has no `[arb]` table. Naming a Hexis release with `--fd-tag` on such a host
moves it to the Concorde instead.

What is different from the Concorde, which the rest of this page describes:

- **No arb.** No signer, no Concorde config tables, no Control port, and nothing is fetched
  from Hexis, so `gh` is not needed.
- **Nothing is opened to Hexis.** The firewall gets Firedancer's own p2p UDP ports and
  nothing else. Metrics listen on `127.0.0.1` (`--metrics-address` changes that, and adds
  no firewall rule), which is where perch on the same host reads them.
- **Any cluster.** On mainnet everything below applies. On another cluster the snapshot
  pre-download is left out, because the default mirror is mainnet's (`--snapshot-mirror`
  names one for that cluster), and Jito's tip programs and upload authority must be in
  `validator.sh`, as `arise.sh` writes them, since the built-in defaults are mainnet's.
  `--no-block-engine` runs without bundles.
- **RPC is off unless you pass `--enable-rpc`.** Firedancer runs it by default; these scripts
  turn it off, as on the Concorde, so `cutover` treats both the same way.
- **The release name** is the version the binary reports, or `build-<checksum>` when that
  is not a plain version. It is the directory under `/home/sol/firedancer/releases/`.
- **`system.sh upgrade`** asks for the binary you built: there is no release for it to fetch.

### Between the Concorde and vanilla Firedancer

A host that runs one can be moved to the other with one restart, by `upgrade`:

```bash
# Concorde -> vanilla (or: ./system.sh vanilla --host <ip> ...)
./reawaken.sh upgrade --host <ip> --ssh-key ~/.ssh/<key> --vanilla --fd-binary ./firedancer

# vanilla -> Concorde (or: ./system.sh firedancer --host <ip> ...)
./reawaken.sh upgrade --host <ip> --ssh-key ~/.ssh/<key> --fd-tag 'v26.10.8+concorde.4'
```

- **The binary and the config change together.** One Firedancer's config does not start the other's binary. The new config is shown as a diff; if you decline it, the binary is put back as well and nothing has changed.
- **To vanilla:** the firewall rules that let Hexis reach Control and metrics are removed, metrics move to `127.0.0.1`, and perch is pointed there. The Control rules are left when the Agave client behind Firedancer is the Hexis one, which uses the same port. The arb signer stays at `/home/sol/firedancer/arb-signer.json`, unused. Tell Hexis the host no longer runs the arb.
- **To the Concorde:** mainnet only. The arb signer is the one left on the host, the Hexis Agave client's, or the one you pass (`--hexis-signer`, `--generate-signer`). The Hexis firewall rules are added again. With a Hexis binary given as a file instead of a tag, add `--concorde`: without it a vanilla host treats `--fd-binary` as a vanilla upgrade.
- **`upgrade --previous` does not undo this.** It swaps the binary only. The way back is the same move in the other direction.
- **The restart window** is the upgrade one: 20 minutes with no leader slot, and the snapshot is fetched first.

Behind a plain Agave `validator.sh`, which names no Block Engine, `stage` and `upgrade` on a host that already has a Firedancer config carry over what that config says: its Block Engine and commission, or none.

Neither direction has been run on a real host yet. Use `--dry-run` first and read the plan and the config it prints.

The config written is the same one the Concorde gets, minus its arb tables. It was checked
key by key against the project's `v26.11.1`, and `stage` checks it with the binary's own
`firedancer mem` before installing it. A vanilla build has not been run through these
scripts on a real host: stage it and read the plan on a testnet or spare machine first.

## FireBAM

[FireBAM](https://github.com/jito-foundation/firebam) is Jito's fork of Firedancer with a BAM tile: [BAM](https://bam.dev/validators/#firebam) orders the block, and the Block Engine settings stay beside it. Like vanilla Firedancer it is published as source only, so the scripts build it on the server.

```bash
# A new server, or a server that runs Jito: builds the newest release on it and stages it.
# The same goal again cuts over.
./system.sh firebam --host <ip> --ssh-key ~/.ssh/<key>

# A tag of your choosing
./system.sh firebam --host <ip> --ssh-key ~/.ssh/<key> --tag v26.11.4

# Later: the newest release, built and restarted onto at a window with no leader slot
./system.sh upgrade --host <ip> --ssh-key ~/.ssh/<key>

# A binary you built yourself, instead of a build on the server
./system.sh firebam --host <ip> --ssh-key ~/.ssh/<key> -- --fd-binary ./firedancer
```

**The build on the server** (`reawaken.sh --fd-build <tag>`, which is what the goal runs):

- The tag is the one `--tag` names. Without one, on mainnet it is the newest release whose notes Jito wrote as "mainnet ready": Jito publishes testnet releases as ordinary releases and says in the notes which cluster each is for, so the newest is often not for mainnet. On another cluster it is the newest release that is not a prerelease. When no release fits, nothing is built and you are asked for a tag or a binary. A tag you name is built as it is: read its notes first.
- The repository is cloned with its submodules into `/home/sol/firedancer/src/firebam` and built there by the validator user, as Jito's [setup guide](https://jito-foundation.gitbook.io/mev/jito-solana/firebam-setup-guide) has it: the tag checked out, `./deps.sh check`, `make firedancer`. A tree last built at another commit is built from clean.
- Root is used for one thing, and only when it is missing: installing `build-essential` and `git`. `deps.sh` asks for nothing else at these tags.
- It runs at low priority on half the host's cores (`-- --fd-build-jobs <n>` sets the number) and takes some tens of minutes. **When a validator is running on the host it says so and asks first**: on a host that is voting, a build can cost vote credits and slots, so build on the standby and move the identity afterwards.
- The binary is staged as `releases/<tag>+firebam`, and the repository, tag and commit it was built from are written beside it in `SOURCE`. From there it goes through the same checks as any other binary: it is run on the host, and the config is checked with its own `firedancer mem`, before anything is put in place.
- A build that fails leaves the host as it was; the compiler output is in `src/firebam/.arise-build.log`.
- Nothing verifies the source beyond the tag name: what Jito publishes under that tag is what is built, and it runs as root. That is the same trust the Jito and Agave builds on the server already take.

Vanilla Firedancer is built the same way when a tag is named: `./system.sh vanilla --host <ip> --ssh-key ~/.ssh/<key> --tag v26.11.4`.

**What the scripts set up:**

- **The config is vanilla Firedancer's with a `[tiles.bam]` table added**, beside the `[tiles.bundle]` table that carries the Block Engine URL, Jito's tip programs and your tip commission over from `validator.sh`. FireBAM is not set up without the Block Engine: a plain Agave host has to be given `--block-engine-url` and `--commission-bps`.
- **The BAM node** is the one you name with `-- --bam-url <url>`; else the one already in the Firedancer config; else the node a Jito BAM `validator.sh` names; else Jito's address for the cluster (`http://mainnet.bam.jito.wtf:50055`, `http://testnet.bam.jito.wtf:50055`), which routes to the nearest node. On a new server it is the node of the Jito region. FireBAM reaches the node on port 50055, so a URL with no port is given that one.
- **Nothing is opened in the firewall.** BAM is outbound TCP to the node on ports 50055 and 50056.
- **No arb**, no signer, no Control port, nothing fetched from Hexis, metrics on `127.0.0.1`, any cluster BAM runs on: everything said about vanilla Firedancer above holds.
- **A host staged this way is recognised afterwards** by the `[tiles.bam]` table in its config. `./system.sh vanilla` or `./system.sh firedancer` moves it to another Firedancer in one restart, and `./system.sh firebam` moves a vanilla, FireYuca or Concorde host to FireBAM the same way.

Once the host has caught up:

```bash
sudo /home/sol/firedancer/firedancer get-bam --config /home/sol/firedancer/config.toml
curl -s http://127.0.0.1:7999/metrics | grep -E '^bam_is_(enabled|healthy|stream_live)'
```

All three metrics read 1 when it is connected. BAM connects only to a validator with leader slots coming up, so a host still on its unstaked identity stays unconnected until the staked identity is moved onto it. The BAM table is read at startup: change the node by staging again, or at run time with `firedancer set-bam`.

## A new server (Hexis Concorde)

```bash
./arise.sh --host <ip> --ssh-key ~/.ssh/<key> --identity <staked_identity.json> \
    --vote-account <pubkey> --network mainnet --commission-bps <bps> \
    --client firedancer --fd-tag '<tag>'
```

`arise.sh` provisions the host and writes `validator.sh` as the record of the validator's settings (identity, vote account, entrypoints, Block Engine, shred receivers), leaves `sol.service` disabled, then runs `reawaken.sh stage` for you — the same staging a migrated host gets. Staging starts nothing. Start it by running the same goal again (`./system.sh firedancer --host <host> --ssh-key <key>`): with nothing running there is nothing to stop, so it checks the config, asks once and starts `firedancer.service`. Pass `--hexis-signer <signing_key.json>` to use the arb signer Hexis issued; otherwise one is generated. There is no Agave client on such a host, so there is nothing to roll back to until you install one beside Firedancer — see [Changing client](arise.md#changing-client-on-a-host-that-already-runs-one).

## Moving to Firedancer (`reawaken.sh`)

`reawaken.sh` moves a validator that is already running — Hexis Agave, Jito or plain
Agave — onto Firedancer with the Hexis Concorde. It reads the existing `validator.sh`
(and `arb-config.toml` on a Hexis host) for the identity, vote account, entrypoints,
known validators, Block Engine settings, shred receivers, arb signer and token ledgers,
so on a Hexis or Jito host there is normally nothing to pass but the release.

```bash
# 1. Stage. Touches nothing that is running; repeat it to change the config or upgrade.
./reawaken.sh stage --host <ip> --ssh-key ~/.ssh/<key> --fd-tag 'v26.10.8+concorde.4'

# 2. Cut over at a safe window: stops Agave, starts Firedancer. Asks first.
./reawaken.sh cutover --host <ip> --ssh-key ~/.ssh/<key>

# Back to Agave, and a read-only report
./reawaken.sh rollback --host <ip> --ssh-key ~/.ssh/<key>
./reawaken.sh status   --host <ip> --ssh-key ~/.ssh/<key>

# A Firedancer host set up by an older copy of these scripts: rewrite its unit so
# every start fetches the snapshot from the mirror when needed, and keep package
# upgrades from restarting Firedancer. Restarts nothing.
./reawaken.sh unit --host <ip> --ssh-key ~/.ssh/<key>

# Later, on a host already running Firedancer: a newer release, or the one before
./reawaken.sh upgrade --host <ip> --ssh-key ~/.ssh/<key> --fd-tag '<newer tag>'
./reawaken.sh upgrade --host <ip> --ssh-key ~/.ssh/<key> --previous
```

`upgrade` stages the release exactly as `stage` does (binary, config refreshed against
that release's Concorde tables, shown as a diff), checks the config with the new binary,
fetches a current full snapshot while the validator still runs, waits for a window with
no leader slot and restarts Firedancer. The validator is not voting until the snapshot
has loaded: about two minutes from a file on disk, about an hour when it has to be
downloaded at start (see below). `--previous` points back at the release that was
active before and restarts; it refuses when that older binary does not accept the
current config.

`cutover` and `rollback` wait for a window with no leader slot for 90 minutes, `upgrade`
for 20; `--min-idle-time` changes either and `--now` skips the wait. The long default is
for what a move between clients can need at worst: a reboot and a full snapshot download.

**The reboot.** Firedancer needs 183 one-GiB pages as contiguous memory. A server that
has been up for a while often cannot provide them (memory is fragmented). `stage` and
`status` print a "Huge pages" line saying how many are needed, how many are reserved and
how long the host has been up; whether the kernel can find the rest is only known once
Agave has stopped. `cutover` therefore does everything else first — Agave stopped and
disabled, jag-snap retired, perch's dead endpoint removed — then gives the page cache
back, compacts memory and starts Firedancer. If the pages still cannot be reserved it
says so and asks to reboot the host (`--yes` answers that too). It then waits for the
host to come back and for `firedancer.service`, which is enabled and takes its pages
first thing. Nothing needs to be run after the reboot. Decline, and it prints the reboot
command and the way back (`rollback`). On a mainnet validator that needed the reboot, it
was voting again about eleven minutes after Agave stopped.

`--dry-run` on any mode prints the plan, the full `config.toml` and the unit without
changing the host or asking for sudo.

What `stage` does:

- picks the build for the host's CPU (`-zen5`, `-zen4`, or the generic AVX2 one),
  downloads it with `gh`, verifies the checksum, and installs it under
  `/home/sol/firedancer/releases/<tag>/` behind a `firedancer` symlink;
- installs the arb signer root-owned (Firedancer reads it as root at boot);
- writes `config.toml`: the migrated settings plus the Concorde's own tables, fetched
  from the Hexis docs so they match the release, and **checks it with `firedancer mem`
  against the real binary before putting it in place** — Firedancer refuses to boot on
  a key it does not know;
- raises `fs.nr_open` to the unit's open-file limit and installs log rotation for the
  Firedancer log;
- installs `firedancer.service`, not enabled, with `Conflicts=sol.service` so the two
  clients can never run the same identity at once;
- opens Control (18082) to the two Hexis addresses, metrics (7999) to one, and
  Firedancer's p2p UDP ports;
- keeps snapshot downloads to the validators `validator.sh` names with `--known-validator`
  when there are three or more. `--snapshot-allow-any` takes them from any gossip peer
  instead, which is Firedancer's own default.

A plain Agave host has no Block Engine or arb signer to carry over: pass
`--block-engine-url` and `--commission-bps` (or `--no-block-engine`), and
`--hexis-signer`. A Jito host needs only `--hexis-signer`.

Things that change on Firedancer:

- **The arb starts enabled.** There is no `arb-enable.sh` step; Hexis controls it over
  the Control port.
- **No snapshots, no jag-snap.** Firedancer loads a snapshot on every start, makes
  none (`[layout] enable_snapshot_production` is off and marked unsupported in this
  release), and does not advertise an RPC address in gossip, so the host cannot be a
  snapshot source. Left alone, every start downloads the full snapshot from
  the trusted peers (about an hour for 117 GB at 33 MB/s), so `cutover` and `upgrade` put
  a current one on disk first, while the validator still runs:
  - `cutover` links Agave's newest full snapshot and incremental into Firedancer's
    snapshot directory.
  - `cutover` and `upgrade` fetch the current full snapshot from an HTTP mirror, when
    it is newer than what is on disk. `--snapshot-mirror` takes one or several,
    separated by commas; the default is our own, `https://snapshots.chimpions.art/mainnet`
    ([chimp-snap](https://github.com/TheChimpions/chimp-snap)), then
    `https://snapshots.avorio.network/mainnet-beta`. Each is asked what it serves, and the
    newest snapshot is fetched from the first mirror that can deliver it, so one that is
    down or a snapshot behind does not stand in the way. A mirror's file is taken
    only when a validator on the snapshot allow list serves a full snapshot with the
    same slot and hash. The downloaded file is then checked against the SHA-256 the
    mirror publishes in `latest.json`, when it publishes one (ours does): a file that
    does not match is discarded. That catches a damaged download; the trust still
    comes from the allow list, since the checksum is the mirror's own. When this does not
    leave a current snapshot on disk (the mirrors are down, no trusted validator serves
    their file, the download did not finish or did not match its checksum), they say why and ask again before anything
    is stopped, because the restart then takes about an hour instead of minutes. `--yes`
    goes on without asking.
  - **Every start of `firedancer.service` does the same**, as a pre-start step
    (`/usr/local/sbin/firedancer-snapshot-prefetch`, root's file). That is what covers a
    crash, a reboot, or a restart nobody planned: without it such a start is the hour's
    download. It runs after `configure`, so the huge pages are taken first; it fetches
    nothing when the snapshot on disk is still the one the cluster is on, which takes
    about a second to find out; and it can never stop a start — on any failure, or
    after 15 minutes, Firedancer starts and downloads from its peers as before. On a
    host that has never run a validator it asks a public RPC endpoint where the
    trusted validators serve their snapshots.

  The file is fetched in 1 GiB pieces, eight at a time, each written straight to its
  place and retried by itself, so a dropped connection costs one piece, not the whole
  download. After a fetch, the two newest full snapshots are kept and older ones are
  removed with their incrementals. `--no-snapshot-prefetch` turns all of it off:
  given to `stage` or `unit`, it leaves the pre-start step out of the unit.

  `stage` writes the unit with the pre-start step, so a fresh install and a host moving
  from Agave both get it. A host staged before this existed gets it from
  `reawaken.sh unit`, which rewrites the unit and the script and restarts nothing.

  Firedancer starts from the local file when a trusted peer still serves incrementals
  built on that full slot; if anything above fails, it downloads as before. Measured on
  one host: about 600 MB/s from the mirror against 33 MB/s from the trusted peer, and
  under four minutes from the restart to the tip once the file was on disk.

  `cutover` stops the jag-snap container and closes 18899/tcp; `rollback` starts it and
  reopens the port. Stake that depends on serving snapshots (JagPool) does not carry
  over to a Firedancer host.
- **The Block Engine connection sleeps.** Firedancer connects to the Jito Block Engine
  only around its leader slots; `bundle_conn_state` 3 (sleeping) between them is normal.
- **No BAM.** The Hexis Agave build has `--bam-url`; this Firedancer build has no
  equivalent.
- **RPC is off** in the Concorde build (its core goes to the arb tiles), so
  `solana catchup --our-localhost` stops working on that host. `--enable-rpc` turns it
  back on.
- **Memory.** About 190 GiB is locked as huge pages while Firedancer runs. `rollback`
  releases it before starting Agave.
- **Cluster metrics.** `SOLANA_METRICS_CONFIG` is replaced by Firedancer's telemetry,
  which the generated config keeps on.

## perch on a Firedancer host

A cutover to Firedancer also takes this host's own RPC out of perch's `[[endpoints]]`
(Firedancer runs without RPC, so perch would never see the validator recover), keeps the
old file as `config.toml.bak-pre-firedancer`, and restarts perch. `rollback` puts it back.

The same cutover points perch at **Firedancer's own metrics**, when the host runs perch
1.6.0 or newer: it adds `firedancer_url` to the `[[hosts]]` entry for this machine, using
the address and port under `[tiles.metric]` in Firedancer's config. perch then reports
what Firedancer says about itself — voting, replay, turbine, a hung tile, how full the
accounts index is — which is the local view a validator without RPC otherwise lacks. No
firewall change is needed: perch is on the same machine. An older perch refuses a config
with that key, so it is left alone and you are told to upgrade it; run `cutover` again
afterwards (on a host already on Firedancer it only does the leftover steps, this one
included). The new config is checked with perch itself before it replaces the old one,
and `rollback` takes the line out again. A fresh `arise.sh --client firedancer` install
gets this too: `arise.sh` writes the `[[hosts]]` entry and the cutover that first starts
Firedancer fills it in.

## Swapping the staked identity

`arise.sh` starts a validator on an unstaked identity (`identity.json` is a symlink to
`unstaked_identity.json`); see [exchange.md](exchange.md). With Firedancer on either side the
steps are the same three (step down,
carry the vote history, step up) but the commands differ. `exchange.sh` runs them for any
pairing, two Firedancer hosts included (the one holding the identity then needs Firedancer
26.11 or newer, for its `wait` command). By hand they are as below.

```bash
# Host giving up the staked identity
#   Agave:
agave-validator -l /mnt/ledger wait-for-restart-window --min-idle-time 2 --skip-new-snapshot-check
agave-validator -l /mnt/ledger set-identity ~/unstaked_identity.json && ln -sf unstaked_identity.json ~/identity.json
#   Firedancer (wait needs root; set-identity runs as the validator user):
sudo ~/firedancer/firedancer wait --config ~/firedancer/config.toml --min-idle-seconds 120
~/firedancer/firedancer set-identity ~/unstaked_identity.json --config ~/firedancer/config.toml \
  && ln -sf unstaked_identity.json ~/identity.json

# Carry vote_history-<staked pubkey>.bin to the other host, into the directory its
# client reads: /mnt/ledger for Agave, /mnt/ledger/firedancer for Firedancer.
#   From Agave the file is     /mnt/ledger/vote_history-<pubkey>.bin
#   From Firedancer it is      /mnt/ledger/firedancer/vote_history-<pubkey>.bin.bak
#   (Firedancer renames the outgoing identity's file when it steps down; copy it to
#   the plain .bin name on the other side.)

# Host taking the staked identity, on Firedancer
~/firedancer/firedancer set-identity ~/staked_identity.json \
  --vote-history-file /mnt/ledger/firedancer/vote_history-<pubkey>.bin \
  --config ~/firedancer/config.toml \
  && ln -sf staked_identity.json ~/identity.json
```

- `--config` is required on every `firedancer` command; without it the command builds a
  default setup, finds no arb signer and refuses.
- `set-identity` changes the running validator only. The config points at
  `identity.json`, so the `ln -sf` is what makes it hold across a restart, on both hosts.
- Firedancer reads a vote history written by Agave, both at boot and through
  `set-identity`.
- Check that the two hosts' unstaked identities are different keys before you start.

## Troubleshooting

**`cutover` says Firedancer "could not reserve its 1 GiB pages"** — expected on a server that has been up for a while. Answer yes to the reboot it offers, or reboot the host yourself; Firedancer starts on its own and nothing needs to be run afterwards. See [the reboot](#moving-to-firedancer-reawakensh).

**A `firedancer` command says `[arb.signer_key_path] is empty`** — it was run without `--config /home/sol/firedancer/config.toml`.

**`firedancer wait` says "insufficient permissions"** — it needs `sudo`.

**Firedancer restarted on its own, around the time of the nightly package updates** — `needrestart` restarts every service whose libraries an upgrade replaced, and an automatic libc6 update is enough. `ps` shows it while it happens as `systemctl restart ... firedancer.service ...` under `unattended-upgrade`, and `/var/log/apt/history.log` has the upgrade at the same minute. `cutover`, `upgrade` and `unit` write `/etc/needrestart/conf.d/90-validator.conf`, which takes `firedancer.service` and `sol.service` out of that; on a host set up before they did, `./reawaken.sh unit` adds it and restarts nothing. Security updates still install, and Firedancer picks the new libraries up at its next restart.

**Firedancer downloads the full snapshot at start anyway** — the pre-start step did not put a current one on disk. `journalctl -u firedancer | grep 'snapshot pre-download'` says why: the mirror did not answer, no trusted validator served the same snapshot, or the download ran past its deadline. The download from the peers takes about an hour; nothing is wrong. A host staged by an older copy of these scripts has no pre-start step at all: `./reawaken.sh unit` adds it.
