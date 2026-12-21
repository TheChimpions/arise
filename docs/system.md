# `system.sh`: the one script you run

`system.sh` looks at a host, says how it is doing and what can be done from there, and hands each step to the script that owns it. The other scripts name it, not themselves, when they tell you what to run next. The short version is in the [README](../README.md).

```bash
# What does this host run, and what can be done from here?
./system.sh --host <ip> --ssh-key ~/.ssh/<key>

# Or name the goal straight away: upgrade | jito | agave | hexis | firedancer | vanilla | agaveyuca | fireyuca | firebam
./system.sh upgrade --host <ip> --ssh-key ~/.ssh/<key>
```

## A server with no validator yet

At a terminal, `system.sh` sets it up from there. With no goal it asks which client the server should run, and then for what only you can give:

- the path to your `staked_identity.json`
- the vote account
- the cluster (Enter for mainnet)
- the Jito tip commission, on mainnet, for every client but plain Agave
- the Yuca builders, for `agaveyuca` and `fireyuca`
- the login your provider gave you (Enter for `root`), when the validator user does not exist yet

It then shows the command those answers make, so the same run can be repeated without the questions, and runs `arise.sh` once you answer `y`. An empty answer where there is no default stops, with nothing changed. Anything given after `--` is not asked for, and every [`arise.sh` flag](arise.md#flags) can be given there. Run from a script or a pipe it asks nothing and prints the command to complete.

**A server that does not know your key yet.** Before it runs the setup, `system.sh` tries the provider's login (`--root-user`, default `root`) with your key. If the server refuses the key but takes a password, it offers to add the key to that login's `authorized_keys`. On a `y`, ssh itself asks for the password, once: nothing typed passes through these scripts, and a wrong password is one failed login, not several. The setup then turns password logins off. A server that takes no password is not offered this: add the key through your provider's panel or console. It is not offered with `--print` or `-- --dry-run`, which change nothing, or when there is no terminal to ask at.

## A server that already runs a validator

Without a goal the report itself changes nothing. At a terminal it ends with a list of the
moves: the arrow keys (or `j` / `k`) move through it, Enter takes the line you are on, and
`q`, Esc or the last line leaves the host as it is. Run from a script or a pipe, it asks
nothing and only reports.

It then stays with you through the move:

- What a move needs and you did not give is asked for: the Yuca builders for `agaveyuca` and `fireyuca`, the arb signer's path for `hexis` and `firedancer` (Enter has one made on the host), the binary you built for `vanilla`, your `staked_identity.json` for `jito` and `agave`, and the Block Engine for the first Firedancer on a plain Agave host. A file can also be given after `--`, e.g. `-- --fd-binary <path>`.
- Moving from an Agave-family client to either Firedancer is two steps. When staging has worked it says so and asks whether to cut over now; anything but `y` leaves the host staged, and the same goal picks it up later.
- Moving between the two Firedancers is one step and one restart.
- A step that fails is reported with its exit status, nothing further is run, and you are
  pointed back at the report to see what state the host is in.
- Nothing stops or starts a validator without asking: `ascend.sh` and `reawaken.sh` ask themselves, and `system.sh` asks before it runs `arise.sh`, which does not.

`--print` shows the command behind each move, the `--tag` note, and, where the settings a host was set up with are recorded nowhere, the command to complete. With a goal it shows that goal's command without running it.

**Colour.** At a terminal the report is coloured: green for what is well, yellow for what
wants a look (a pending reboot, a disk over 80%, a host check that found something), red
for what is wrong (delinquent, slots behind, a disk over 90%, a unit that is not active).
In `arise.sh` and the other scripts each `Step N` line is a heading. Piped or redirected
output is plain text, the same words without the colour. `NO_COLOR=1` turns colour off at
a terminal, and `FORCE_COLOR=1` turns it on without one, for `| less -R`.

**Hosts from your SSH config.** `--host` also takes a `Host` alias from `~/.ssh/config`,
in all four scripts. The address comes from the alias's `HostName`, and with no
`--ssh-key` the key is its first `IdentityFile` that exists:

```bash
./system.sh --host chimp_main
./system.sh upgrade --host chimp_main
```

The commands `system.sh` prints then use the alias too. The alias's `User` is not used:
the scripts log in as the validator user and the admin user whatever the config says, so
`--admin-user` is still yours to pass. An alias with its own `Port`, `ProxyJump` or
`ProxyCommand` is connected to through the alias itself, so ssh keeps applying them;
such an alias needs a name without an underscore.

It shows the client and release the host runs, whether Firedancer is installed, staged
or running, the newest Hexis Agave and Firedancer releases, and each move that is possible
from there: as `./system.sh <goal> ...`, which is the command to run, with the `ascend.sh`
or `reawaken.sh` command that goal runs shown under it.

**How the validator is doing.** The report asks the validator's own RPC on the host
(`127.0.0.1`, the `--rpc-port` in `validator.sh`) and shows:

- which key file `identity.json` points at, its pubkey, and whether the vote account
  votes through it, which is what tells the voting node from a spare
- the version the running Jito or Agave validator reports of itself (a Hexis host is named by its release)
- whether the node is caught up or how many slots behind, and how long the service has run
- the vote account: voting or delinquent, slots since its last vote, active stake
- time to this identity's next leader slot and how many are left this epoch
- how full the ledger, accounts and root disks are
- clock sync, a pending reboot, and whether perch is running

Sync, vote and leader lines are the node's own view: a node that is far behind is also
behind on who is delinquent. A line whose value could not be read is left out. On a
Firedancer host nothing answers on the RPC port unless it was staged with
`--enable-rpc`, and the report says so; the identity, disk and host lines are still shown.

**Admin user.** The other scripts do their root work through an admin user, `monarch` by
default. On a host where that login does not take your key (one set up before the admin
user existed, say), `system.sh` tries the host's other login accounts with the same key
and uses the first that gets in and holds sudo. It says which one it found, and every
command it prints or runs carries `--admin-user <name>`. An `--admin-user` you pass is
used as given.

**The flags the host was set up with.** Jito and plain Agave are built on the host by `arise.sh`, which rewrites `validator.sh` from its flags every time it runs. It ends each run by writing those flags to `/home/sol/.arise-flags` (mode 600), and `system.sh` reads them back to run the `jito`, `agave` and (on a Jito or plain Agave host) `upgrade` goals with the same settings and only the client changed. Never written: the Hexis credentials, `--metrics-config`, paths to files on your machine (`--identity`, `--ssh-key`, `--hexis-binary`, `--fd-binary`, `--hexis-signer`, `--hexis-config`, `--concorde-tables`), `--host` and the users, and what only applied to one run (`--restart`, `--start`, `--dry-run`, `--confirm-format`, the restart window). Add any of those you used after `--`. A release picked from the list and a commission typed at the prompt are recorded as if they had been flags. The validator user owns the file, so `system.sh` takes only lines that are a plain flag and value (a value that starts with `-` is not one), shows the command built from them, and runs it only after a `y` at a terminal. With nobody at a terminal, as from a script or a cron job, the command is printed and not run.

A host set up before this has no such file. There `system.sh` reads the settings back from the `validator.sh` on the host instead: vote account, cluster, Jito commission, the XDP flags and the metrics endpoint, with `--no-auto-disks` and `--no-perch` so the disks and perch are left as they are. That is a reconstruction, so it is treated with more care:

- It is only run at a terminal, after the command and a warning are shown and you answer `y`. From a script it prints the command and stops.
- `arise.sh` sets up a host, not only its client. It rewrites `validator.sh` from the flags, so anything edited there by hand is lost, and it applies its own users, SSH hardening and firewall rules. On a host it did not set up, that can change more than the client. `-- --dry-run` shows what it would run.
- It is not offered when the vote account or cluster could not be read, or when the ledger is not at `/mnt/ledger` or `/home/sol/ledger`, where `arise.sh` would put it. Then you are asked for the vote account and the cluster at a terminal, or give them after `--`: `./system.sh <goal> ... -- --vote-account <pubkey> --network <mainnet|testnet>`.

Before any `arise.sh` run from `system.sh`, the `validator.sh` on the host is copied to `validator.sh.before-arise.<time>`; `arise.sh` itself keeps no copy.

**Host checks.** The report also looks at a few things that are wrong whatever client
runs, each with the command that fixes it: a `/` not owned by root, the validator user
in the `docker` group or holding sudo, a firewall that is off, and keypair files other
users can read. It reads them as the validator user and changes nothing.

A goal names the client the host should end up running, and `system.sh` works out the step from what runs there now:

| From ↓ / goal → | `jito` | `agave` | `hexis` | `firedancer` | `vanilla` |
|---|---|---|---|---|---|
| Jito | already there | `arise.sh` | `ascend.sh migrate` | stage, then cutover | stage, then cutover |
| Plain Agave | `arise.sh` | already there | `ascend.sh migrate` | stage, then cutover | stage, then cutover |
| Hexis Agave | `arise.sh` | `arise.sh` | already there | stage, then cutover | stage, then cutover |
| Firedancer with the Hexis Concorde | back, or `arise.sh` | back, or `arise.sh` | back, or `ascend.sh migrate` then back | already there | `reawaken.sh upgrade --vanilla` |
| Vanilla Firedancer | back, or `arise.sh` | back, or `arise.sh` | back, or `ascend.sh migrate` then back | `reawaken.sh upgrade --fd-tag` | already there |

- **stage, then cutover** is `reawaken.sh stage` on the first call and `reawaken.sh cutover` once that Firedancer is staged. If the other Firedancer is what is staged, the goal stages the one you asked for instead of cutting over to the wrong one.
- **back** is `reawaken.sh rollback`, when the goal is the Agave-family client kept behind Firedancer. For a different one the new client is installed behind Firedancer while it keeps running, and `rollback` then starts it, so the validator is stopped once: `arise.sh` does that for `jito` and `agave`, and for `hexis` it is `ascend.sh migrate` without `--restart` followed by `reawaken.sh rollback`.
- **`arise.sh`** moves use the flags it recorded on the host, or ones read back from `validator.sh` (see above). `system.sh` shows the command, asks for your identity file, and asks once more before running it, because `arise.sh` itself restarts an Agave-family validator at the next window without asking.
- **`agaveyuca`** and **`fireyuca`** are two more goals, for the Yuca leader client: `agaveyuca` is an `arise.sh` move like `jito`, `fireyuca` a Firedancer move like `vanilla` but from a public release. Their table, and the builders they need, are in [docs/yuca.md](yuca.md).
- **`firebam`** is one more, for Jito's Firedancer with BAM: a Firedancer move like `vanilla`, built on the host from `jito-foundation/firebam` at the newest release or the tag `--tag` names. `-- --fd-binary <path>` takes a build of yours instead. See [docs/firedancer.md](firedancer.md#firebam).
- **`upgrade`** is the newest Yuca release on an AgaveYuca or FireYuca host, the newest Hexis release on a Hexis Agave or Concorde host, the newest FireBAM release built on a FireBAM host, a binary you built (or a tag named with `--tag`, built on the host) on a vanilla Firedancer host, and a release you pick from `arise.sh`'s list on a Jito or plain Agave host.

```bash
./system.sh upgrade    --host <ip> --ssh-key ~/.ssh/<key>
./system.sh firedancer --host <ip> --ssh-key ~/.ssh/<key> --print        # show, do not run
./system.sh vanilla    --host <ip> --ssh-key ~/.ssh/<key> -- --fd-binary ./firedancer
./system.sh upgrade    --host <ip> --ssh-key ~/.ssh/<key> -- --dry-run   # passed through
```

`--tag` picks a release other than the newest.

The `agave` goal used to mean "back from Firedancer to whatever ran before". It now means plain Agave everywhere; on a Firedancer host the way back is the goal named after the client behind it (`jito`, `agave` or `hexis`), which the report shows.

Other things it makes of a host:

| The host runs | What happens |
|---|---|
| Any client on testnet or devnet | `hexis` and `firedancer` are not offered: the Hexis builds are mainnet only. `vanilla`, `jito` and `agave` are |
| A Firedancer installed some other way (not in `/home/sol/firedancer`) | reported as what its config says it is, and left alone |
| A validator user other than `sol` | everything except the `arise.sh` moves, which only know `sol` |

`system.sh` only ever fetches the Hexis and Yuca builds. Vanilla Firedancer is yours to build, and Jito and plain Agave are built on the host by `arise.sh`.

A cutover that needed a reboot (see [docs/firedancer.md](firedancer.md#moving-to-firedancer-reawakensh)) leaves its last steps undone, because
Firedancer comes up by itself after the reboot. `system.sh` sees that jag-snap is still
listening or that perch still watches the old RPC port, and sends the `firedancer` goal
back to `cutover`, which then only does those steps.
