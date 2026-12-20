# Security

These scripts log in to a server as root-equivalent, handle validator keypairs, and decide what a firewall lets through. This file covers how to report a problem, how to get a copy of the scripts you can verify, and everything they download. What they trust, what they hold to, where that stops, and what the last review found is in [docs/security-model.md](docs/security-model.md).

## Reporting a vulnerability

Please do not open a public issue for something that could put a validator or its keys at risk. Use GitHub's private reporting instead: the repository's **Security** tab, then **Report a vulnerability**. Include the script and flags involved, what you expected, what happened, and whether a live host is affected.

You should hear back within a few days. Fixes land on `main` and go out as a new release; there are no maintained older branches, so the fix for any version is the current one.

Ordinary bugs — a step that fails, a wrong default, a confusing message — are welcome as normal issues.

## Getting a copy you can trust

Run a release, not whatever `main` happens to be. A release is a signed tag `v<version>`; from that tag, the Release workflow builds `arise-<version>.tar.gz`, records its SHA-256 in `SHA256SUMS`, and signs a build provenance attestation that says which commit and which workflow run produced it. There are three ways to get one, and each can be checked.

**A checkout of the tag**

```bash
git clone https://github.com/TheChimpions/arise && cd arise
git tag -v v<version>          # must verify against the maintainer's key
git checkout v<version>
./system.sh --version
```

The maintainer's signing key is the one on their GitHub profile, which is also what makes GitHub show the tag as Verified. A tag that does not verify should not be run against a host that holds keys.

**The release tarball**

```bash
gh release download v<version> --repo TheChimpions/arise
gh attestation verify arise-<version>.tar.gz --repo TheChimpions/arise
shasum -a 256 -c SHA256SUMS
tar xzf arise-<version>.tar.gz && cd arise-<version> && ./system.sh --version
```

`gh attestation verify` checks that the file was built by this repository's own workflow from the tagged commit; it fails for a file that was built anywhere else or changed afterwards.

**Homebrew**

```bash
brew tap thechimpions/arise https://github.com/TheChimpions/arise
brew install arise
arise --version
```

The formula is in this repository (`Formula/arise.rb`). It names the release tarball and its SHA-256, and Homebrew refuses a download that does not match. That is the same file `gh attestation verify` checks, so you can verify it once yourself: `gh attestation verify "$(brew --cache arise)" --repo TheChimpions/arise`. Installed this way the command is `arise` instead of `./system.sh`, and credentials you save at a prompt go to `~/.config/arise/hexis.env`.

Whichever way: the scripts are plain bash. Reading `system.sh` and the script a goal hands over to, before the first run against a host that holds keys, is time well spent.

## What is downloaded, and how it is checked

Nothing fetched from the network is piped into a shell. Each item below is the trust you are extending when you run these scripts.

| What | From | Checked how |
|---|---|---|
| Jito or Agave source | the client's GitHub repository over HTTPS, at the tag you name | The tag is checked out and built on the server. Nothing verifies who signed the tag |
| Rust toolchain installer | `static.rust-lang.org`, a pinned rustup release | SHA-256 recorded in `arise.sh`; the installer is not run on a mismatch. rustup then fetches the toolchain itself, over HTTPS, with its own checks |
| Prebuilt Solana CLI (only when nothing is built from source) | `release.anza.xyz/stable/install` | Downloaded to a file and run as the validator user. **Not pinned and not checksummed.** The CLI it installs generates the unstaked identity |
| Hexis Agave client and Firedancer with the Concorde | a private GitHub repository, downloaded on your machine with `gh` | SHA-256 against the checksum file published with the release, before upload. A release with no checksum file, or none for that asset, is refused. A binary you pass yourself (`--hexis-binary`, `--fd-binary`) is not checked: that is yours to verify |
| The Concorde's config tables | a branch of the Hexis docs repository, read on your machine with `gh` | **Not checksummed.** They become part of the config of a binary that starts as root. `--concorde-tables` takes a file of your own |
| AgaveYuca and FireYuca | the public `yuca-gg` GitHub releases, over HTTPS (TLS 1.2 or newer) | SHA-256 against the checksum file in the same release. The newest release is taken when you name none (`--tag`, `--yuca-tag`). The checksums come from the same release, so this catches a damaged file, not a compromised publisher |
| Vanilla Firedancer | built by you from `firedancer-io/firedancer` and passed with `--fd-binary` | Not checked, and it runs as root. The source tag, and what the project's `deps.sh` fetches while building, are yours to verify |
| FireBAM | built on the server from `https://github.com/jito-foundation/firebam` at a release tag (its submodule, `jito-labs/bam-protos`, comes with it), or built by you and passed with `--fd-binary` | Not checked beyond the tag name, and it runs as root. The commit built is written beside the binary (`releases/<tag>+firebam/SOURCE`). The build runs as the validator user; root only installs `build-essential` and `git` from the distribution |
| perch watchtower (installed unless `--no-perch`) | its GitHub release, the latest unless `--perch-version` names one | `install.sh` is checked against the release's `SHA256SUMS` before it runs as root, and it checks the binary the same way. Same publisher, same caveat |
| `node_exporter`, base packages | Ubuntu's archive, with `apt` | apt's signed package lists |
| The first full snapshot: on a new mainnet Jito or Agave host, and before every Firedancer start | two HTTPS mirrors by default (`snapshots.chimpions.art`, `snapshots.avorio.network`), or `--snapshot-mirror` | Taken only when a validator on your known-validator list serves a full snapshot with the same slot and hash; that question is asked over plain HTTP, and the validators' addresses may come from `api.mainnet-beta.solana.com`. The file is checked against the SHA-256 the mirror publishes when it publishes one. None of that makes the mirror trusted: the validator verifies the contents when it loads them. `--no-snapshot-prefetch` turns it off |

Addresses are copied into the scripts, and you inherit them unless you pass your own. Jito's tip programs, merkle upload authority, Block Engine and shred receiver endpoints carry the date and the page they were taken from, next to the value. The cluster entrypoints and known validators (who you take snapshots from), the DoubleZero shred receiver, and the Hexis program, profit pool and marginfi addresses are copied in without one. They are other people's addresses and can change. Check them against the source before a mainnet install.

With `--hexis`, and on a Firedancer host with the Concorde, a Control port (18082) listens on every interface, and the firewall lets in only addresses Hexis operates: `188.40.61.182`, and `146.71.98.50` as well on Firedancer, which also answers that first address on its metrics port (7999). The firewall rule is the only thing restricting them, so `ufw` has to be on; `ascend.sh` says so when it is not.

## For maintainers: cutting a release

```bash
echo <version> > VERSION           # in a pull request, merged to main first
git tag -s v<version> -m "v<version>"
git push origin v<version>
```

The Release workflow refuses a tag that is not annotated, does not match `VERSION`, or is not on `main`; runs the tests; then publishes the tarball, `SHA256SUMS` and the attestation. Afterwards, put the new URL and the SHA-256 from `SHA256SUMS` into `Formula/arise.rb`.

Signing needs a key git knows about (`git config user.signingkey`, with either GPG or `gpg.format ssh`) and the public half on the maintainer's GitHub profile.
