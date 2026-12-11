# Yuca: FireYuca and AgaveYuca

Yuca is a leader client. In your leader slots a Yuca builder builds the block and your validator executes and shreds it. When no builder is active (its session dropped, or it sent no heartbeat for 6 s) the validator builds its own block. Two validator builds carry the client:

- **FireYuca**, Firedancer with the client: [yuca-gg/fireyuca](https://github.com/yuca-gg/fireyuca). Releases are tagged `v<Firedancer>+fireyuca.<N>`.
- **AgaveYuca**, jito-solana with the client: [yuca-gg/agaveyuca](https://github.com/yuca-gg/agaveyuca). Releases are tagged `<jito-solana tag>+agaveyuca.<N>`.

Both repositories are public, so nothing here needs `gh` or a GitHub login. A release is downloaded on your machine with `curl`, checked against the checksum file of its release, and streamed to the server. A release with no checksum for the file is refused.

Their READMEs are the reference for the client itself: what each log line means, the metrics to alert on, and troubleshooting. This page is how these scripts install it and move a host onto it.

## Before the first start: the Yuca team's list

The builders accept sessions only from identities on their list, and open their port only to addresses on it. Send the team:

- the validator identity pubkey (`staked_identity.json`);
- the unstaked identity each host stands by under (`unstaked_identity.json` on that host: every host these scripts set up has its own);
- the public IPv4 of every host that will run the client, spares included.

They answer with the builders' addresses, primary first. Those go to the scripts as `--yuca-builders <host:port>[,<host:port>]`, or in the environment as `YUCA_BUILDERS`. Once a host has them they are read back from it (`validator.sh`, the Firedancer config, or the flags `arise.sh` recorded), so they are given once.

Staging FireYuca and installing AgaveYuca both end by printing the two pubkeys and the address of the host, ready to send.

The connection to a builder is plaintext gRPC on outbound TCP 18200, and the builder's shred receivers take outbound UDP. Nothing new listens on the host and no firewall rule is added.

## A new server

```bash
# FireYuca. Provisions the host and stages Firedancer; starts nothing.
./system.sh fireyuca --host <ip> --ssh-key ~/.ssh/<key> -- \
    --root-user root --identity <staked_identity.json> --vote-account <pubkey> \
    --network mainnet --commission-bps <bps> \
    --yuca-builders <primary>:18200,<secondary>:18200
# The same goal again cuts over: checks the config, asks once, starts firedancer.service.
./system.sh fireyuca --host <ip> --ssh-key ~/.ssh/<key>

# AgaveYuca. --start starts it at the end of the run.
./system.sh agaveyuca --host <ip> --ssh-key ~/.ssh/<key> -- \
    --root-user root --identity <staked_identity.json> --vote-account <pubkey> \
    --network mainnet --commission-bps <bps> --jito-region frankfurt \
    --yuca-builders <primary>:18200,<secondary>:18200 --start
```

Without a release named, the newest one is used. `--tag <tag>` on `system.sh` holds it to one. A new host comes up on its own unstaked identity, so it can be started while another host still votes; `./system.sh exchange` then moves the staked identity (see [Moving the identity](#moving-the-identity)).

The same through the scripts themselves: `arise.sh --client firedancer --yuca` (or `--fd-tag '<FireYuca tag>'`, which says the same) and `arise.sh --client jito --yuca [--yuca-tag <tag> | --yuca-binary <path>]`.

## A server that already runs a validator

| The host runs | `fireyuca` | `agaveyuca` |
|---|---|---|
| Jito, plain Agave, Hexis Agave | `reawaken.sh stage`, then the same goal cuts over | `arise.sh` with the host's recorded flags and `--yuca` added |
| AgaveYuca | stage, then cutover. The builders are read from `validator.sh` | already there (`upgrade` for a newer release) |
| Firedancer with the Hexis Concorde, vanilla Firedancer | `reawaken.sh upgrade`: one restart | `arise.sh` installs it behind Firedancer, then `reawaken.sh rollback` starts it |
| FireYuca | already there (`upgrade` for a newer release) | back, when AgaveYuca is the client behind it; otherwise as the row above |

```bash
./system.sh fireyuca  --host <ip> --ssh-key ~/.ssh/<key> -- --yuca-builders <a>:18200,<b>:18200
./system.sh agaveyuca --host <ip> --ssh-key ~/.ssh/<key> -- --yuca-builders <a>:18200,<b>:18200
./system.sh upgrade   --host <ip> --ssh-key ~/.ssh/<key>     # newest release of what the host runs
```

At a terminal the builders are asked for when the host does not already name them.

Things that change with the move:

- **BAM goes.** AgaveYuca refuses to start with `--bam-url`, so the `agaveyuca` goal takes `--bam` out of the host's flags, and `arise.sh --yuca --bam` is refused. The Block Engine flags stay: the client needs them.
- **The Hexis arb goes.** Leaving the Concorde for FireYuca removes the firewall rules that let Hexis reach Control and metrics; the arb signer is left on disk, unused. Tell Hexis.
- **From AgaveYuca to the Hexis Agave client** goes through Jito (`jito`, then `hexis`): `ascend.sh` patches the `validator.sh` it finds, and AgaveYuca's puts its own binary first.

## What is installed

**FireYuca** is set up the way [vanilla Firedancer](firedancer.md#vanilla-firedancer) is: no arb signer, nothing opened to Hexis, metrics on `127.0.0.1:7999`, RPC off unless `--enable-rpc`. On top of that:

- the binary is the release's build for the host's CPU (`firedancer-linux-amd64`, `-zen4` or `-zen5`), and needs glibc 2.38 or newer;
- `config.toml` gets the client's table, and no `[consensus] alpenglow` key, which this Firedancer only warns about:

  ```toml
  [tiles.yucacl]
      enabled = true
      builders = [ "<primary>:18200", "<secondary>:18200" ]
  ```

- `bundle_streams` is written only when `--yuca-bundle-streams <1-4>` is given; otherwise the build's default applies.

A host is recognised as FireYuca by that table, so later runs of `reawaken.sh` need no flag. `reawaken.sh stage|upgrade --yuca` with no `--fd-tag` takes the newest release.

The client adds a tile: one more CPU core and 64 MiB of huge pages. `reawaken.sh` checks the config with `firedancer mem` before installing it, so a host too small for it is refused there.

**AgaveYuca** goes into `/home/sol/yuca/releases/<tag>/agave-validator`, with `/home/sol/yuca/agave-validator` a link to the active one. `validator.sh` puts that directory first on `PATH` and adds `--yuca-builders` (and `--yuca-bundle-streams` when given). Nothing is built on the host; the prebuilt Solana CLI is installed beside it for `solana` and `solana-keygen`. A binary whose `--version` does not end with `client:AgaveYuca` is not installed.

## Check it

```bash
# FireYuca (as the admin user: it needs root)
sudo /home/sol/firedancer/firedancer get-yucacl --config /home/sol/firedancer/config.toml

# AgaveYuca (as the validator user)
/home/sol/yuca/agave-validator --ledger /mnt/ledger get-yuca-config
```

Both sessions should be `healthy`, with `active=0`. `active=none` with both healthy means the Block Engine has not reported a block builder yet. `auth_fail` in the log means the identity this host runs is not on the builders' list; a session stuck at `connecting` means its address is not.

## Moving the identity

A builder keeps one session per identity, so the host giving the identity up always lets go first. `./system.sh exchange --from <host> --to <host>` does it in that order, with the vote history carried across, for any pairing of Agave-family and Firedancer hosts. The client reconnects under the new identity by itself.

Between two Firedancer hosts the window with no leader slot is found with `firedancer wait` on the host that holds the identity, so that one needs Firedancer 26.11 or newer. That command runs as root, through the admin user (`--admin-user`, default `monarch`). Firedancer's own failover (`firedancer failover promote` on the spare, TCP 8010 open between the two, described in the FireYuca README) is the other way to do it; `exchange` does not use it, and needs no connection between the two hosts.

## Not handled

- Nothing restricts outbound traffic to the builders' addresses. The session authenticates the validator to the builder, not the builder to the validator.
- No perch check reads the client's metrics (`yucacl_healthy`, `yucacl_state`, the AgaveYuca datapoints).
- None of this has been run against a real host yet. Stage on a spare or read a `--dry-run` first.
