# Moving the staked identity: `exchange.sh`

A new host starts its validator with an **unstaked identity** via a symlink:

```bash
ls -la ~/identity.json
# identity.json -> unstaked_identity.json
```

To go live, move the staked identity from the host that holds it to this one with `exchange.sh`, run from your machine:

```bash
./system.sh exchange --from <host that is voting> --to <this host> --dry-run   # reads both, changes nothing
./system.sh exchange --from <host that is voting> --to <this host>
```

It waits for a window with no leader slot, drops the old host to its unstaked identity, passes the vote history file to the new host through your machine, and gives the new host the staked identity. `identity.json` is repointed on both, so a restart of either keeps what it was given. Neither host logs in to the other, so no key of one is placed on the other. If the new host does not take the identity, the old one is given it back.

- Either host may run Agave (Jito and Hexis included) or Firedancer, in any pairing, so a move can be undone by swapping `--from` and `--to`. Between two Firedancer hosts the window with no leader slot is found with `firedancer wait` on `--from`, which needs Firedancer 26.11 or newer there and runs as root through the admin user (`--admin-user`, default `monarch`); `--no-vote-history` then also needs `--rpc-url`. The steps by hand are in [docs/firedancer.md](firedancer.md#swapping-the-staked-identity).
- It logs in as the validator user only, and needs no sudo on either host. The one exception is between two Firedancer hosts, where `firedancer wait` on `--from` has to run as root: the admin login and sudo are checked before anything is asked or changed.
- The new host must be running, caught up, and have the same `~/staked_identity.json`. The script refuses otherwise, and also when the two hosts share an unstaked identity.
- `--no-vote-history` passes no file. It waits until everything the old host can have voted on is finalized, then gives the identity over. Use it when the new host cannot read the file the old one writes.

Do not just `ln -sf` the staked identity by hand without understanding vote history handling.

`./system.sh exchange --help` lists every option.
