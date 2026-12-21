#!/usr/bin/env bash
#
#  ██████╗ ███████╗ █████╗ ██╗    ██╗ █████╗ ██╗  ██╗███████╗███╗   ██╗
#  ██╔══██╗██╔════╝██╔══██╗██║    ██║██╔══██╗██║ ██╔╝██╔════╝████╗  ██║
#  ██████╔╝█████╗  ███████║██║ █╗ ██║███████║█████╔╝ █████╗  ██╔██╗ ██║
#  ██╔══██╗██╔══╝  ██╔══██║██║███╗██║██╔══██║██╔═██╗ ██╔══╝  ██║╚██╗██║
#  ██║  ██║███████╗██║  ██║╚███╔███╔╝██║  ██║██║  ██╗███████╗██║ ╚████║
#  ╚═╝  ╚═╝╚══════╝╚═╝  ╚═╝ ╚══╝╚══╝ ╚═╝  ╚═╝╚═╝  ╚═╝╚══════╝╚═╝  ╚═══╝
#
# Move a running validator onto Firedancer: the Hexis Concorde build, FireYuca
# (Firedancer with the Yuca client), or with --vanilla a build of vanilla
# Firedancer that you made yourself.
#
#   reawaken.sh stage     Put the binary, config, arb signer, unit and firewall rules in
#                       place. Reads the existing validator.sh — Hexis Agave, Jito or
#                       plain Agave — for everything it can. Does NOT touch the running
#                       validator, and is safe to repeat (also how you upgrade).
#   reawaken.sh cutover   Stop Agave at a safe window and start Firedancer.
#   reawaken.sh rollback  Stop Firedancer and bring Agave back.
#   reawaken.sh upgrade   On a host already running Firedancer: stage a newer release,
#                       wait for a safe window and restart onto it. --previous
#                       goes back to the release that ran before. Also how a host
#                       moves between the Concorde and vanilla Firedancer.
#   reawaken.sh unit      Rewrite firedancer.service and its pre-start snapshot
#                       download on a host staged earlier. Restarts nothing.
#   reawaken.sh status    Show which client is installed and running.
#
# Only cutover, rollback and upgrade stop or start a validator, and all ask first.

# The FDC_* variables set below are read by fd_render_base_config in lib/firedancer.sh.
# shellcheck disable=SC2034
set -euo pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
for lib in hexis.sh yuca.sh firedancer.sh remote.sh; do
  if [[ ! -f "${LIB_DIR}/${lib}" ]]; then
    echo "Missing ${LIB_DIR}/${lib} — run this from a checkout, not as a lone copied file" >&2
    exit 1
  fi
done
# shellcheck source=lib/hexis.sh
source "${LIB_DIR}/hexis.sh"
# shellcheck source=lib/yuca.sh
source "${LIB_DIR}/yuca.sh"
# shellcheck source=lib/firedancer.sh
source "${LIB_DIR}/firedancer.sh"
# shellcheck source=lib/remote.sh
source "${LIB_DIR}/remote.sh"

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
MODE=""
SSH_HOST=""
SSH_KEY=""
SOL_USER="sol"
ADMIN_USER="monarch"          # holds sudo; sol does not
VALIDATOR_SH=""              # defaults to /home/$SOL_USER/validator.sh
AGAVE_SERVICE="sol"
DRY_RUN=false
HOST_KEY_FP=""
ASSUME_YES=false
NOW=false
# Minutes with no leader slot ahead before the validator is stopped. A move
# between clients gets the long one: it can need a reboot for huge pages and, at
# worst, an hour of snapshot download. An upgrade restarts from a snapshot that
# is already on disk.
MIN_IDLE_TIME=""
MIN_IDLE_TIME_MIGRATE="90"
MIN_IDLE_TIME_UPGRADE="20"
MAX_DELINQUENT_STAKE="5"
SKIP_SNAPSHOT_CHECK=true

FD_TAG=""
FD_BINARY=""
FD_BUILD_TAG=""             # --fd-build: build this tag of the source on the host (FireBAM, vanilla)
FD_BUILD_JOBS=""            # --fd-build-jobs; default: half the host's cores
FD_BUILD_CC=""              # --fd-build-cc gcc|clang; default: gcc, or clang where the host's GCC is one Firedancer refuses
FD_ASSET=""                  # picked from the host's CPU when empty
FD_PREVIOUS=false
FD_VANILLA=false            # --vanilla, or worked out from the config on the host
FD_CONCORDE=false           # --concorde: the Concorde, on a host whose Firedancer is vanilla
FD_BAM=false                # --bam, or worked out from the config on the host: FireBAM
FD_BAM_URL=""               # --bam-url
FD_YUCA=false               # --yuca, a FireYuca tag, or worked out from the config on the host
YUCA_BUILDERS="${YUCA_BUILDERS:-}"   # --yuca-builders, or the environment
YUCA_BUNDLE_STREAMS=""
FD_DIR=""                    # defaults to /home/$SOL_USER/firedancer
FD_USER=""                   # defaults to $SOL_USER — see usage
FD_BASE=""                   # defaults to <agave ledger>/firedancer
FD_ACCOUNTS=""               # defaults to <agave accounts>/firedancer/accounts.db
FD_INTERFACE=""
FD_METRICS_ADDR=""
FD_ENABLE_RPC=false
FD_SNAPSHOT_ALLOW_ANY=false
SNAPSHOT_MIRROR=""           # defaults to FD_SNAPSHOT_MIRROR in lib/firedancer.sh
SNAPSHOT_PREFETCH=true
FD_BUNDLE_URL=""
FD_COMMISSION_BPS=""
FD_NO_BLOCK_ENGINE=false
FD_SHRED_DESTS=""
FD_SHRED_DESTS_SET=false
FD_SIGNER=""
FD_GENERATE_SIGNER=false
FD_CONCORDE_TABLES=""
FD_JUPITER_LEDGER=""
FD_JUPITER_LEDGER_SET=false
FD_OKX_LEDGER=""
FD_OKX_LEDGER_SET=false

usage() {
  cat <<EOF
Usage: $0 <stage|cutover|rollback|upgrade|unit|status> [OPTIONS]

Modes:
  stage      Install Firedancer next to the validator that is running, without
             touching it: binary, arb signer, config.toml, firedancer.service
             (not enabled) and firewall rules. Repeat it to change the config
             or to stage a newer release.
  cutover    Wait for a restart window, stop and disable ${AGAVE_SERVICE}.service, carry the
             vote history over, enable and start firedancer.service. Retires
             jag-snap: Firedancer serves no snapshots.
  rollback   The reverse: stop and disable Firedancer, release its huge pages,
             enable and start ${AGAVE_SERVICE}.service, bring jag-snap back.
  upgrade    For a host that already runs Firedancer. Stages the release given
             with --fd-tag or --fd-binary exactly as 'stage' does, waits for a
             window with no leader slot, and restarts Firedancer onto it.
             With --previous it switches back to the release that ran before.
             It also moves a host between the two Firedancers: --vanilla with
             --fd-binary takes a Concorde host to vanilla Firedancer, and
             --fd-tag takes a vanilla host to the Concorde.
  unit       For a host that already has Firedancer staged or running, set up
             by an older copy of these scripts. Rewrites firedancer.service and
             the pre-start snapshot download, and nothing else. Restarts
             nothing: it takes effect the next time Firedancer starts.
  status     Read-only report.

Required:
  --host <ip-or-hostname>       Validator host
  --ssh-key <path>              SSH private key for the validator user

Binary (stage, upgrade):
  --fd-tag <tag>                Hexis Firedancer release, e.g. 'v26.10.8+concorde.4'.
                                Fetched with your local gh CLI and verified against
                                the release checksums
                                A FireYuca release, e.g. 'v26.11.3+fireyuca.1', is public:
                                fetched with curl from ${YUCA_FIRE_REPO} and verified the
                                same way. Its tag is what says it is FireYuca
  --fd-binary <path>            Pre-downloaded binary instead
  --yuca                        FireYuca: Firedancer with the Yuca leader client. Set up
                                as vanilla Firedancer (no arb signer, nothing opened to
                                Hexis, metrics on 127.0.0.1) plus the client's table.
                                Needed with --fd-binary, or to take the newest release
                                without naming it; a FireYuca --fd-tag says the same
  --bam                         FireBAM: Jito's Firedancer with BAM (${FD_BAM_REPO}).
                                Published as source only, like vanilla Firedancer: build
                                it for this host's CPU (git checkout <tag>; ./deps.sh;
                                make -j firedancer) and pass the result with --fd-binary.
                                Set up as vanilla Firedancer plus a [tiles.bam] table
                                beside the Block Engine's. Any cluster BAM runs on. A
                                host staged this way is recognised by its config
  --fd-build <tag>              With --bam or --vanilla: build that tag of the source on
                                the host instead of taking a binary you built. The
                                repository (${FD_BAM_REPO}, or ${FD_VANILLA_REPO})
                                is cloned and built as the validator user in
                                ${FD_DIR}/${FD_SRC_NAME}; root only installs build-essential
                                when it is missing. The commit built is kept beside the
                                binary. Asks first when a validator is running
  --fd-build-jobs <n>           Cores the build may use (default: half of them)
  --fd-build-cc <gcc|clang>     Compiler for the build. Default gcc; clang on a host whose
                                GCC is ${FD_BROKEN_GCC}, which Firedancer's makefile refuses
  --bam-url <url>               The BAM node, http://<host>[:port]; the port is
                                ${FD_BAM_PORT} when none is given. Default: the node already in
                                the config, else the one a Jito BAM validator.sh names,
                                else Jito's address for the cluster (nearest node)
  --vanilla                    Vanilla Firedancer (firedancer-io/firedancer), not the
                                Hexis Concorde. It is published as source only: build it
                                for this host's CPU and pass the result with --fd-binary.
                                No arb signer, no Concorde tables, no port opened to
                                Hexis; metrics on 127.0.0.1; any cluster, not only
                                mainnet. A host staged this way is recognised by its
                                config afterwards, so later runs need not repeat it
  --concorde                    The Hexis Concorde, on a host whose Firedancer is vanilla
                                today. Only needed with --fd-binary: --fd-tag names a
                                Hexis release and says the same
  --previous                    upgrade only: the release that was active before the
                                current one, instead of a new one
  --fd-asset <name>             Build to take from the release. Default: picked from
                                the host's CPU (zen5, zen4, or the generic AVX2 build)

Yuca client (stage, upgrade; FireYuca only):
  --yuca-builders <list>        The builders the Yuca team gave you, primary first:
                                <host:port>[,<host:port>]. Also read from \$YUCA_BUILDERS,
                                from the Firedancer config already on the host, and from
                                an AgaveYuca validator.sh
  --yuca-bundle-streams <1-4>   Streams each builder session opens for forwarded Block
                                Engine bundles. Default: what the config on the host
                                says, else the build's own default

Arb signer (stage):
  --hexis-signer <path>         The signing_key.json Hexis gave you. Not needed when
                                the host already runs the Hexis Agave client — its
                                signer is reused
  --generate-signer             Make a new signer on the host. MarginFi flash loans
                                stay off until Hexis is given its own MarginFi account
  --jupiter-token-ledger <pk>   Default: the value in arb-config.toml, or the Hexis
  --okx-token-ledger <pk>       default with --hexis-signer. "" for none

Block Engine (stage; read from validator.sh when it ran Jito or Hexis):
  --block-engine-url <url>      Required for a plain Agave source, unless
  --no-block-engine             you want no bundles at all
  --commission-bps <bps>        Jito tip commission

Config (stage):
  --shred-destinations <list>   Extra receivers for the shreds of your own blocks.
                                Default: the validator.sh --shred-receiver-address list
  --interface <iface>           NIC to bind. Default: Firedancer picks the default route
  --metrics-address <ip>        Address the Prometheus metrics listen on. Default: the
                                host's public IPv4. Hexis reads it on port ${FD_METRICS_PORT}
  --snapshot-allow-any          Take snapshots from any gossip peer (Firedancer's
                                default). Without it, a validator.sh with three or
                                more --known-validator keeps to exactly those
  --snapshot-mirror <url,...>   Where the full snapshot is fetched from when the one on
                                disk is too old: by cutover and upgrade before the
                                restart, and by the unit before every start. Several,
                                separated by commas, are tried in that order; the file
                                is checked against the SHA-256 a mirror publishes.
                                Default: ${FD_SNAPSHOT_MIRROR}
  --no-snapshot-prefetch        Do not fetch it; Firedancer downloads from its peers.
                                With stage or unit: leave the pre-start step out
  --enable-rpc                  Run the RPC server. Off in the Concorde build: its core
                                goes to the arb tiles
  --concorde-tables <path>      The Concorde's config tables. Default: fetched from the
                                ${FD_DOCS_BRANCH} branch of ${HEXIS_REPO}

Paths:
  --user <name>                 Validator user (default: ${SOL_USER})
  --host-key-fingerprint <fp>   SHA256:... fingerprint of the server's SSH host key, from
                                your provider's console. The host must have that key or
                                nothing connects. Without it the first connection
                                trusts the key it is shown.
  --admin-user <name>           User that holds sudo (default: ${ADMIN_USER}). All root
                                work goes through it; the validator user has no sudo
  --validator-script <path>     Agave startup script (default: /home/<user>/validator.sh)
  --agave-service <name>        Agave systemd unit (default: ${AGAVE_SERVICE})
  --fd-dir <path>               Binary and config (default: /home/<user>/firedancer)
  --fd-user <name>              User Firedancer drops to (default: the validator user,
                                which can already read the identity keys)
  --fd-base <path>              Firedancer data (default: <agave ledger>/firedancer)
  --fd-accounts <path>          accounts.db (default: <agave accounts>/firedancer/accounts.db)

Restart window (cutover, rollback, upgrade):
  --min-idle-time <min>         Default: ${MIN_IDLE_TIME_MIGRATE} for cutover and rollback, ${MIN_IDLE_TIME_UPGRADE} for upgrade
  --max-delinquent-stake <pct>  Default: ${MAX_DELINQUENT_STAKE} (cutover only)
  --wait-for-new-snapshot       Wait for a new snapshot before stopping Agave
  --now                         Do not wait for a window

Other:
  --yes                         Do not prompt
  --dry-run                     Print what would happen, change nothing
  -h, --help                    Show this help
EOF
  exit "${1:-1}"
}

[[ $# -eq 0 ]] && usage
case "$1" in
  stage|cutover|rollback|upgrade|unit|status) MODE="$1"; shift ;;
  -h|--help) usage 0 ;;
  *) log_error "First argument must be 'stage', 'cutover', 'rollback', 'upgrade', 'unit' or 'status'"; usage ;;
esac

while [[ $# -gt 0 ]]; do
  case $1 in
    --host)             need_arg "$@"; SSH_HOST="$2"; shift 2 ;;
    --ssh-key)          need_arg "$@"; SSH_KEY="$2"; shift 2 ;;
    --host-key-fingerprint) need_arg "$@"; HOST_KEY_FP="$2"; shift 2 ;;
    --user)             need_arg "$@"; SOL_USER="$2"; shift 2 ;;
    --admin-user)       need_arg "$@"; ADMIN_USER="$2"; shift 2 ;;
    --validator-script) need_arg "$@"; VALIDATOR_SH="$2"; shift 2 ;;
    --agave-service)    need_arg "$@"; AGAVE_SERVICE="$2"; shift 2 ;;
    --fd-tag)           need_arg "$@"; FD_TAG="$2"; shift 2 ;;
    --fd-binary)        need_arg "$@"; FD_BINARY="$2"; shift 2 ;;
    --fd-build)         need_arg "$@"; FD_BUILD_TAG="$2"; shift 2 ;;
    --fd-build-jobs)    need_arg "$@"; FD_BUILD_JOBS="$2"; shift 2 ;;
    --fd-build-cc)      need_arg "$@"; FD_BUILD_CC="$2"; shift 2 ;;
    --fd-asset)         need_arg "$@"; FD_ASSET="$2"; shift 2 ;;
    --previous)         FD_PREVIOUS=true; shift ;;
    --vanilla)         FD_VANILLA=true; shift ;;
    --concorde)         FD_CONCORDE=true; shift ;;
    --yuca)             FD_YUCA=true; shift ;;
    --bam)              FD_BAM=true; shift ;;
    --bam-url)          need_arg "$@"; FD_BAM=true; FD_BAM_URL="$2"; shift 2 ;;
    --yuca-builders)    need_arg "$@"; YUCA_BUILDERS="$2"; shift 2 ;;
    --yuca-bundle-streams) need_arg "$@"; YUCA_BUNDLE_STREAMS="$2"; shift 2 ;;
    --fd-dir)           need_arg "$@"; FD_DIR="$2"; shift 2 ;;
    --fd-user)          need_arg "$@"; FD_USER="$2"; shift 2 ;;
    --fd-base)          need_arg "$@"; FD_BASE="$2"; shift 2 ;;
    --fd-accounts)      need_arg "$@"; FD_ACCOUNTS="$2"; shift 2 ;;
    --interface)        need_arg "$@"; FD_INTERFACE="$2"; shift 2 ;;
    --metrics-address)  need_arg "$@"; FD_METRICS_ADDR="$2"; shift 2 ;;
    --enable-rpc)       FD_ENABLE_RPC=true; shift ;;
    --snapshot-allow-any) FD_SNAPSHOT_ALLOW_ANY=true; shift ;;
    --snapshot-mirror)  need_arg "$@"; SNAPSHOT_MIRROR="$2"; shift 2 ;;
    --no-snapshot-prefetch) SNAPSHOT_PREFETCH=false; shift ;;
    --block-engine-url) need_arg "$@"; FD_BUNDLE_URL="$2"; shift 2 ;;
    --commission-bps)   need_arg "$@"; FD_COMMISSION_BPS="$2"; shift 2 ;;
    --no-block-engine)  FD_NO_BLOCK_ENGINE=true; shift ;;
    --shred-destinations) need_arg "$@"; FD_SHRED_DESTS="$2"; FD_SHRED_DESTS_SET=true; shift 2 ;;
    --hexis-signer)     need_arg "$@"; FD_SIGNER="$2"; shift 2 ;;
    --generate-signer)  FD_GENERATE_SIGNER=true; shift ;;
    --concorde-tables)  need_arg "$@"; FD_CONCORDE_TABLES="$2"; shift 2 ;;
    --jupiter-token-ledger) need_arg "$@"; FD_JUPITER_LEDGER="$2"; FD_JUPITER_LEDGER_SET=true; shift 2 ;;
    --okx-token-ledger) need_arg "$@"; FD_OKX_LEDGER="$2"; FD_OKX_LEDGER_SET=true; shift 2 ;;
    --min-idle-time)    need_arg "$@"; MIN_IDLE_TIME="$2"; shift 2 ;;
    --max-delinquent-stake) need_arg "$@"; MAX_DELINQUENT_STAKE="$2"; shift 2 ;;
    --wait-for-new-snapshot) SKIP_SNAPSHOT_CHECK=false; shift ;;
    --now)              NOW=true; shift ;;
    --yes)              ASSUME_YES=true; shift ;;
    --dry-run)          DRY_RUN=true; shift ;;
    -h|--help)          usage 0 ;;
    *) log_error "Unknown option: $1"; usage ;;
  esac
done

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
[[ -z "$SSH_HOST" ]] && { log_error "--host is required";    usage; }
resolve_host_alias
[[ -z "$SSH_KEY"  ]] && { log_error "--ssh-key is required (or --host <an alias in your SSH config that has an IdentityFile>)"; usage; }
[[ ! -f "$SSH_KEY" ]] && { log_error "SSH key not found: $SSH_KEY"; exit 1; }

SSH_HOST="${SSH_HOST##*@}"
# Every value below is put into a command that runs on the host, much of it as
# root, or into Firedancer's config. Each is checked before anything connects.
RE_NAME='^[a-z_][a-z0-9_-]{0,31}$'
RE_PATH='^/[A-Za-z0-9._/+-]+$'
bad_value() { log_error "$1"; exit 1; }
[[ "$SSH_HOST" =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] || bad_value "--host is not a hostname or IP: $SSH_HOST"
[[ "$SOL_USER" =~ $RE_NAME ]]   || bad_value "--user is not a valid user name: $SOL_USER"
[[ "$ADMIN_USER" =~ $RE_NAME ]] || bad_value "--admin-user is not a valid user name: $ADMIN_USER"
[[ -z "$FD_USER" || "$FD_USER" =~ $RE_NAME ]] || bad_value "--fd-user is not a valid user name: $FD_USER"
[[ "$AGAVE_SERVICE" =~ ^[A-Za-z0-9_][A-Za-z0-9_.@-]{0,63}$ ]] || bad_value "--agave-service is not a valid unit name: $AGAVE_SERVICE"
for path_check in "--validator-script|$VALIDATOR_SH" "--fd-dir|$FD_DIR" "--fd-base|$FD_BASE" "--fd-accounts|$FD_ACCOUNTS"; do
  [[ -z "${path_check#*|}" || "${path_check#*|}" =~ $RE_PATH ]] || bad_value "${path_check%%|*} must be an absolute path without spaces: ${path_check#*|}"
done
[[ -z "$FD_TAG" || "$FD_TAG" =~ $RE_RELEASE_TAG ]] || bad_value "--fd-tag is not a valid tag: $FD_TAG"
[[ -z "$MIN_IDLE_TIME" || "$MIN_IDLE_TIME" =~ ^[0-9]{1,4}$ ]] || bad_value "--min-idle-time must be a number of minutes: $MIN_IDLE_TIME"
[[ "$MAX_DELINQUENT_STAKE" =~ ^[0-9]{1,3}$ ]] || bad_value "--max-delinquent-stake must be a number: $MAX_DELINQUENT_STAKE"
[[ -z "$FD_COMMISSION_BPS" || "$FD_COMMISSION_BPS" =~ ^[0-9]{1,5}$ ]] || bad_value "--commission-bps must be a number: $FD_COMMISSION_BPS"
for plain_check in "--fd-asset|$FD_ASSET" "--interface|$FD_INTERFACE" "--metrics-address|$FD_METRICS_ADDR" \
    "--snapshot-mirror|$SNAPSHOT_MIRROR" "--block-engine-url|$FD_BUNDLE_URL" "--shred-destinations|$FD_SHRED_DESTS" \
    "--jupiter-token-ledger|$FD_JUPITER_LEDGER" "--okx-token-ledger|$FD_OKX_LEDGER"; do
  [[ "${plain_check#*|}" =~ ^[A-Za-z0-9._/:,@+=%-]*$ ]] || bad_value "${plain_check%%|*} has characters that are not accepted: ${plain_check#*|}"
done
SOL_HOST="${SOL_USER}@${SSH_HOST}"
VALIDATOR_SH="${VALIDATOR_SH:-/home/${SOL_USER}/validator.sh}"
FD_DIR="${FD_DIR:-/home/${SOL_USER}/firedancer}"
FD_USER="${FD_USER:-$SOL_USER}"
FD_BIN="${FD_DIR}/firedancer"
FD_CONFIG="${FD_DIR}/config.toml"
if [[ -z "$MIN_IDLE_TIME" ]]; then
  MIN_IDLE_TIME="$MIN_IDLE_TIME_MIGRATE"
  [[ "$MODE" == "upgrade" ]] && MIN_IDLE_TIME="$MIN_IDLE_TIME_UPGRADE"
fi
FD_SIGNER_PATH="${FD_DIR}/arb-signer.json"
FD_UNIT="/etc/systemd/system/firedancer.service"

FD_PREVIOUS_FILE="${FD_DIR}/.previous-release"

if $FD_VANILLA && $FD_CONCORDE; then
  log_error "Pass either --vanilla or --concorde, not both"
  exit 1
fi
# A FireYuca release is known by its tag
if [[ -n "$FD_TAG" ]] && yuca_is_fire_tag "$FD_TAG"; then
  if $FD_VANILLA || $FD_CONCORDE; then
    log_error "${FD_TAG} is a FireYuca release: it does not go with --vanilla or --concorde"
    exit 1
  fi
  FD_YUCA=true
elif $FD_YUCA && [[ -n "$FD_TAG" ]]; then
  log_error "--yuca with --fd-tag ${FD_TAG}: that is not a FireYuca release (v<Firedancer>+fireyuca.<N>)"
  exit 1
fi
if $FD_YUCA && { $FD_VANILLA || $FD_CONCORDE; }; then
  log_error "Pass one of --yuca, --vanilla and --concorde"
  exit 1
fi
if $FD_YUCA && { [[ -n "$FD_SIGNER" || -n "$FD_CONCORDE_TABLES" ]] || $FD_GENERATE_SIGNER || $FD_JUPITER_LEDGER_SET || $FD_OKX_LEDGER_SET; }; then
  log_error "--hexis-signer, --generate-signer, --concorde-tables and the token ledger flags belong to the Hexis Concorde, not to FireYuca"
  exit 1
fi
# FireBAM is vanilla Firedancer's setup with the BAM table added: from here on
# FD_VANILLA means "not the Concorde", and FD_BAM tells the two apart.
if $FD_BAM; then
  if $FD_YUCA || $FD_CONCORDE; then
    log_error "Pass one of --bam, --yuca and --concorde"
    exit 1
  fi
  if [[ -n "$FD_TAG" ]]; then
    log_error "--fd-tag names a Hexis release. FireBAM has no prebuilt releases:"
    log_error "  --fd-build <tag> builds ${FD_BAM_REPO} on the host, or build it yourself and pass --fd-binary <path>"
    exit 1
  fi
  if [[ -n "$FD_BAM_URL" ]]; then
    FD_BAM_URL=$(fd_bam_url "$FD_BAM_URL") || { log_error "--bam-url must be http(s)://<host>[:port]"; exit 1; }
  fi
  if $FD_NO_BLOCK_ENGINE; then
    log_error "--bam does not go with --no-block-engine: FireBAM is set up with the Block Engine's"
    log_error "  [tiles.bundle] beside [tiles.bam], as Jito's guide has it, and these scripts do not set up one without the other"
    exit 1
  fi
  FD_VANILLA=true
fi
if [[ -n "$YUCA_BUILDERS" ]]; then yuca_check_builders "$YUCA_BUILDERS" || exit 1; fi
if [[ -n "$YUCA_BUNDLE_STREAMS" ]]; then yuca_check_streams "$YUCA_BUNDLE_STREAMS" || exit 1; fi
if $FD_VANILLA; then
  if [[ -n "$FD_TAG" ]]; then
    log_error "--fd-tag names a Hexis release. Vanilla Firedancer has no prebuilt releases:"
    log_error "  --fd-build <tag> builds it on the host, or build it yourself and pass --fd-binary <path>"
    exit 1
  fi
  if [[ -n "$FD_SIGNER" || -n "$FD_CONCORDE_TABLES" ]] || $FD_GENERATE_SIGNER || $FD_JUPITER_LEDGER_SET || $FD_OKX_LEDGER_SET; then
    log_error "--hexis-signer, --generate-signer, --concorde-tables and the token ledger flags belong to the Hexis Concorde, not to --vanilla"
    exit 1
  fi
fi
if [[ -n "$FD_BUILD_TAG" ]]; then
  if [[ "$MODE" != "stage" && "$MODE" != "upgrade" ]]; then
    log_error "--fd-build only goes with 'stage' and 'upgrade'"
    exit 1
  fi
  if [[ ! "$FD_BUILD_TAG" =~ $RE_FD_SOURCE_TAG ]]; then
    log_error "--fd-build takes a tag of the source repository, e.g. v26.11.4: $FD_BUILD_TAG"
    exit 1
  fi
  if [[ -n "$FD_TAG" || -n "$FD_BINARY" ]] || $FD_PREVIOUS; then
    log_error "Pass one of --fd-build, --fd-binary, --fd-tag and --previous"
    exit 1
  fi
  if $FD_YUCA || $FD_CONCORDE; then
    log_error "--fd-build builds FireBAM or vanilla Firedancer from source: FireYuca and the Concorde are released as binaries"
    exit 1
  fi
fi
if [[ -n "$FD_BUILD_CC" && "$FD_BUILD_CC" != "gcc" && "$FD_BUILD_CC" != "clang" ]]; then
  log_error "--fd-build-cc is gcc or clang: $FD_BUILD_CC"
  exit 1
fi
if [[ -n "$FD_BUILD_JOBS" && ! "$FD_BUILD_JOBS" =~ ^[1-9][0-9]{0,2}$ ]]; then
  log_error "--fd-build-jobs must be a number of cores: $FD_BUILD_JOBS"
  exit 1
fi
if $FD_PREVIOUS && [[ "$MODE" != "upgrade" ]]; then
  log_error "--previous only goes with 'upgrade'"
  exit 1
fi
if [[ "$MODE" == "upgrade" ]]; then
  if $FD_PREVIOUS && [[ -n "$FD_TAG" || -n "$FD_BINARY" ]]; then
    log_error "Pass either --previous or a release (--fd-tag, --fd-binary), not both"
    exit 1
  fi
  if ! $FD_PREVIOUS && ! $FD_YUCA && [[ -z "$FD_TAG" && -z "$FD_BINARY" && -z "$FD_BUILD_TAG" ]]; then
    log_error "upgrade needs the release to move to: --fd-tag, --fd-binary, --fd-build, --previous, or --yuca for the newest FireYuca"
    exit 1
  fi
fi

if [[ "$MODE" == "stage" ]] || { [[ "$MODE" == "upgrade" ]] && ! $FD_PREVIOUS; }; then
  if [[ -n "$FD_TAG" && -n "$FD_BINARY" ]]; then
    log_error "Pass either --fd-tag or --fd-binary, not both"
    exit 1
  fi
  if [[ -n "$FD_SIGNER" ]] && $FD_GENERATE_SIGNER; then
    log_error "Pass either --hexis-signer or --generate-signer, not both"
    exit 1
  fi
  if [[ -n "$FD_BUNDLE_URL" ]] && $FD_NO_BLOCK_ENGINE; then
    log_error "Pass either --block-engine-url or --no-block-engine, not both"
    exit 1
  fi
  for f in "$FD_BINARY" "$FD_SIGNER" "$FD_CONCORDE_TABLES"; do
    [[ -n "$f" && ! -f "$f" ]] && { log_error "File not found: $f"; exit 1; }
  done
  # A tag is a Hexis release, downloaded with gh. Whether the Concorde's config
  # tables have to be fetched too is settled further down, once it is known
  # which Firedancer this host has.
  if [[ -n "$FD_TAG" ]] && ! $FD_YUCA; then
    command -v gh &>/dev/null || { log_error "This needs the gh CLI locally (release download and the Concorde config tables)"; exit 1; }
    gh auth status &>/dev/null || { log_error "gh is not authenticated — run 'gh auth login' with an account that can see ${HEXIS_REPO}"; exit 1; }
  fi
fi

# Connection settings, and the helpers that use them (root_script, sol_script,
# remote, sol_write_file), come from lib/remote.sh. Root work goes through the
# admin user; sol has no sudo.
remote_init

# fd_build_pick_cc — the compiler a build on the host uses: the one named with
# --fd-build-cc, else gcc, else clang where the host's GCC is the release
# Firedancer's makefile refuses.
fd_build_pick_cc() {
  local gcc_version
  [[ -n "$FD_BUILD_CC" ]] && return 0
  FD_BUILD_CC="gcc"
  gcc_version=$(probe "gcc -dumpfullversion 2>/dev/null" | head -1)
  if [[ "$gcc_version" == "$FD_BROKEN_GCC" ]]; then
    FD_BUILD_CC="clang"
    log_info "This host's GCC is ${gcc_version}, which Firedancer refuses to build with (a compiler bug): building with clang, as its makefile says to"
  fi
}

# What to look at once a FireBAM host has caught up
fd_bam_check_hint() {
  log_info "Once it has caught up, check BAM (enabled, the node's url):"
  log_info "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo ${FD_BIN} get-bam --config ${FD_CONFIG}'"
  log_info "  ${SSH_CMD} ${SOL_HOST} \"curl -s http://127.0.0.1:${FD_METRICS_PORT}/metrics | grep -E '^bam_is_(enabled|healthy|stream_live)'\""
  log_info "All three read 1 when it is connected. BAM connects only to a validator with leader slots"
  log_info "coming up, so a host on its unstaked identity stays unconnected."
}
# Each remote script in this file sets its own error handling.
REMOTE_STRICT=":"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
# Always runs, even under --dry-run. For reads that must not be faked.
probe() { ssh -n "${SSH_OPTS[@]}" "$SOL_HOST" "$@" 2>/dev/null || true; }

confirm() {
  $ASSUME_YES && return 0
  $DRY_RUN && return 1
  local reply
  read -rp "$1 [type 'yes' to continue]: " reply
  [[ "$reply" == "yes" ]]
}

need_sudo() {
  $DRY_RUN && return 0
  ask_sudo_pass || exit 1
}

fact() { sed -n "s/^$1=//p" <<<"$FACTS" | head -1; }

# How long to wait between looks at a host that is rebooting
REBOOT_POLL_SECONDS="${REBOOT_POLL_SECONDS:-10}"

# huge_page_outlook <required 1 GiB pages> — one line on whether the first
# Firedancer start is likely to need a reboot. Whether the kernel can find that
# many contiguous gigabytes is only known when it is asked, after Agave has
# stopped, so this says what is known and does not guess beyond it.
huge_page_outlook() {
  local need="$1" have days
  have=$(fact hp1g_total); days=$(fact uptime_days)
  [[ "$need" =~ ^[0-9]+$ && "$have" =~ ^[0-9]+$ ]] || return 0
  if [[ "$(fact fd_active)" == "active" ]]; then
    echo "${need} one-GiB pages, held by the running Firedancer"
  elif (( have >= need )); then
    echo "${need} one-GiB pages needed, ${have} already reserved — no reboot needed"
  elif [[ "$days" =~ ^[0-9]+$ ]] && (( days < 1 )); then
    echo "${need} one-GiB pages needed, ${have} reserved. Booted today, so they are usually found without a reboot"
  else
    echo "${need} one-GiB pages needed, ${have} reserved. Up ${days:-?} day(s): expect cutover to need a reboot, which it offers"
  fi
}

# The remote cutover script exits with this when Firedancer could not get its
# 1 GiB pages: everything else is done and only a reboot is missing.
EXIT_NEEDS_REBOOT=42

# reboot_for_huge_pages — Agave is stopped, Firedancer is enabled and could not
# reserve its pages. Offers the reboot, waits for the host to come back as a new
# boot, and for Firedancer to be running on it. Returns 1 when the operator
# declines or the host does not come back in time; says what is left to do.
reboot_for_huge_pages() {
  local old_boot new_boot i state=""
  echo ""
  log_warn "Firedancer could not reserve its 1 GiB pages: memory on ${SOL_HOST} is too fragmented."
  log_warn "${AGAVE_SERVICE}.service is stopped and disabled, firedancer.service is enabled, and"
  log_warn "jag-snap and perch are already taken care of. A reboot is all that is missing:"
  log_warn "Firedancer starts by itself and takes its pages first thing. The validator is"
  log_warn "not voting until then."
  if ! confirm "Reboot ${SOL_HOST} now?"; then
    log_warn "Not rebooted. Reboot it yourself; nothing needs to be run afterwards:"
    log_warn "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo systemctl reboot'"
    $HAS_AGAVE && log_warn "Or go back to ${SOURCE_LABEL}: $(system_cmd "$BACK_GOAL")"
    return 1
  fi
  old_boot=$(fact boot_id)
  log_info "Rebooting ${SOL_HOST}"
  # The connection drops as the host goes down, so the status says nothing
  echo "systemctl reboot" | admin_root_exec "bash -s" >/dev/null 2>&1 || true

  log_info "Waiting for it to come back (up to 15 minutes)"
  new_boot=""
  for ((i = 0; i < 90; i++)); do
    sleep "$REBOOT_POLL_SECONDS"
    new_boot=$(probe "cat /proc/sys/kernel/random/boot_id")
    [[ -n "$new_boot" && "$new_boot" != "$old_boot" ]] && break
    new_boot=""
  done
  if [[ -z "$new_boot" ]]; then
    log_error "${SOL_HOST} has not come back. When it does, Firedancer starts by itself. Check with:"
    log_error "  $(system_cmd)"
    return 1
  fi
  log_info "${SOL_HOST} is back. Waiting for firedancer.service"
  for ((i = 0; i < 30; i++)); do
    state=$(probe "systemctl is-active firedancer")
    [[ "$state" == "active" || "$state" == "failed" ]] && break
    sleep "$REBOOT_POLL_SECONDS"
  done
  if [[ "$state" != "active" ]]; then
    log_error "firedancer.service is '${state:-unknown}' after the reboot. Look at:"
    log_error "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo journalctl -u firedancer -n 50'"
    $HAS_AGAVE && log_error "Or go back to ${SOURCE_LABEL}: $(system_cmd "$BACK_GOAL")"
    return 1
  fi
  log_info "firedancer.service started after the reboot"
}

# required_gigantic_pages <firedancer mem output>
required_gigantic_pages() { sed -n 's/.*Required Gigantic Pages *\([0-9][0-9]*\).*/\1/p' <<<"$1" | head -1; }

# fd_prefetch_snapshot <agave snapshot dir or ""> — before the validator stops,
# fetch the current full snapshot from the mirror into Firedancer's snapshot
# directory, so the start that follows loads it from disk instead of spending
# an hour downloading it. See fd_render_snapshot_prefetch for what it checks.
#
# The step itself never fails, so what it reported is read back: when it did not
# leave a current full snapshot on disk, PREFETCH_MISSED holds why, and the
# caller asks before it restarts (fd_prefetch_missed_ask). Empty otherwise, and
# when the pre-download is off, which the operator chose.
PREFETCH_MISSED=""
fd_prefetch_snapshot() {
  PREFETCH_MISSED=""
  $SNAPSHOT_PREFETCH || return 0
  local cfg snaps log user mirror="${SNAPSHOT_MIRROR:-$FD_SNAPSHOT_MIRROR}"
  cfg=$(probe "cat ${FD_CONFIG}")
  snaps=$(fd_toml_get "$cfg" "snapshots")
  log=$(fd_toml_get "$cfg" "path")
  user=$(fd_toml_get "$cfg" "user")
  [[ -z "$snaps" || -z "$user" ]] && return 0
  if $DRY_RUN; then
    echo "[DRY RUN] pre-download the full snapshot from ${MIRROR_TEXT} into ${snaps}, if a trusted validator serves the same one"
    return 0
  fi
  log_info "Pre-downloading the full snapshot from ${MIRROR_TEXT} — the validator keeps running"
  # Shown as it comes (the download reports its progress) and kept, to read the
  # result from. Each line is written to this script's own output through a
  # copy of its descriptor. "tee /dev/fd/3" would open that output a second
  # time, and on Linux, when it is a file, that truncates what is already in it.
  local out line
  exec 3>&1
  out=$(root_script <<SCRIPT | while IFS= read -r line || [[ -n "$line" ]]; do printf '%s\n' "$line" >&3; printf '%s\n' "$line"; done || true
$(fd_render_snapshot_prefetch "$mirror" "$snaps" "$user" "$FD_CONFIG" "$log" "${1:-}" "$(fd_vsh_flag "$VSH" "--rpc-port")")
SCRIPT
  )
  exec 3>&-
  grep -Eq "^snapshot pre-download: (.* is already on disk|.* is handed over instead|.* is in ${snaps})" <<<"$out" && return 0
  PREFETCH_MISSED=$(sed -n 's/^snapshot pre-download: //p' <<<"$out" | tail -1)
  PREFETCH_MISSED="${PREFETCH_MISSED:-the step on ${SOL_HOST} did not report a result}"
}

# fd_prefetch_missed_ask <question> — after fd_prefetch_snapshot. When the full
# snapshot could not be put on disk, the restart takes about an hour instead of
# minutes, so the operator decides again with that known. Nothing has been
# stopped yet. Returns 1 when they do not go on.
fd_prefetch_missed_ask() {
  [[ -n "$PREFETCH_MISSED" ]] || return 0
  echo ""
  log_warn "The full snapshot was not pre-downloaded: ${PREFETCH_MISSED}"
  log_warn "Firedancer will download it from its peers after it starts, so the validator is"
  log_warn "not voting for about an hour instead of a few minutes. Nothing has been stopped yet;"
  log_warn "running this again later, once a mirror serves the snapshot, avoids that."
  confirm "$1"
}

# Runs 'firedancer mem' on a config file and prints its output. That command
# parses the whole config against this exact build and changes nothing, so it
# is the check that the file will boot. It exits 0 even when the parse fails,
# so success is judged by the summary it prints, not by its status.
mem_check() {
  local config="$1" bin="${2:-$FD_BIN}" script
  script="${bin} mem --config ${config} 2>&1 | grep -E 'Total Tiles|Total Memory Locked|Required (Gigantic|Huge) Pages|unrecognized key|ERR |EMERG|CRIT|ALERT' | head -20"
  if [[ "$FD_USER" == "$SOL_USER" ]]; then
    probe "$script"
  else
    # The log directory belongs to the Firedancer user, which sol cannot write
    printf '%s\n' "$script" | admin_root_exec "bash -s" 2>/dev/null || true
  fi
}

# ---------------------------------------------------------------------------
# Preflight: what is on this host
# ---------------------------------------------------------------------------
log_info "Mode: ${MODE}  Host: ${SOL_HOST}  Firedancer dir: ${FD_DIR}"

if [[ "$(probe "echo ok")" != *ok* ]]; then
  log_error "Cannot SSH to ${SOL_HOST}"
  log_ssh_failure log_error "$SOL_HOST"
  exit 1
fi

# The heredoc is expanded here on purpose: it carries this script's paths.
# shellcheck disable=SC2087
FACTS=$(ssh "${SSH_OPTS[@]}" "$SOL_HOST" "bash -s -- host-facts" 2>/dev/null <<FACTSEOF || true
echo "vendor=\$(awk -F': ' '/^vendor_id/{print \$2; exit}' /proc/cpuinfo)"
echo "family=\$(awk -F': ' '/^cpu family/{print \$2; exit}' /proc/cpuinfo)"
echo "model=\$(awk -F': ' '/^model name/{print \$2; exit}' /proc/cpuinfo)"
echo "flags=\$(grep -m1 '^flags' /proc/cpuinfo | tr ' ' '\n' | grep -xE 'avx2|avx512f' | tr '\n' ' ')"
echo "glibc=\$(ldd --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\$')"
echo "mem_gib=\$(awk '/^MemTotal/{printf "%d", \$2/1048576}' /proc/meminfo)"
echo "hp1g_total=\$(cat /sys/kernel/mm/hugepages/hugepages-1048576kB/nr_hugepages 2>/dev/null)"
echo "uptime_days=\$(awk '{printf "%d", \$1/86400}' /proc/uptime)"
echo "boot_id=\$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
echo "ip=\$(ip -4 route get 8.8.8.8 2>/dev/null | awk '{for(i=1;i<=NF;i++) if(\$i=="src") print \$(i+1)}' | head -1)"
echo "doublezero=\$(ip link show doublezero0 >/dev/null 2>&1 && echo yes || echo no)"
echo "ufw=\$(grep -qs '^ENABLED=yes' /etc/ufw/ufw.conf && echo active || echo inactive)"
echo "agave_active=\$(systemctl is-active ${AGAVE_SERVICE} 2>/dev/null)"
echo "agave_enabled=\$(systemctl is-enabled ${AGAVE_SERVICE} 2>/dev/null)"
echo "fd_active=\$(systemctl is-active firedancer 2>/dev/null)"
echo "fd_enabled=\$(systemctl is-enabled firedancer 2>/dev/null)"
echo "fd_unit=\$(test -f ${FD_UNIT} && echo yes || echo no)"
echo "fd_release=\$(readlink ${FD_BIN} 2>/dev/null | sed -e 's|^releases/||' -e 's|/firedancer\$||')"
echo "fd_version=\$(${FD_BIN} version 2>/dev/null | head -1)"
echo "fd_config=\$(test -f ${FD_CONFIG} && echo yes || echo no)"
echo "fd_arb=\$(if [ ! -r ${FD_CONFIG} ]; then echo unknown; elif grep -q '^\[arb\]' ${FD_CONFIG}; then echo yes; else echo no; fi)"
echo "fd_yuca=\$(if [ ! -r ${FD_CONFIG} ]; then echo unknown; elif grep -q '^\[tiles\.yucacl\]' ${FD_CONFIG}; then echo yes; else echo no; fi)"
echo "fd_bam=\$(if [ ! -r ${FD_CONFIG} ]; then echo unknown; elif grep -q '^\[tiles\.bam\]' ${FD_CONFIG}; then echo yes; else echo no; fi)"
echo "fd_signer=\$(test -e ${FD_SIGNER_PATH} && echo yes || echo no)"
echo "vsh=\$(test -f ${VALIDATOR_SH} && echo yes || echo no)"
echo "agave_client=\$($(fd_agave_client_cmd "${VALIDATOR_SH}"))"
FACTSEOF
)

if [[ "$(fact vsh)" != "yes" ]]; then
  log_error "No validator startup script at ${VALIDATOR_SH} — pass --validator-script"
  exit 1
fi

VSH=$(probe "cat ${VALIDATOR_SH}")
SOURCE=$(fd_detect_source "$VSH")
case "$SOURCE" in
  hexis) SOURCE_LABEL="Hexis Agave" ;;
  yuca)  SOURCE_LABEL="AgaveYuca" ;;
  jito)  SOURCE_LABEL="Jito" ;;
  *)     SOURCE_LABEL="plain Agave" ;;
esac

# Which Firedancer this is about. --vanilla, --yuca and a release tag say so
# outright; otherwise the config already on the host does: one with the Yuca
# client's table is FireYuca, one with no [arb] table is vanilla, unless a
# Hexis release was named, which is how such a host is moved to the Concorde.
if ! $FD_YUCA && ! $FD_VANILLA && ! $FD_CONCORDE && [[ "$(fact fd_config)" == "yes" && "$(fact fd_yuca)" == "yes" && -z "$FD_TAG" \
      && -z "$FD_SIGNER" && -z "$FD_CONCORDE_TABLES" ]] && ! $FD_GENERATE_SIGNER; then
  FD_YUCA=true
  log_info "${FD_CONFIG} has the Yuca client's table: this host has FireYuca, and is treated that way"
fi
# The same for FireBAM, known by its [tiles.bam] table
if ! $FD_YUCA && ! $FD_VANILLA && ! $FD_CONCORDE && [[ "$(fact fd_config)" == "yes" && "$(fact fd_bam)" == "yes" && "$(fact fd_arb)" == "no" \
      && -z "$FD_TAG" && -z "$FD_SIGNER" && -z "$FD_CONCORDE_TABLES" ]] && ! $FD_GENERATE_SIGNER; then
  FD_BAM=true
  FD_VANILLA=true
  log_info "${FD_CONFIG} has a [tiles.bam] table: this host has FireBAM, and is treated that way"
fi
# The Firedancer the host has now, and the one this run is about
FD_HOST_FLAVOR=""
if [[ "$(fact fd_config)" == "yes" ]]; then
  if [[ "$(fact fd_arb)" == "yes" ]]; then FD_HOST_FLAVOR="concorde"
  elif [[ "$(fact fd_yuca)" == "yes" ]]; then FD_HOST_FLAVOR="yuca"
  elif [[ "$(fact fd_bam)" == "yes" ]]; then FD_HOST_FLAVOR="bam"
  elif [[ "$(fact fd_arb)" == "no" ]]; then FD_HOST_FLAVOR="vanilla"; fi
fi
# FireYuca is set up the way vanilla Firedancer is, with the client's table
# added: from here on FD_VANILLA means "not the Concorde", and FD_YUCA tells
# the two apart where they differ.
$FD_YUCA && FD_VANILLA=true
if ! $FD_VANILLA && ! $FD_CONCORDE && [[ "$(fact fd_config)" == "yes" && "$(fact fd_arb)" == "no" && -z "$FD_TAG" \
      && -z "$FD_SIGNER" && -z "$FD_CONCORDE_TABLES" ]] && ! $FD_GENERATE_SIGNER; then
  FD_VANILLA=true
  log_info "${FD_CONFIG} has no [arb] table: this host has vanilla Firedancer, and is treated that way"
fi
if $FD_YUCA; then
  FD_FLAVOR_LABEL="$YUCA_FIRE_LABEL"
elif $FD_BAM; then
  FD_FLAVOR_LABEL="$FD_BAM_LABEL"
elif $FD_VANILLA; then
  FD_FLAVOR_LABEL="$FD_VANILLA_LABEL"
elif [[ "$MODE" == "stage" || "$MODE" == "upgrade" ]] && ! $FD_PREVIOUS && [[ -z "$FD_CONCORDE_TABLES" ]]; then
  # The Concorde's config tables are fetched with gh further down
  command -v gh &>/dev/null || { log_error "This needs the gh CLI locally (the Concorde config tables), or --concorde-tables <path>. For vanilla Firedancer pass --vanilla"; exit 1; }
  gh auth status &>/dev/null || { log_error "gh is not authenticated — run 'gh auth login' with an account that can see ${HEXIS_REPO}"; exit 1; }
fi

# A host that has one Firedancer and is being given the other. The config of
# one does not suit the binary of the other, so the two are replaced together
# or not at all.
FD_SWITCH=""
FD_WAS_LABEL=""
FD_LEAVES_HEXIS=false       # the host had the Concorde and is given another Firedancer
FD_WANT_FLAVOR="concorde"
if $FD_YUCA; then FD_WANT_FLAVOR="yuca"; elif $FD_BAM; then FD_WANT_FLAVOR="bam"; elif $FD_VANILLA; then FD_WANT_FLAVOR="vanilla"; fi
if [[ "$MODE" == "stage" || "$MODE" == "upgrade" ]] && ! $FD_PREVIOUS && [[ -n "$FD_HOST_FLAVOR" && "$FD_HOST_FLAVOR" != "$FD_WANT_FLAVOR" ]]; then
  FD_SWITCH="to-${FD_WANT_FLAVOR}"
  case "$FD_HOST_FLAVOR" in
    concorde) FD_WAS_LABEL="$FD_CONCORDE_LABEL"; FD_LEAVES_HEXIS=true ;;
    yuca)     FD_WAS_LABEL="$YUCA_FIRE_LABEL" ;;
    bam)      FD_WAS_LABEL="$FD_BAM_LABEL" ;;
    *)        FD_WAS_LABEL="$FD_VANILLA_LABEL" ;;
  esac
fi
# FireYuca's releases are public, so the newest is taken when none was named:
# on a host that has no Firedancer yet, one that has another Firedancer, and
# for an upgrade.
if $FD_YUCA && [[ "$MODE" == "stage" || "$MODE" == "upgrade" ]] && ! $FD_PREVIOUS && [[ -z "$FD_TAG" && -z "$FD_BINARY" ]] \
   && [[ -z "$(fact fd_release)" || -n "$FD_SWITCH" || "$MODE" == "upgrade" ]]; then
  FD_TAG=$(yuca_latest_tag "$YUCA_FIRE_REPO") || { log_error "Could not read the newest release of ${YUCA_FIRE_REPO} — pass --fd-tag <tag>"; exit 1; }
  yuca_is_fire_tag "$FD_TAG" || { log_error "The newest release of ${YUCA_FIRE_REPO} has an unexpected tag: ${FD_TAG} — pass --fd-tag <tag>"; exit 1; }
  log_info "Newest FireYuca release: ${FD_TAG}"
fi
# What is built on the host is FireBAM or vanilla Firedancer, whichever this run is about
FD_BUILD_REPO=""
if [[ -n "$FD_BUILD_TAG" ]]; then
  if $FD_YUCA || ! $FD_VANILLA; then
    log_error "--fd-build builds FireBAM or vanilla Firedancer from source: say which with --bam or --vanilla"
    exit 1
  fi
  if $FD_BAM; then FD_BUILD_REPO="$FD_BAM_REPO"; else FD_BUILD_REPO="$FD_VANILLA_REPO"; fi
fi
# The release this run puts on the host, as it is named to the operator
FD_NEW_NAME="${FD_TAG:-${FD_BUILD_TAG:+${FD_BUILD_TAG}, built on the host}}"
[[ -z "$FD_NEW_NAME" && -n "$FD_BINARY" ]] && FD_NEW_NAME=$(basename "$FD_BINARY")
if [[ -n "$FD_SWITCH" && -z "$FD_TAG" && -z "$FD_BINARY" && -z "$FD_BUILD_TAG" ]]; then
  log_error "${SOL_HOST} has ${FD_WAS_LABEL}. Moving it to ${FD_FLAVOR_LABEL} needs that binary:"
  if $FD_BAM; then log_error "  --fd-build <tag> builds ${FD_BAM_REPO} on this host; or build it yourself and pass --fd-binary <path>"
  elif $FD_VANILLA; then log_error "  --fd-build <tag> builds ${FD_VANILLA_REPO} on this host; or build it yourself and pass --fd-binary <path>"
  else log_error "  pass --fd-tag <Hexis release>, or --fd-binary <path>"; fi
  exit 1
fi
[[ -n "$FD_SWITCH" ]] && log_info "${FD_CONFIG} is ${FD_WAS_LABEL}'s: this moves the host to ${FD_FLAVOR_LABEL}"

AGAVE_LEDGER=$(fd_vsh_flag "$VSH" "--ledger")
# Agave keeps its snapshots in the ledger unless --snapshots says otherwise
AGAVE_SNAPSHOTS=$(fd_vsh_flag "$VSH" "--snapshots")
AGAVE_SNAPSHOTS="${AGAVE_SNAPSHOTS:-$AGAVE_LEDGER}"
AGAVE_IDENTITY=$(fd_vsh_flag "$VSH" "--identity")
if [[ -z "$AGAVE_LEDGER" || -z "$AGAVE_IDENTITY" ]]; then
  log_error "Could not find --ledger and --identity in ${VALIDATOR_SH}"
  exit 1
fi

# The default snapshot mirror, and the public RPC the pre-start download falls
# back on, are mainnet's. On another cluster the download is left out unless a
# mirror for that cluster was given.
FD_MAINNET=true
[[ "$(fd_vsh_flag "$VSH" "--expected-genesis-hash")" == "$MAINNET_GENESIS_HASH" ]] || FD_MAINNET=false
if ! $FD_MAINNET && $SNAPSHOT_PREFETCH && [[ -z "$SNAPSHOT_MIRROR" ]]; then
  SNAPSHOT_PREFETCH=false
  log_info "Not a mainnet validator.sh: no snapshot pre-download (the default mirror is mainnet's). --snapshot-mirror <url> names one for this cluster"
fi
# The mirrors as they are shown: "a, then b"
MIRROR_TEXT="${SNAPSHOT_MIRROR:-$FD_SNAPSHOT_MIRROR}"
MIRROR_TEXT="${MIRROR_TEXT//,/, then }"

# Which keys these paths really are: identity.json is usually a symlink that
# decides whether this host is the staked validator or a spare.
AGAVE_VOTERS=$(fd_vsh_flag_all "$VSH" "--authorized-voter" | grep -vxF "$AGAVE_IDENTITY" | paste -sd' ' - || true)
# shellcheck disable=SC2086
KEY_INFO=$(probe "$(fd_key_info_cmd "$AGAVE_IDENTITY" $AGAVE_VOTERS)")
IDENTITY_LABEL=$(fd_key_label "$KEY_INFO" "$AGAVE_IDENTITY")
IDENTITY_PUBKEY=$(grep -m1 -F "${AGAVE_IDENTITY}|" <<<"$KEY_INFO" | cut -d'|' -f3 || true)
# Worked out on the host and used in file names below: letters and digits, or nothing
[[ "$IDENTITY_PUBKEY" =~ ^[A-Za-z0-9]{1,64}$ ]] || IDENTITY_PUBKEY=""

# The binary systemd is running right now, for admin-RPC calls against it
AGAVE_EXEC=$(grep -m1 -E '^[[:space:]]*exec[[:space:]]' <<<"$VSH" | awk '{print $2}' || true)
# It comes from a file on the host and goes into a command run there
[[ "$AGAVE_EXEC" =~ ^[A-Za-z0-9._/+-]+$ ]] || AGAVE_EXEC=""
if [[ -n "$AGAVE_EXEC" && "$AGAVE_EXEC" != /* ]]; then
  AGAVE_EXEC=$(probe "p=\$(grep -m1 '^PATH=' ${VALIDATOR_SH} | sed 's/^PATH=//'); PATH=\"\${p:-\$PATH}\" command -v ${AGAVE_EXEC} || true")
fi
[[ "$AGAVE_EXEC" =~ $RE_PATH ]] || AGAVE_EXEC=""

# jag-snap fronts Agave's RPC on 18899 to serve snapshots. Firedancer makes no
# snapshots and does not advertise an RPC address, so the proxy has nothing to
# do there: cutover retires it and rollback brings it back.
JAG_SNAP_PORT="18899"
USES_JAG_SNAP=false
[[ "$(fd_vsh_flag "$VSH" "--public-rpc-address")" == *":${JAG_SNAP_PORT}" ]] && USES_JAG_SNAP=true

RUNNING="nothing"
# A host set up for Firedancer alone has a validator.sh too: it is the record
# of the settings its config is written from, with no Agave client behind it.
HAS_AGAVE=true
[[ "$(fact agave_client)" == "no" ]] && HAS_AGAVE=false
# The system.sh goals for this host: the Firedancer this run is about, and the
# client behind validator.sh, which is where a rollback goes.
case "$FD_WANT_FLAVOR" in yuca) FD_GOAL="fireyuca" ;; bam) FD_GOAL="firebam" ;; vanilla) FD_GOAL="vanilla" ;; *) FD_GOAL="firedancer" ;; esac
case "$SOURCE" in hexis) BACK_GOAL="hexis" ;; yuca) BACK_GOAL="agaveyuca" ;; jito) BACK_GOAL="jito" ;; *) BACK_GOAL="agave" ;; esac
[[ "$(fact agave_active)" == "active" ]] && RUNNING="${SOURCE_LABEL} (${AGAVE_SERVICE}.service)"
[[ "$(fact fd_active)" == "active" ]] && RUNNING="Firedancer (firedancer.service)"

log_info "Startup script: ${SOURCE_LABEL}   Running now: ${RUNNING}"

# ---------------------------------------------------------------------------
# status
# ---------------------------------------------------------------------------
if [[ "$MODE" == "status" ]]; then
  echo ""
  echo "  Host CPU:        $(fact model)  ($(fact mem_gib) GiB RAM, glibc $(fact glibc))"
  echo "  Agave:           ${AGAVE_SERVICE}.service $(fact agave_active) / $(fact agave_enabled)   (${SOURCE_LABEL})"
  echo "  Firedancer:      firedancer.service $(fact fd_active) / $(fact fd_enabled)"
  echo "  Staged release:  ${FD_DIR}: $(fact fd_release) $(fact fd_version)"
  if $FD_YUCA; then
    echo "  Staged config:   $(fact fd_config) (FireYuca)   unit: $(fact fd_unit)"
  elif $FD_BAM; then
    echo "  Staged config:   $(fact fd_config) (FireBAM)   unit: $(fact fd_unit)"
  elif $FD_VANILLA; then
    echo "  Staged config:   $(fact fd_config) (vanilla Firedancer)   unit: $(fact fd_unit)"
  else
    echo "  Staged config:   $(fact fd_config)   unit: $(fact fd_unit)   arb signer: $(fact fd_signer)"
  fi
  if [[ "$(fact fd_config)" == "yes" ]]; then
    # Read as the validator user; says nothing when the config is not readable to it
    OUTLOOK=$(huge_page_outlook "$(required_gigantic_pages "$(probe "${FD_BIN} mem --config ${FD_CONFIG} 2>&1")")")
    [[ -n "$OUTLOOK" ]] && echo "  Huge pages:      ${OUTLOOK}"
  fi
  echo ""
  exit 0
fi

# ---------------------------------------------------------------------------
# unit — bring firedancer.service and its pre-start step up to date
# ---------------------------------------------------------------------------
if [[ "$MODE" == "unit" ]]; then
  if [[ "$(fact fd_unit)" != "yes" || "$(fact fd_config)" != "yes" ]]; then
    log_error "Firedancer is not staged on ${SOL_HOST}. Stage it first:  $(system_cmd "$FD_GOAL")"
    exit 1
  fi
  FD_CONFIG_TEXT=$(probe "cat ${FD_CONFIG}")
  UNIT_SNAPS=$(fd_toml_get "$FD_CONFIG_TEXT" "snapshots")
  UNIT_LOG=$(fd_toml_get "$FD_CONFIG_TEXT" "path")
  UNIT_USER=$(fd_toml_get "$FD_CONFIG_TEXT" "user")
  UNIT_MIRROR="${SNAPSHOT_MIRROR:-$FD_SNAPSHOT_MIRROR}"
  UNIT_PREFETCH=on
  $SNAPSHOT_PREFETCH || UNIT_PREFETCH=off
  if [[ "$UNIT_PREFETCH" == on && ( -z "$UNIT_SNAPS" || -z "$UNIT_USER" ) ]]; then
    log_error "Could not read [paths] snapshots and user from ${FD_CONFIG}"
    exit 1
  fi
  UNIT_TEXT="$(fd_render_unit "$FD_BIN" "$FD_CONFIG" "$AGAVE_SERVICE" "$UNIT_PREFETCH")"
  if $DRY_RUN; then
    if [[ "$UNIT_PREFETCH" == on ]]; then
      echo "[DRY RUN] install ${FD_PREFETCH_SCRIPT}: before each start, fetch the full snapshot from ${MIRROR_TEXT} into ${UNIT_SNAPS} when the one on disk is too old"
    else
      echo "[DRY RUN] remove ${FD_PREFETCH_SCRIPT}"
    fi
    echo "[DRY RUN] write ${NEEDRESTART_FILE}: package upgrades do not restart the validator"
    echo "[DRY RUN] ${FD_UNIT} would be:"
    echo "$UNIT_TEXT"
    echo "[DRY RUN] systemctl daemon-reload — Firedancer is not restarted"
    exit 0
  fi
  need_sudo
  log_info "Rewriting firedancer.service and its pre-start step on ${SOL_HOST} — nothing is restarted"
  root_script <<SCRIPT
set -e
$(fd_render_prefetch_install "$UNIT_PREFETCH" "$UNIT_MIRROR" "$UNIT_SNAPS" "$UNIT_USER" "$FD_CONFIG" "$UNIT_LOG")
$(render_needrestart_exclude "$AGAVE_SERVICE")
cat > ${FD_UNIT} <<'UNITEOF'
${UNIT_TEXT}
UNITEOF
systemctl daemon-reload
echo "firedancer.service rewritten — it is \$(systemctl is-active firedancer 2>/dev/null || true) and was not restarted; the change applies from its next start"
SCRIPT
  exit 0
fi

# ---------------------------------------------------------------------------
# cutover / rollback
# ---------------------------------------------------------------------------
if [[ "$MODE" == "cutover" || "$MODE" == "rollback" ]]; then
  if [[ "$(fact fd_unit)" != "yes" || "$(fact fd_config)" != "yes" ]]; then
    log_error "Firedancer is not staged on ${SOL_HOST}. Stage it first:  $(system_cmd "$FD_GOAL")"
    exit 1
  fi
  FD_CONFIG_TEXT=$(probe "cat ${FD_CONFIG}")
  FD_BASE=$(fd_toml_get "$FD_CONFIG_TEXT" "base")
  FD_USER=$(fd_toml_get "$FD_CONFIG_TEXT" "user")
  FD_SNAPSHOTS_DIR=$(fd_toml_get "$FD_CONFIG_TEXT" "snapshots")
  FD_ACCOUNTS_DIR=$(fd_toml_get "$FD_CONFIG_TEXT" "accounts")
  [[ -n "$FD_ACCOUNTS_DIR" ]] && FD_ACCOUNTS_DIR=$(dirname "$FD_ACCOUNTS_DIR")
  if [[ -z "$FD_BASE" || -z "$FD_USER" ]]; then
    log_error "Could not read [paths] base and user from ${FD_CONFIG}"
    exit 1
  fi
fi

if [[ "$MODE" == "cutover" ]]; then
  # Firedancer serves no snapshots, so the proxy in front of Agave's RPC goes.
  # The container is kept, not removed: a rollback only has to start it again.
  JAG_SNAP_RETIRE=""
  if $USES_JAG_SNAP; then
    JAG_SNAP_RETIRE="if command -v docker >/dev/null 2>&1 && [ \"\$(docker inspect -f '{{.State.Running}}' jag-snap 2>/dev/null)\" = true ]; then
  docker update --restart no jag-snap >/dev/null
  docker stop jag-snap >/dev/null
  echo \"jag-snap stopped (container kept for a rollback)\"
fi
if ufw status 2>/dev/null | grep -q 'Status: active' && ufw status | grep -q '^${JAG_SNAP_PORT}/tcp'; then
  ufw delete allow ${JAG_SNAP_PORT}/tcp >/dev/null 2>&1 || true
  echo \"ufw: closed ${JAG_SNAP_PORT}/tcp\"
fi"
  fi

  # Reached when Firedancer came up by itself after a failed cutover, e.g. on the
  # reboot that a huge page failure needs. Only the jag-snap step is left to do.
  if [[ "$(fact fd_active)" == "active" ]]; then
    log_info "Firedancer is already running on ${SOL_HOST} — nothing to cut over"
    if $DRY_RUN; then
      $USES_JAG_SNAP && echo "[DRY RUN] stop the jag-snap container and close ${JAG_SNAP_PORT}/tcp, if still up"
      echo "[DRY RUN] drop this host's own RPC from perch's endpoints, if the host runs perch"
      echo "[DRY RUN] point perch at Firedancer's metrics, if the host runs perch ${PERCH_FIREDANCER_MIN} or newer"
    else
      need_sudo
      root_script <<SCRIPT
${JAG_SNAP_RETIRE}
$(perch_local_rpc_off_cmd "$SOL_USER")
$(perch_firedancer_on_cmd "$SOL_USER" "$FD_CONFIG")
SCRIPT
    fi
    exit 0
  fi

  if $DRY_RUN; then
    echo "[DRY RUN] check ${FD_CONFIG} with 'firedancer mem'"
    fd_prefetch_snapshot "$AGAVE_SNAPSHOTS"
    if [[ "$(fact agave_active)" == "active" ]] && ! $NOW; then
      echo "[DRY RUN] wait for a restart window (min-idle-time ${MIN_IDLE_TIME}m, max-delinquent-stake ${MAX_DELINQUENT_STAKE}%)"
    fi
    echo "[DRY RUN] perch maint restart ${PERCH_DEADLINE_FIREDANCER}, if the host runs perch"
    echo "[DRY RUN] systemctl stop ${AGAVE_SERVICE}; systemctl disable ${AGAVE_SERVICE}"
    echo "[DRY RUN] copy vote_history-${IDENTITY_PUBKEY:-<identity>}.bin from ${AGAVE_LEDGER} to ${FD_BASE}; move any other identity's aside"
    [[ -n "$FD_SNAPSHOTS_DIR" ]] && echo "[DRY RUN] seed ${FD_SNAPSHOTS_DIR} with the newest snapshot in ${AGAVE_SNAPSHOTS}"
    $USES_JAG_SNAP && echo "[DRY RUN] stop the jag-snap container and close ${JAG_SNAP_PORT}/tcp"
    echo "[DRY RUN] drop this host's own RPC from perch's endpoints, if the host runs perch"
    echo "[DRY RUN] point perch at Firedancer's metrics, if the host runs perch ${PERCH_FIREDANCER_MIN} or newer"
    echo "[DRY RUN] drop the page cache and compact memory, to make room for the 1 GiB pages"
    echo "[DRY RUN] systemctl enable firedancer; systemctl start firedancer, identity ${IDENTITY_LABEL}"
    echo "[DRY RUN] if the 1 GiB pages still cannot be reserved: offer to reboot, then wait for Firedancer to come up"
    exit 0
  fi

  # Hosts staged before stage installed log rotation get it here
  FD_LOG_PATH=$(fd_toml_get "$FD_CONFIG_TEXT" "path")
  LOGROTATE_STEP=""
  [[ -n "$FD_LOG_PATH" ]] && LOGROTATE_STEP=$(fd_render_logrotate_install "$FD_LOG_PATH")
  SNAPSHOT_SEED_STEP=""
  if [[ -n "$FD_SNAPSHOTS_DIR" ]]; then
    SNAPSHOT_SEED_STEP="mkdir -p \"${FD_SNAPSHOTS_DIR}\"
$(fd_render_snapshot_seed "$AGAVE_SNAPSHOTS" "$FD_SNAPSHOTS_DIR" "$FD_USER")"
  fi
  if [[ -z "$IDENTITY_PUBKEY" ]]; then
    log_error "Could not read the pubkey of ${AGAVE_IDENTITY} on ${SOL_HOST} — it decides which vote history is carried over"
    exit 1
  fi
  need_sudo
  CHECK=$(mem_check "$FD_CONFIG")
  if ! grep -q "Total Memory Locked" <<<"$CHECK"; then
    log_error "${FD_CONFIG} does not pass 'firedancer mem' — not cutting over:"
    echo "$CHECK"
    exit 1
  fi
  log_info "Config check passed: $(grep -m1 'Total Memory Locked' <<<"$CHECK" | sed -E 's/^ +//; s/ +/ /g')"

  echo ""
  if [[ "$RUNNING" == "nothing" ]]; then
    log_warn "This starts Firedancer on ${SOL_HOST} with"
  else
    log_warn "This stops ${RUNNING} on ${SOL_HOST} and starts Firedancer with"
  fi
  log_warn "  identity          ${IDENTITY_LABEL}"
  for voter in $AGAVE_VOTERS; do
    log_warn "  authorized voter  $(fd_key_label "$KEY_INFO" "$voter")"
  done
  log_warn "Firedancer loads a snapshot on every start, so the validator is not voting until"
  log_warn "that has loaded and it has caught up. Agave's newest one in ${AGAVE_SNAPSHOTS}"
  log_warn "is handed over, or the current one is fetched first while ${RUNNING} still runs;"
  log_warn "if the fetch cannot be done, the start downloads it (about an hour) and you are asked again first."
  confirm "Cut ${SOL_HOST} over to Firedancer?" || { log_info "Nothing changed"; exit 0; }

  fd_prefetch_snapshot "$AGAVE_SNAPSHOTS"
  fd_prefetch_missed_ask "Cut ${SOL_HOST} over to Firedancer anyway?" || { log_info "Nothing changed"; exit 0; }

  if [[ "$(fact agave_active)" == "active" ]] && ! $NOW; then
    WINDOW_ARGS="wait-for-restart-window --min-idle-time ${MIN_IDLE_TIME} --max-delinquent-stake ${MAX_DELINQUENT_STAKE}"
    $SKIP_SNAPSHOT_CHECK && WINDOW_ARGS+=" --skip-new-snapshot-check"
    log_info "Waiting for a restart window (min-idle-time ${MIN_IDLE_TIME}m, max-delinquent-stake ${MAX_DELINQUENT_STAKE}%)"
    remote "${AGAVE_EXEC:-agave-validator} --ledger ${AGAVE_LEDGER} ${WINDOW_ARGS}"
  fi

  log_info "Stopping ${AGAVE_SERVICE}.service and starting firedancer.service"
  # Not under set -e here: the status of the remote script decides what happens next
  root_script <<SCRIPT && CUTOVER_RC=0 || CUTOVER_RC=$?
set -e
# Conflicts= in the unit keeps Firedancer and ${AGAVE_SERVICE}.service apart. It does
# nothing about an Agave validator started some other way: under another unit,
# or by hand. Starting Firedancer beside one would put two validators on one
# identity, so this stops here, before anything has been changed.
# (pgrep -x compares the 15 characters the kernel keeps of a process name,
# which is all of "agave-validator" and all but the last of "solana-validator".)
command -v pgrep >/dev/null || { echo "pgrep is missing: cannot tell whether another validator is running. Nothing has been changed."; exit 1; }
other_validators=""
for pid in \$(pgrep -x 'agave-validator|solana-validato' 2>/dev/null); do
  case "\$(cat /proc/\$pid/cgroup 2>/dev/null)" in
    */${AGAVE_SERVICE}.service*) ;;
    *) other_validators="\$other_validators \$pid" ;;
  esac
done
if [ -n "\$other_validators" ]; then
  echo "A validator is running outside ${AGAVE_SERVICE}.service (pid\$other_validators):"
  ps -o pid=,unit=,args= -p "\$(echo \$other_validators | tr ' ' ',')" 2>/dev/null | cut -c1-160 || true
  echo "Nothing has been changed. Stop it, or pass --agave-service <its unit> to stage and cutover."
  exit 1
fi
$(perch_maint_cmd "$SOL_USER" "$PERCH_DEADLINE_FIREDANCER" root)
systemctl stop ${AGAVE_SERVICE}
systemctl disable ${AGAVE_SERVICE} >/dev/null 2>&1 || true
echo "${AGAVE_SERVICE}.service stopped and disabled"

# Firedancer refuses to boot when the directory holds a vote history for some
# other identity and none for its own, so only this identity's file goes in and
# any other is moved aside. tower-1_9-*.bin is the pre-Alpenglow record: unused.
mkdir -p "${FD_BASE}/other-identities"
for f in ${FD_BASE}/vote_history-*.bin ${FD_BASE}/tower-1_9-*.bin; do
  [ -f "\$f" ] || continue
  [ "\$(basename "\$f")" = "vote_history-${IDENTITY_PUBKEY}.bin" ] && continue
  mv -f "\$f" "${FD_BASE}/other-identities/"
  echo "moved aside \$(basename "\$f") (not the identity Firedancer starts as)"
done
rmdir "${FD_BASE}/other-identities" 2>/dev/null || true
# The newer record wins. Firedancer's own is newer than Agave's when it has
# voted since the last hand-over, e.g. when cutover is run again after a start
# that failed part-way: an older record must never replace it.
if [ -f "${AGAVE_LEDGER}/vote_history-${IDENTITY_PUBKEY}.bin" ] \\
   && [ "${FD_BASE}/vote_history-${IDENTITY_PUBKEY}.bin" -nt "${AGAVE_LEDGER}/vote_history-${IDENTITY_PUBKEY}.bin" ]; then
  echo "kept Firedancer's vote_history-${IDENTITY_PUBKEY}.bin: it is newer than the one in ${AGAVE_LEDGER}"
elif [ -f "${AGAVE_LEDGER}/vote_history-${IDENTITY_PUBKEY}.bin" ]; then
  cp -a "${AGAVE_LEDGER}/vote_history-${IDENTITY_PUBKEY}.bin" "${FD_BASE}/"
  $(fd_chown_cmd "$FD_USER") "${FD_BASE}/vote_history-${IDENTITY_PUBKEY}.bin"
  echo "carried over vote_history-${IDENTITY_PUBKEY}.bin"
else
  echo "no vote history for ${IDENTITY_PUBKEY} in ${AGAVE_LEDGER} — Firedancer starts without one"
fi

# Agave's newest snapshot, so Firedancer need not download the full one again
${SNAPSHOT_SEED_STEP}

# Firedancer checks owner, group and mode of its directories before it starts
for d in "${FD_BASE}" "${FD_SNAPSHOTS_DIR}" "${FD_ACCOUNTS_DIR}"; do
  [ -d "\$d" ] && $(fd_chown_cmd "$FD_USER") "\$d"
done
[ -d "${FD_SNAPSHOTS_DIR}" ] && chmod ${FD_SNAPSHOTS_MODE} "${FD_SNAPSHOTS_DIR}"

${LOGROTATE_STEP}
$(fd_render_nofile_sysctl)
$(render_needrestart_exclude "$AGAVE_SERVICE")

# Everything that follows Agave is done before Firedancer starts, so that a
# start which needs a reboot leaves nothing to come back for. rollback undoes both.
${JAG_SNAP_RETIRE}
$(perch_local_rpc_off_cmd "$SOL_USER")
$(perch_firedancer_on_cmd "$SOL_USER" "$FD_CONFIG")

# Firedancer needs its 1 GiB pages as contiguous memory. With Agave gone, give
# the page cache back and let the kernel compact what is free: on a host that
# has been up for a while this is what can make the reboot unnecessary.
sync
echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
echo 1 > /proc/sys/vm/compact_memory 2>/dev/null || true

systemctl daemon-reload
systemctl reset-failed firedancer 2>/dev/null || true
systemctl enable firedancer >/dev/null 2>&1
if ! systemctl start firedancer; then
  echo "firedancer.service failed to start:"
  journalctl -u firedancer --no-pager -n 25
  if journalctl -u firedancer --no-pager -n 25 | grep -q "reserve gigantic pages"; then
    exit ${EXIT_NEEDS_REBOOT}
  fi
  echo "${AGAVE_SERVICE}.service is stopped and disabled. Fix the cause and run the same goal again, or go back with the goal for the client it ran."
  exit 1
fi
echo "firedancer.service started"
SCRIPT
  if (( CUTOVER_RC == EXIT_NEEDS_REBOOT )); then
    reboot_for_huge_pages || exit 1
  elif (( CUTOVER_RC != 0 )); then
    exit "$CUTOVER_RC"
  fi

  echo ""
  log_info "============================================"
  log_info "cutover complete — Firedancer is booting"
  log_info "============================================"
  log_info "Watch it load the snapshot and catch up:"
  log_info "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo journalctl -u firedancer -f'"
  log_info "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo ${FD_BIN} ready --config ${FD_CONFIG}'"
  if ! $FD_VANILLA; then
    log_info "Then check the Control port and tell Hexis it is up:"
    log_info "  ${SSH_CMD} ${SOL_HOST} 'ss -lntp | grep ${FD_CONTROL_PORT}'"
    log_info ""
    log_info "The arb tiles start enabled — there is no arb-enable step on Firedancer."
  fi
  if $FD_YUCA; then
    log_info "Once it has caught up, check the builder sessions (both should be healthy):"
    log_info "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo ${FD_BIN} get-yucacl --config ${FD_CONFIG}'"
    log_info "They come up only for an identity and an address the Yuca team has listed."
  fi
  $FD_BAM && fd_bam_check_hint
  $USES_JAG_SNAP && log_info "jag-snap is stopped and ${JAG_SNAP_PORT}/tcp is closed: this host no longer serves snapshots."
  $HAS_AGAVE && log_info "Back to ${SOURCE_LABEL}: $(system_cmd "$BACK_GOAL")"
  exit 0
fi

if [[ "$MODE" == "rollback" ]]; then
  if ! $HAS_AGAVE; then
    log_error "There is no Agave client on ${SOL_HOST} to go back to: ${VALIDATOR_SH} is only the record"
    log_error "of the settings Firedancer was set up from. Install one beside Firedancer first:"
    log_error "  $(system_cmd "$BACK_GOAL")"
    exit 1
  fi
  if [[ "$(fact agave_active)" == "active" ]]; then
    log_info "${AGAVE_SERVICE}.service is already running on ${SOL_HOST} — nothing to roll back"
    exit 0
  fi

  if $DRY_RUN; then
    if [[ "$(fact fd_active)" == "active" ]] && ! $NOW; then
      echo "[DRY RUN] firedancer wait --min-idle-seconds $((MIN_IDLE_TIME * 60))"
    fi
    echo "[DRY RUN] perch maint restart ${PERCH_DEADLINE_FIREDANCER}, if the host runs perch"
    echo "[DRY RUN] systemctl stop firedancer; systemctl disable firedancer"
    echo "[DRY RUN] firedancer configure fini all (release the huge pages)"
    echo "[DRY RUN] copy vote history from ${FD_BASE} to ${AGAVE_LEDGER}"
    echo "[DRY RUN] systemctl enable ${AGAVE_SERVICE}; systemctl start ${AGAVE_SERVICE}"
    $USES_JAG_SNAP && echo "[DRY RUN] start the jag-snap container and reopen ${JAG_SNAP_PORT}/tcp"
    echo "[DRY RUN] put perch's config from before Firedancer back, if there is one"
    echo "[DRY RUN] stop perch reading Firedancer's metrics, if it was"
    exit 0
  fi

  need_sudo
  echo ""
  log_warn "This stops Firedancer on ${SOL_HOST} and starts ${SOURCE_LABEL} from ${VALIDATOR_SH}."
  confirm "Roll ${SOL_HOST} back to Agave?" || { log_info "Nothing changed"; exit 0; }

  WAIT_STEP=""
  if [[ "$(fact fd_active)" == "active" ]] && ! $NOW; then
    log_info "Waiting for a window with no leader slot within ${MIN_IDLE_TIME} minutes"
    log_info "  Firedancer says nothing while it waits. A leader slot due sooner than that is let through first."
    WAIT_STEP=$(fd_render_wait "${FD_BIN} wait --config ${FD_CONFIG} --min-idle-seconds $((MIN_IDLE_TIME * 60))")
  fi

  root_script <<SCRIPT
set -e
${WAIT_STEP}
$(perch_maint_cmd "$SOL_USER" "$PERCH_DEADLINE_FIREDANCER" root)
systemctl stop firedancer || true
systemctl disable firedancer >/dev/null 2>&1 || true
# Agave is about to start on the same identity: not beside a Firedancer that
# did not stop, or one that was started outside the unit.
if systemctl is-active --quiet firedancer || pgrep -x 'firedancer|fdctl' >/dev/null 2>&1; then
  echo "Firedancer is still running after the stop (systemctl status firedancer; pgrep -a firedancer)."
  echo "${AGAVE_SERVICE}.service was not started: two validators would run one identity. Stop it, then run this again."
  exit 1
fi
echo "firedancer.service stopped and disabled"

# Agave needs the memory Firedancer reserved as huge pages
${FD_BIN} configure fini all --config ${FD_CONFIG} >/dev/null 2>&1 || echo "configure fini did not complete — check 'grep Huge /proc/meminfo'"

for f in ${FD_BASE}/vote_history-*.bin; do
  [ -f "\$f" ] || continue
  # The newer record wins, as in cutover
  if [ "${AGAVE_LEDGER}/\$(basename "\$f")" -nt "\$f" ]; then
    echo "kept Agave's \$(basename "\$f"): it is newer than Firedancer's"
    continue
  fi
  cp -a "\$f" "${AGAVE_LEDGER}/"
  $(fd_chown_cmd "$SOL_USER") "${AGAVE_LEDGER}/\$(basename "\$f")"
  echo "carried back \$(basename "\$f")"
done

systemctl enable ${AGAVE_SERVICE} >/dev/null 2>&1
systemctl start ${AGAVE_SERVICE}
echo "${AGAVE_SERVICE}.service started"

$(perch_local_rpc_on_cmd "$SOL_USER")
$(perch_firedancer_off_cmd "$SOL_USER")
if ${USES_JAG_SNAP}; then
  if ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow ${JAG_SNAP_PORT}/tcp >/dev/null
    echo "ufw: reopened ${JAG_SNAP_PORT}/tcp"
  fi
  if command -v docker >/dev/null 2>&1 && docker inspect jag-snap >/dev/null 2>&1; then
    docker update --restart unless-stopped jag-snap >/dev/null
    docker start jag-snap >/dev/null
    echo "jag-snap started"
  else
    echo "no jag-snap container on this host — rebuild it to serve snapshots again"
  fi
fi
SCRIPT

  echo ""
  log_info "rollback complete — ${SOURCE_LABEL} is starting"
  log_info "  ${SSH_CMD} ${SOL_HOST} 'solana catchup --our-localhost'"
  if [[ "$SOURCE" == "hexis" ]]; then
    log_info "The arb boots disabled on Agave. Once it has caught up:"
    log_info "  ${SSH_CMD} ${SOL_HOST} '$(dirname "$(fd_vsh_flag "$VSH" "--arb-config")")/arb-enable.sh'"
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# upgrade
# ---------------------------------------------------------------------------

# fd_restart_onto <release the running process came from> <label of the new one>
# Waits for a window with the binary that is running — the new one may not read
# the old one's shared memory — then restarts the unit and reports the result.
fd_restart_onto() {
  local old_release="$1" label="$2" wait_bin="$FD_BIN" wait_step="" log_step="" perch_step="" back_hint
  [[ -n "$old_release" ]] && wait_bin="${FD_DIR}/releases/${old_release}/firedancer"
  # --previous swaps the binary only. After a move between the two Firedancers
  # the config changed with it, so the way back is the same move the other way.
  back_hint="$0 upgrade --previous --host ${SSH_HOST} --ssh-key ${SSH_KEY}  puts the earlier release back"
  if [[ -n "$FD_SWITCH" ]]; then
    case "$FD_HOST_FLAVOR" in
      concorde) back_hint="Back to the Concorde: $0 upgrade --host ${SSH_HOST} --ssh-key ${SSH_KEY} --fd-tag <Hexis release>" ;;
      yuca)     back_hint="Back to FireYuca: $0 upgrade --host ${SSH_HOST} --ssh-key ${SSH_KEY} --yuca" ;;
      bam)      back_hint="Back to FireBAM: $0 upgrade --host ${SSH_HOST} --ssh-key ${SSH_KEY} --bam --fd-binary <path>" ;;
      *)        back_hint="Back to vanilla Firedancer: $0 upgrade --host ${SSH_HOST} --ssh-key ${SSH_KEY} --vanilla --fd-binary <path>" ;;
    esac
  fi
  # The metrics moved with the config (the public address for Hexis, loopback
  # for vanilla), so perch is pointed at where they are now.
  [[ -n "$FD_SWITCH" ]] && perch_step=$(perch_firedancer_on_cmd "$SOL_USER" "$FD_CONFIG")

  if $DRY_RUN; then
    fd_prefetch_snapshot ""
    if [[ "$(fact fd_active)" == "active" ]] && ! $NOW; then
      echo "[DRY RUN] ${wait_bin} wait --min-idle-seconds $((MIN_IDLE_TIME * 60))"
    fi
    echo "[DRY RUN] perch maint restart ${PERCH_DEADLINE_FIREDANCER}, if the host runs perch"
    echo "[DRY RUN] systemctl stop firedancer, then start it once its processes are gone (onto ${label})"
    [[ -n "$FD_SWITCH" ]] && echo "[DRY RUN] point perch at where Firedancer's metrics are now, if the host runs perch ${PERCH_FIREDANCER_MIN} or newer"
    return 0
  fi

  echo ""
  log_warn "This restarts Firedancer on ${SOL_HOST} onto ${label}, with"
  log_warn "  identity          ${IDENTITY_LABEL}"
  log_warn "Firedancer loads a snapshot on every start, so the validator is not voting until"
  log_warn "that has loaded and it has caught up. The full snapshot is fetched first, while it"
  log_warn "still runs; if that cannot be done, the start downloads it (about an hour) and you are asked again first."
  if ! confirm "Restart Firedancer on ${SOL_HOST}?"; then
    log_warn "Not restarted. ${label} is staged and is what the next start runs;"
    log_warn "  ${back_hint}"
    return 0
  fi

  fd_prefetch_snapshot ""
  if ! fd_prefetch_missed_ask "Restart Firedancer on ${SOL_HOST} anyway?"; then
    log_warn "Not restarted. ${label} is staged and is what the next start runs;"
    log_warn "  ${back_hint}"
    return 0
  fi

  if [[ "$(fact fd_active)" == "active" ]] && ! $NOW; then
    log_info "Waiting for a window with no leader slot within ${MIN_IDLE_TIME} minutes"
    log_info "  Firedancer says nothing while it waits. A leader slot due sooner than that is let through first."
    wait_step="test -x ${wait_bin}
$(fd_render_wait "${wait_bin} wait --config ${FD_CONFIG} --min-idle-seconds $((MIN_IDLE_TIME * 60))")"
  fi
  local log_path
  log_path=$(fd_toml_get "$(probe "cat ${FD_CONFIG}")" "path")
  [[ -n "$log_path" ]] && log_step=$(fd_render_logrotate_install "$log_path")

  root_script <<SCRIPT
set -e
${wait_step}
$(perch_maint_cmd "$SOL_USER" "$PERCH_DEADLINE_FIREDANCER" root)
${log_step}
$(fd_render_nofile_sysctl)
$(render_needrestart_exclude "$AGAVE_SERVICE")
systemctl daemon-reload
$(fd_render_restart "$back_hint")
${perch_step}
SCRIPT

  echo ""
  log_info "============================================"
  log_info "upgrade complete — Firedancer is booting on ${label}"
  log_info "============================================"
  log_info "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo journalctl -u firedancer -f'"
  case "$FD_SWITCH" in
    to-concorde)
      log_info "Then check the Control port and tell Hexis it is up:"
      log_info "  ${SSH_CMD} ${SOL_HOST} 'ss -lntp | grep ${FD_CONTROL_PORT}'"
      log_info "The arb tiles start enabled — there is no arb-enable step on Firedancer." ;;
  esac
  if $FD_LEAVES_HEXIS; then
    log_info "This host no longer runs the Hexis arb: tell Hexis."
    [[ "$(fact fd_signer)" == "yes" ]] && log_info "The arb signer is still at ${FD_SIGNER_PATH} (root only). It is reused if the host goes back to the Concorde; remove it if it will not."
  fi
  if $FD_YUCA; then
    log_info "Once it has caught up, check the builder sessions (both should be healthy):"
    log_info "  ${SSH_CMD} -t ${ADMIN_HOST} 'sudo ${FD_BIN} get-yucacl --config ${FD_CONFIG}'"
  fi
  $FD_BAM && fd_bam_check_hint
  log_info "${back_hint}"
}

if [[ "$MODE" == "upgrade" ]]; then
  if [[ "$(fact fd_unit)" != "yes" || "$(fact fd_config)" != "yes" || -z "$(fact fd_release)" ]]; then
    log_error "Firedancer is not installed on ${SOL_HOST}. Stage it and cut over with:  $(system_cmd "$FD_GOAL")"
    exit 1
  fi
  if [[ "$(fact fd_enabled)" != "enabled" ]]; then
    log_error "Firedancer is staged on ${SOL_HOST} but ${RUNNING} is what runs there."
    log_error "  upgrade is for a host already on Firedancer. To stage a newer release:  $(system_cmd "$FD_GOAL") --tag <tag>"
    exit 1
  fi
  OLD_RELEASE="$(fact fd_release)"
  # A symlink target read from the host, used in the path of a binary below
  [[ "$OLD_RELEASE" =~ $RE_RELEASE_TAG ]] || bad_value "${FD_BIN} points at a release with an unexpected name: ${OLD_RELEASE}"
  log_info "Firedancer release now: ${OLD_RELEASE} ($(fact fd_version))"
fi

if [[ "$MODE" == "upgrade" ]] && $FD_PREVIOUS; then
  PREV_RELEASE=$(probe "cat ${FD_PREVIOUS_FILE} 2>/dev/null")
  if [[ -z "$PREV_RELEASE" ]]; then
    log_error "No earlier release is recorded in ${FD_PREVIOUS_FILE} — nothing to go back to"
    exit 1
  fi
  [[ "$PREV_RELEASE" =~ $RE_RELEASE_TAG ]] || bad_value "${FD_PREVIOUS_FILE} does not hold a release name: ${PREV_RELEASE}"
  if [[ "$PREV_RELEASE" == "$OLD_RELEASE" ]]; then
    log_info "${PREV_RELEASE} is already the staged release"
    exit 0
  fi
  PREV_BIN="${FD_DIR}/releases/${PREV_RELEASE}/firedancer"
  if [[ "$(probe "test -x ${PREV_BIN} && echo yes")" != "yes" ]]; then
    log_error "${PREV_BIN} is no longer on ${SOL_HOST}"
    exit 1
  fi
  log_info "Going back: ${OLD_RELEASE} -> ${PREV_RELEASE}"

  if $DRY_RUN; then
    echo "[DRY RUN] check ${FD_CONFIG} with ${PREV_BIN} mem"
    echo "[DRY RUN] point ${FD_BIN} at releases/${PREV_RELEASE}/firedancer"
  else
    need_sudo
    # A config refreshed for the newer release may carry keys the older one refuses
    CHECK=$(mem_check "$FD_CONFIG" "$PREV_BIN")
    if ! grep -q "Total Memory Locked" <<<"$CHECK"; then
      log_error "${PREV_RELEASE} does not accept ${FD_CONFIG} — nothing has been changed:"
      echo "$CHECK"
      log_error "Put back the config it ran with (${FD_CONFIG}.bak.*) and run this again"
      exit 1
    fi
    sol_script <<SCRIPT
set -e
cd ${FD_DIR}
ln -s "releases/${PREV_RELEASE}/firedancer" .firedancer.next
mv -T .firedancer.next firedancer
echo "${OLD_RELEASE}" > ${FD_PREVIOUS_FILE}
echo "active: \$(readlink firedancer)"
SCRIPT
  fi
  fd_restart_onto "$OLD_RELEASE" "$PREV_RELEASE"
  exit 0
fi

# ===========================================================================
# stage  (and the staging half of upgrade)
# ===========================================================================

# --- Hardware and OS -------------------------------------------------------
log_info "Host: $(fact model), $(fact mem_gib) GiB RAM, glibc $(fact glibc)"

if $FD_VANILLA && ! $FD_YUCA; then
  # Built by the operator: whether it runs here is found out when it is run,
  # right after the upload and before anything else is changed.
  if $FD_BAM; then log_info "Build: FireBAM${FD_BINARY:+, from ${FD_BINARY}}${FD_BUILD_TAG:+ ${FD_BUILD_TAG}, to be built on this host from github.com/${FD_BUILD_REPO}}"
  else log_info "Build: vanilla Firedancer${FD_BINARY:+, from ${FD_BINARY}}${FD_BUILD_TAG:+ ${FD_BUILD_TAG}, to be built on this host from github.com/${FD_BUILD_REPO}}"; fi
else
  # The Concorde and FireYuca name their builds alike: generic AVX2, zen4, zen5
  if [[ -z "$FD_ASSET" ]]; then
    FD_ASSET=$(fd_pick_asset "$(fact vendor)" "$(fact family)" "$(fact flags)") || {
      log_error "This CPU has no AVX2 — no released Firedancer build runs on it"
      exit 1
    }
  fi
  log_info "Build: ${FD_ASSET}"

  if [[ -n "$(fact glibc)" ]] && ! fd_version_ge "$(fact glibc)" "$FD_MIN_GLIBC"; then
    log_error "glibc $(fact glibc) is older than the ${FD_MIN_GLIBC} this build needs (Ubuntu 24.04 or newer)"
    exit 1
  fi
fi

# --- What the Agave setup tells us ------------------------------------------
reject_placeholder() {
  if [[ "$2" == *"FILL_IN"* ]]; then
    log_error "${VALIDATOR_SH} still has a placeholder for $1: $2"
    log_error "  Fill it in there, or pass the value to this script"
    exit 1
  fi
}

FDC_USER="$FD_USER"
FDC_IDENTITY="$AGAVE_IDENTITY"
FDC_VOTE_ACCOUNT=$(fd_vsh_flag "$VSH" "--vote-account")
FDC_AUTH_VOTERS=$(fd_vsh_flag_all "$VSH" "--authorized-voter" | grep -vxF "$AGAVE_IDENTITY" | paste -sd, - || true)
FDC_ENTRYPOINTS=$(fd_vsh_flag_all "$VSH" "--entrypoint" | paste -sd, -)
FDC_GENESIS_HASH=$(fd_vsh_flag "$VSH" "--expected-genesis-hash")
FDC_SHRED_VERSION=$(fd_vsh_flag "$VSH" "--expected-shred-version")
FDC_INTERFACE="$FD_INTERFACE"
FDC_RPC="$FD_ENABLE_RPC"
FDC_VANILLA="$FD_VANILLA"

if [[ -z "$FDC_VOTE_ACCOUNT" ]]; then
  log_warn "No --vote-account in ${VALIDATOR_SH} — Firedancer will not vote"
fi
if [[ -z "$FDC_ENTRYPOINTS" || -z "$FDC_GENESIS_HASH" ]]; then
  log_error "Could not find --entrypoint and --expected-genesis-hash in ${VALIDATOR_SH}"
  exit 1
fi
if ! $FD_MAINNET && ! $FD_VANILLA; then
  log_error "The Hexis Concorde is mainnet only, and ${VALIDATOR_SH} is not a mainnet config"
  log_error "  Vanilla Firedancer runs on other clusters: build it and pass --vanilla --fd-binary <path>"
  exit 1
fi

AGAVE_ACCOUNTS=$(fd_vsh_flag "$VSH" "--accounts")
FDC_BASE="${FD_BASE:-${AGAVE_LEDGER}/firedancer}"
FDC_ACCOUNTS="${FD_ACCOUNTS:-${AGAVE_ACCOUNTS:-${AGAVE_LEDGER}}/firedancer/accounts.db}"
# Not Agave's snapshot directory: Firedancer prunes the one it is given, and a
# rollback wants Agave's own snapshots still there.
FDC_SNAPSHOTS="${FDC_BASE}/snapshots"
FDC_LOG="${FDC_BASE}/firedancer.log"

# Snapshot sources: keep the trust the operator already chose, when it is wide
# enough to boot from. Hexis asks for three or more, or Firedancer's default.
KNOWN_VALIDATORS=$(fd_vsh_flag_all "$VSH" "--known-validator" | paste -sd, - || true)
KNOWN_COUNT=$(fd_vsh_flag_all "$VSH" "--known-validator" | grep -c . || true)
FDC_SNAPSHOT_ALLOW_LIST=""
if ! $FD_SNAPSHOT_ALLOW_ANY && (( KNOWN_COUNT >= 3 )); then
  FDC_SNAPSHOT_ALLOW_LIST="$KNOWN_VALIDATORS"
fi

# Block Engine
FDC_BUNDLE_URL=""
# A plain Agave validator.sh names no Block Engine. On a host that already has
# a Firedancer config, what that config says is carried over, so an upgrade
# does not have to be told again: its Block Engine and commission, or none.
CFG_COMMISSION_BPS=""
if ! $FD_NO_BLOCK_ENGINE && [[ -z "$FD_BUNDLE_URL" && "$(fact fd_config)" == "yes" ]] \
   && [[ -z "$(fd_vsh_flag "$VSH" "--block-engine-url")" ]]; then
  CFG_NOW=$(probe "cat ${FD_CONFIG}")
  if [[ -n "$CFG_NOW" ]]; then
    CFG_BUNDLE_URL=$(awk '/^[[:space:]]*\[/ { s = ($1 == "[tiles.bundle]") } s && $1 == "url" { gsub(/"/, "", $3); print $3; exit }' <<<"$CFG_NOW")
    CFG_COMMISSION_BPS=$(awk '/^[[:space:]]*\[/ { s = ($1 == "[tiles.bundle]") } s && $1 == "commission_bps" { print $3; exit }' <<<"$CFG_NOW")
    [[ "$CFG_BUNDLE_URL" =~ ^[A-Za-z0-9._/:,@+=%-]+$ ]] || CFG_BUNDLE_URL=""
    [[ "$CFG_COMMISSION_BPS" =~ ^[0-9]{1,5}$ ]] || CFG_COMMISSION_BPS=""
    if [[ -n "$CFG_BUNDLE_URL" ]]; then
      FD_BUNDLE_URL="$CFG_BUNDLE_URL"
      log_info "Block Engine: carried over from ${FD_CONFIG} (${VALIDATOR_SH} names none)"
    else
      FD_NO_BLOCK_ENGINE=true
      log_info "Block Engine: none in ${FD_CONFIG} and none in ${VALIDATOR_SH} — staying without. --block-engine-url <url> adds one"
    fi
  fi
fi
if ! $FD_NO_BLOCK_ENGINE; then
  FDC_BUNDLE_URL="${FD_BUNDLE_URL:-$(fd_vsh_flag "$VSH" "--block-engine-url")}"
  reject_placeholder "--block-engine-url" "$FDC_BUNDLE_URL"
  if [[ -z "$FDC_BUNDLE_URL" ]]; then
    log_error "${VALIDATOR_SH} has no --block-engine-url. Pass --block-engine-url <url> for the region"
    log_error "  closest to this host, or --no-block-engine to run with no bundles"
    exit 1
  fi
  FDC_TIP_PAY=$(fd_vsh_flag "$VSH" "--tip-payment-program-pubkey")
  FDC_TIP_DIST=$(fd_vsh_flag "$VSH" "--tip-distribution-program-pubkey")
  FDC_TIP_AUTH=$(fd_vsh_flag "$VSH" "--merkle-root-upload-authority")
  if ! $FD_MAINNET && [[ -z "$FDC_TIP_PAY" || -z "$FDC_TIP_DIST" || -z "$FDC_TIP_AUTH" ]]; then
    # The defaults below are Jito's mainnet programs: wrong on any other cluster
    log_error "${VALIDATOR_SH} does not name Jito's tip programs and upload authority for this cluster."
    log_error "  Add them there (--tip-payment-program-pubkey, --tip-distribution-program-pubkey,"
    log_error "  --merkle-root-upload-authority), or pass --no-block-engine"
    exit 1
  fi
  FDC_TIP_PAY="${FDC_TIP_PAY:-$FD_TIP_PAYMENT_PROGRAM}"
  FDC_TIP_DIST="${FDC_TIP_DIST:-$FD_TIP_DISTRIBUTION_PROGRAM}"
  FDC_TIP_AUTH="${FDC_TIP_AUTH:-$FD_TIP_DISTRIBUTION_AUTHORITY}"
  FDC_COMMISSION_BPS="${FD_COMMISSION_BPS:-$(fd_vsh_flag "$VSH" "--commission-bps")}"
  FDC_COMMISSION_BPS="${FDC_COMMISSION_BPS:-$CFG_COMMISSION_BPS}"
  if [[ -z "$FDC_COMMISSION_BPS" ]]; then
    log_error "No Jito tip commission to carry over — pass --commission-bps <bps>"
    exit 1
  fi
fi

# --- The BAM node (FireBAM) ---------------------------------------------------
# The one given; else the one already in the Firedancer config; else the one a
# Jito BAM validator.sh names, with FireBAM's port; else Jito's address for the
# cluster, which routes to the nearest node.
FDC_BAM_URL=""
if $FD_BAM; then
  if $FD_NO_BLOCK_ENGINE; then
    log_error "FireBAM is set up with the Block Engine's [tiles.bundle] beside [tiles.bam], and this host has no"
    log_error "  Block Engine settings to carry over: pass --block-engine-url <url> and --commission-bps <bps>"
    exit 1
  fi
  BAM_FROM="given"
  FDC_BAM_URL="$FD_BAM_URL"
  if [[ -z "$FDC_BAM_URL" && "$(fact fd_bam)" == "yes" ]]; then
    FDC_BAM_URL=$(fd_bam_url "$(fd_cfg_bam_url "$(probe "cat ${FD_CONFIG}")")" || true)
    BAM_FROM="carried over from ${FD_CONFIG}"
  fi
  if [[ -z "$FDC_BAM_URL" ]]; then
    FDC_BAM_URL=$(fd_bam_url "$(fd_vsh_flag "$VSH" "--bam-url")" || true)
    BAM_FROM="the node in ${VALIDATOR_SH}, on FireBAM's port"
  fi
  if [[ -z "$FDC_BAM_URL" ]]; then
    FDC_BAM_URL=$(fd_bam_default_url "$FDC_GENESIS_HASH") || {
      log_error "Jito has no BAM address for this cluster (genesis ${FDC_GENESIS_HASH:0:8}…): pass --bam-url <url>"
      exit 1
    }
    BAM_FROM="Jito's address for the cluster, which routes to the nearest node"
  fi
fi

# Shred receivers
if $FD_SHRED_DESTS_SET; then
  FDC_SHRED_DESTS="$FD_SHRED_DESTS"
else
  FDC_SHRED_DESTS=$(fd_vsh_flag_all "$VSH" "--shred-receiver-address" | paste -sd, - || true)
fi
reject_placeholder "--shred-receiver-address" "$FDC_SHRED_DESTS"
FDC_RSS_SIMPLE=false
[[ "$FDC_SHRED_DESTS" == *"${FD_DOUBLEZERO_GROUP}:"* ]] && FDC_RSS_SIMPLE=true

if $FD_VANILLA; then
  # Nobody outside the host reads them, and perch on the host reads loopback
  FDC_METRICS_ADDR="${FD_METRICS_ADDR:-127.0.0.1}"
else
  FDC_METRICS_ADDR="${FD_METRICS_ADDR:-$(fact ip)}"
  # The host's own answer, on its way into config.toml
  [[ -n "$FD_METRICS_ADDR" || "$FDC_METRICS_ADDR" =~ ^[0-9.]{7,15}$ ]] || FDC_METRICS_ADDR=""
fi
if [[ -z "$FDC_METRICS_ADDR" ]]; then
  log_error "Could not work out this host's IPv4 — pass --metrics-address"
  exit 1
fi

# --- The Yuca client (FireYuca) ----------------------------------------------
FDC_YUCA_BUILDERS=""
FDC_YUCA_STREAMS=""
if $FD_YUCA; then
  YUCA_FROM="given"
  FDC_YUCA_BUILDERS="$YUCA_BUILDERS"
  FDC_YUCA_STREAMS="$YUCA_BUNDLE_STREAMS"
  if [[ "$(fact fd_yuca)" == "yes" ]]; then
    YUCA_CFG_NOW=$(probe "cat ${FD_CONFIG}")
    if [[ -z "$FDC_YUCA_BUILDERS" ]]; then
      FDC_YUCA_BUILDERS=$(yuca_cfg_builders "$YUCA_CFG_NOW")
      YUCA_FROM="carried over from ${FD_CONFIG}"
    fi
    [[ -z "$FDC_YUCA_STREAMS" ]] && FDC_YUCA_STREAMS=$(yuca_cfg_streams "$YUCA_CFG_NOW")
  fi
  if [[ -z "$FDC_YUCA_BUILDERS" && "$SOURCE" == "yuca" ]]; then
    FDC_YUCA_BUILDERS=$(fd_vsh_flag "$VSH" "--yuca-builders")
    YUCA_FROM="carried over from ${VALIDATOR_SH}"
    if [[ -z "$FDC_YUCA_STREAMS" ]]; then
      FDC_YUCA_STREAMS=$(fd_vsh_flag "$VSH" "--yuca-bundle-streams")
      [[ "$FDC_YUCA_STREAMS" =~ ^[1-4]$ ]] || FDC_YUCA_STREAMS=""
    fi
  fi
  if [[ -z "$FDC_YUCA_BUILDERS" ]]; then
    log_error "FireYuca needs its builders: pass --yuca-builders <host:port>[,<host:port>], primary first"
    log_error "  The Yuca team gives them once it has listed this validator's identities and address:"
    while IFS= read -r line; do log_error "  ${line}"; done < <(yuca_tell_team "" "" "$(fact ip)" | tail -n +2)
    exit 1
  fi
  yuca_check_builders "$FDC_YUCA_BUILDERS" || exit 1
fi

# --- Arb signer and token ledgers --------------------------------------------
ARB_CONFIG_PATH=""
ARB_CONFIG_TEXT=""
SIGNER_FROM=""       # host path | upload | generate | keep
if [[ "$SOURCE" == "hexis" ]]; then
  ARB_CONFIG_PATH=$(fd_vsh_flag "$VSH" "--arb-config")
  ARB_CONFIG_TEXT=$(probe "cat ${ARB_CONFIG_PATH}")
fi

if $FD_VANILLA; then
  SIGNER_FROM="none"   # no arb, so no signer
elif [[ -n "$FD_SIGNER" ]]; then
  SIGNER_FROM="upload"
elif $FD_GENERATE_SIGNER; then
  SIGNER_FROM="generate"
elif [[ "$(fact fd_signer)" == "yes" ]]; then
  SIGNER_FROM="keep"
elif [[ -n "$ARB_CONFIG_TEXT" ]]; then
  SIGNER_FROM=$(fd_toml_get "$ARB_CONFIG_TEXT" "signer_path")
  # Read from a file the validator user owns, and handed to root's install
  if [[ -n "$SIGNER_FROM" && ! "$SIGNER_FROM" =~ $RE_PATH ]]; then
    log_error "signer_path in the arb config on ${SOL_HOST} is not a plain absolute path — pass --hexis-signer <signing_key.json>"
    exit 1
  fi
fi
if [[ -z "$SIGNER_FROM" ]]; then
  log_error "No arb signer: ${SOURCE_LABEL} has none to reuse. Pass --hexis-signer <signing_key.json>,"
  log_error "  or --generate-signer to make one (flash loans stay off until Hexis has its MarginFi account)"
  exit 1
fi

# Token ledgers travel with the signer: the ones in arb-config.toml, or the
# Hexis defaults when the signer is the one Hexis issues.
JUP_LEDGER=""; OKX_LEDGER=""
if $FD_VANILLA; then
  :
elif [[ -n "$ARB_CONFIG_TEXT" ]]; then
  JUP_LEDGER=$(fd_toml_get "$ARB_CONFIG_TEXT" "jupiter_token_ledger")
  OKX_LEDGER=$(fd_toml_get "$ARB_CONFIG_TEXT" "okx_token_ledger")
elif [[ "$SIGNER_FROM" == "upload" ]]; then
  JUP_LEDGER="$HEXIS_JUPITER_TOKEN_LEDGER"
  OKX_LEDGER="$HEXIS_OKX_TOKEN_LEDGER"
fi
$FD_JUPITER_LEDGER_SET && JUP_LEDGER="$FD_JUPITER_LEDGER"
$FD_OKX_LEDGER_SET && OKX_LEDGER="$FD_OKX_LEDGER"

# --- The Concorde's own tables ------------------------------------------------
if $FD_VANILLA; then
  # Vanilla Firedancer has no [arb] table and refuses a key it does not know
  CONFIG_TEXT="$(fd_render_base_config reawaken.sh)"
else
  if [[ -n "$FD_CONCORDE_TABLES" ]]; then
    CONCORDE_TEXT=$(cat "$FD_CONCORDE_TABLES")
  else
    log_info "Fetching the Concorde config tables from ${HEXIS_REPO} (${FD_DOCS_BRANCH})"
    CONCORDE_TEXT=$(fd_fetch_concorde_tables) || { log_error "Could not fetch config.toml.example — pass --concorde-tables <path>"; exit 1; }
  fi
  if ! grep -q '^\[arb\]' <<<"$CONCORDE_TEXT" || ! grep -qE '^[[:space:]]*signer_key_path[[:space:]]*=' <<<"$CONCORDE_TEXT"; then
    log_error "The Concorde config tables have no [arb] table with signer_key_path — refusing to guess"
    exit 1
  fi

  CONFIG_TEXT="$(fd_render_base_config reawaken.sh)

$(fd_render_concorde_tables "$CONCORDE_TEXT" "$FD_SIGNER_PATH" "$JUP_LEDGER" "$OKX_LEDGER")"
fi

# --- Plan ------------------------------------------------------------------
echo ""
if [[ "$MODE" == "upgrade" ]]; then
  if [[ -n "$FD_SWITCH" ]]; then
    log_info "Plan for ${SOL_HOST} (${FD_WAS_LABEL} ${OLD_RELEASE} -> ${FD_FLAVOR_LABEL} ${FD_NEW_NAME}; settings from ${VALIDATOR_SH}):"
  else
    log_info "Plan for ${SOL_HOST} (Firedancer ${OLD_RELEASE} -> ${FD_NEW_NAME}; settings from ${VALIDATOR_SH}):"
  fi
else
  FD_PLAN_TO=$(if $FD_YUCA; then echo "FireYuca"; elif $FD_BAM; then echo "FireBAM"; elif $FD_VANILLA; then echo "$FD_VANILLA_LABEL"; else echo "Firedancer with the Concorde"; fi)
  if $HAS_AGAVE; then
    log_info "Plan for ${SOL_HOST} (${SOURCE_LABEL} -> ${FD_PLAN_TO}):"
  else
    log_info "Plan for ${SOL_HOST} (new install of ${FD_PLAN_TO}; this becomes ${FD_CONFIG}):"
  fi
fi
log_info "  Identity:       ${IDENTITY_LABEL}"
log_info "  Vote account:   ${FDC_VOTE_ACCOUNT:-none}"
for voter in $AGAVE_VOTERS; do
  log_info "  Auth voter:     $(fd_key_label "$KEY_INFO" "$voter")"
done
log_info "  Data:           ${FDC_BASE}   accounts: ${FDC_ACCOUNTS}"
log_info "  Runs as:        ${FDC_USER} (after starting as root)"
if [[ -n "$FDC_BUNDLE_URL" ]]; then
  log_info "  Block Engine:   ${FDC_BUNDLE_URL}  commission ${FDC_COMMISSION_BPS} bps"
  if [[ "$FDC_TIP_AUTH" != "$FD_TIP_DISTRIBUTION_AUTHORITY" ]]; then
    log_warn "  Tip authority:  ${FDC_TIP_AUTH}, carried over from ${VALIDATOR_SH}."
    log_warn "                  The Hexis Firedancer docs use ${FD_TIP_DISTRIBUTION_AUTHORITY} — confirm which is current"
  fi
else
  log_warn "  Block Engine:   OFF — no bundles, no bundle tips"
fi
log_info "  Leader shreds:  ${FDC_SHRED_DESTS:-none}"
if [[ -n "$FDC_SNAPSHOT_ALLOW_LIST" ]]; then
  if $HAS_AGAVE; then
    log_info "  Snapshots from: the ${KNOWN_COUNT} known validators in ${VALIDATOR_SH}"
  else
    log_info "  Snapshots from: the ${KNOWN_COUNT} known validators"
  fi
else
  log_info "  Snapshots from: any gossip peer (Firedancer's default)"
fi
if $FD_VANILLA; then
  log_info "  Metrics:        ${FDC_METRICS_ADDR}:${FD_METRICS_PORT}  (no firewall rule is added for it)"
  if $FD_YUCA; then
    log_info "  Yuca builders:  ${FDC_YUCA_BUILDERS//,/, then }  (${YUCA_FROM}; outbound TCP only)"
    log_info "  Bundle streams: ${FDC_YUCA_STREAMS:-left to the build default}"
    [[ -z "$FDC_BUNDLE_URL" ]] && log_warn "                  With no Block Engine the builder builds from its own TPU only: no bundles, no tips"
    log_info "  Arb:            none — FireYuca has no Hexis arb. No signer, no Control port"
  elif $FD_BAM; then
    log_info "  BAM node:       ${FDC_BAM_URL}  (${BAM_FROM})"
    log_info "                  outbound TCP ${FD_BAM_PORT}-$((FD_BAM_PORT + 1)) only; nothing listens"
    log_info "  Arb:            none — FireBAM has no Hexis arb. No signer, no Control port"
  else
    log_info "  Arb:            none — vanilla Firedancer. No signer, no Control port"
  fi
  if $FD_LEAVES_HEXIS; then
    if [[ "$SOURCE" == "hexis" ]]; then
      log_info "  Firewall:       the rule letting Hexis read the metrics is removed. Control port ${FD_CONTROL_PORT} stays"
      log_info "                  open to Hexis: the Hexis Agave client behind Firedancer uses it too"
    else
      log_info "  Firewall:       the rules letting Hexis reach Control ${FD_CONTROL_PORT} and metrics ${FD_METRICS_PORT} are removed"
    fi
    [[ "$(fact fd_signer)" == "yes" ]] && log_info "  Arb signer:     ${FD_SIGNER_PATH} is left where it is, unused"
  fi
else
  log_info "  Metrics:        ${FDC_METRICS_ADDR}:${FD_METRICS_PORT}  (open to ${FD_METRICS_ALLOW})"
  log_info "  Control:        port ${FD_CONTROL_PORT}  (open to ${FD_CONTROL_ALLOW})"
  case "$SIGNER_FROM" in
    upload)   log_info "  Arb signer:     ${FD_SIGNER} (uploaded)" ;;
    generate) log_warn "  Arb signer:     generated on the host — fund it; flash loans off until Hexis has its MarginFi account" ;;
    keep)     log_info "  Arb signer:     ${FD_SIGNER_PATH} (already installed)" ;;
    *)        log_info "  Arb signer:     ${SIGNER_FROM} (the Hexis Agave signer)" ;;
  esac
  log_info "  Token ledgers:  jupiter ${JUP_LEDGER:-none}, okx ${OKX_LEDGER:-none}"
fi
if $FD_ENABLE_RPC; then
  log_info "  RPC:            on (127.0.0.1:8899)"
else
  log_warn "  RPC:            off — anything reading 127.0.0.1:8899 on this host (solana catchup) stops working"
fi
if $SNAPSHOT_PREFETCH; then
  log_warn "  Snapshots:      none made or served. Cutover, upgrade and every start of the unit fetch the full one from the mirror when the one on disk is too old"
else
  log_warn "  Snapshots:      none made or served, and none pre-downloaded: every start downloads the full one from its peers"
fi
if $USES_JAG_SNAP; then
  log_warn "  jag-snap:       retired at cutover (container stopped, ${JAG_SNAP_PORT}/tcp closed); rollback brings it back"
fi
echo ""

if $DRY_RUN; then
  echo "[DRY RUN] ${FD_CONFIG} would be:"
  echo "$CONFIG_TEXT"
  echo ""
  echo "[DRY RUN] ${FD_UNIT} would be:"
  if $SNAPSHOT_PREFETCH; then
    fd_render_unit "$FD_BIN" "$FD_CONFIG" "$AGAVE_SERVICE" on
    echo "[DRY RUN] ${FD_PREFETCH_SCRIPT}: before each start, fetch the full snapshot from ${MIRROR_TEXT} into ${FDC_SNAPSHOTS} when the one on disk is too old"
  else
    fd_render_unit "$FD_BIN" "$FD_CONFIG" "$AGAVE_SERVICE" off
  fi
  echo ""
  if [[ -n "$FD_BUILD_TAG" ]]; then
    echo "[DRY RUN] would build ${FD_BUILD_REPO} ${FD_BUILD_TAG} on ${SOL_HOST} as ${SOL_USER}, in ${FD_DIR}/${FD_SRC_NAME}/${FD_BUILD_REPO##*/}:"
    fd_build_pick_cc
    fd_render_build "$FD_BUILD_REPO" "$FD_BUILD_TAG" "${FD_DIR}/${FD_SRC_NAME}/${FD_BUILD_REPO##*/}" "$FD_DIR" "$FD_BUILD_JOBS" "$FD_BUILD_CC"
    echo ""
  fi
  [[ "$MODE" == "upgrade" ]] && fd_restart_onto "$OLD_RELEASE" "$FD_NEW_NAME"
  echo "[DRY RUN] nothing was changed on ${SOL_HOST}"
  exit 0
fi

need_sudo

# --- Binary ------------------------------------------------------------------
DL_DIR=""
cleanup() { [[ -n "$DL_DIR" ]] && rm -rf "$DL_DIR"; return 0; }
trap cleanup EXIT

if [[ -n "$FD_TAG" ]]; then
  log_info "Downloading ${FD_ASSET} from ${FD_TAG}"
  DL_DIR=$(mktemp -d)
  if $FD_YUCA; then
    FD_BINARY=$(yuca_download "$YUCA_FIRE_REPO" "$FD_TAG" "$FD_ASSET" "$DL_DIR") || exit 1
  else
    FD_BINARY=$(fd_download "$FD_TAG" "$FD_ASSET" "$DL_DIR") || exit 1
  fi
fi

# put_binary_back — after a release was staged and what follows did not go
# through: point ${FD_BIN} at the release it had, so the binary and the config
# on the host still belong together. Does nothing when no release was there.
STAGED_RELEASE=""
WAS_RELEASE="$(fact fd_release)"
WAS_PREVIOUS=$(probe "cat ${FD_PREVIOUS_FILE} 2>/dev/null")
put_binary_back() {
  [[ -n "$STAGED_RELEASE" && -n "$WAS_RELEASE" && "$WAS_RELEASE" != "$STAGED_RELEASE" ]] || return 0
  [[ "$WAS_RELEASE" =~ $RE_RELEASE_TAG ]] || { log_warn "${FD_BIN} pointed at a release with an unexpected name (${WAS_RELEASE}) — not put back"; return 0; }
  local previous_step="rm -f ${FD_PREVIOUS_FILE}"
  [[ "$WAS_PREVIOUS" =~ $RE_RELEASE_TAG ]] && previous_step="echo \"${WAS_PREVIOUS}\" > ${FD_PREVIOUS_FILE}"
  sol_script <<SCRIPT
set -e
cd ${FD_DIR}
ln -s "releases/${WAS_RELEASE}/firedancer" .firedancer.next
mv -T .firedancer.next firedancer
${previous_step}
echo "active again: \$(readlink firedancer)"
SCRIPT
}

# --- Built on the host (--fd-build) --------------------------------------------
# The source is cloned and built as the validator user. Root is used for one
# thing, and only when it is missing: the compiler package the build needs.
if [[ -n "$FD_BUILD_TAG" ]]; then
  FD_SRC="${FD_DIR}/${FD_SRC_NAME}/${FD_BUILD_REPO##*/}"
  if [[ "$(fact agave_active)" == "active" || "$(fact fd_active)" == "active" ]]; then
    log_warn "${RUNNING} is running on ${SOL_HOST}. The build takes ${FD_BUILD_JOBS:-half} of its cores, at low priority,"
    log_warn "for some tens of minutes. On a host that is voting, that can cost vote credits and slots."
    confirm "Build ${FD_BUILD_REPO} ${FD_BUILD_TAG} on ${SOL_HOST} now?" || { log_info "Nothing changed"; exit 0; }
  fi
  fd_build_pick_cc
  FD_BUILD_PKGS="build-essential git"
  [[ "$FD_BUILD_CC" == "clang" ]] && FD_BUILD_PKGS+=" clang"
  if [[ "$(probe "dpkg -s ${FD_BUILD_PKGS} >/dev/null 2>&1 && echo yes")" != "yes" ]]; then
    log_info "Installing the packages the build needs (${FD_BUILD_PKGS// /, })"
    root_script <<SCRIPT
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y ${FD_BUILD_PKGS}
SCRIPT
  fi
  log_info "Building ${FD_BUILD_REPO} ${FD_BUILD_TAG} on ${SOL_HOST} (source and build stay in ${FD_SRC})"
  remote "mkdir -p ${FD_DIR}/releases ${FD_DIR}/${FD_SRC_NAME} && chmod 750 ${FD_DIR}"
  if ! fd_render_build "$FD_BUILD_REPO" "$FD_BUILD_TAG" "$FD_SRC" "$FD_DIR" "$FD_BUILD_JOBS" "$FD_BUILD_CC" | sol_script; then
    log_error "The build did not finish — nothing of the running setup has been changed"
    log_error "  The compiler output is on the host: ${FD_SRC}/.arise-build.log"
    remote "rm -f ${FD_DIR}/firedancer.incoming ${FD_DIR}/firedancer.incoming.source" || true
    exit 1
  fi
fi

if [[ -n "$FD_BINARY" || -n "$FD_BUILD_TAG" ]]; then
  if [[ -n "$FD_BINARY" ]]; then
    remote "mkdir -p ${FD_DIR}/releases && chmod 750 ${FD_DIR}"
    sol_write_file "${FD_DIR}/firedancer.incoming" 755 < "$FD_BINARY"
  fi

  NEW_VERSION=$(probe "${FD_DIR}/firedancer.incoming version 2>/dev/null | head -1")
  if [[ -z "$NEW_VERSION" ]]; then
    log_error "The ${FD_BUILD_TAG:+built}${FD_BINARY:+uploaded} binary does not run on this host — nothing has been changed"
    [[ -n "$FD_BINARY" ]] && log_error "  local file: ${FD_BINARY}"
    WHY=$(probe "${FD_DIR}/firedancer.incoming version 2>&1 | head -5; echo \"exit code \${PIPESTATUS[0]}\"")
    if [[ -z "$WHY" ]]; then
      log_error "  no response from ${SOL_HOST} — the SSH connection probably dropped. Re-run once it is back"
      exit 1
    fi
    while IFS= read -r line; do log_error "  host says: ${line}"; done <<< "$WHY"
    if $FD_VANILLA && ! $FD_YUCA; then
      log_error "  (an Illegal instruction means it was built for a newer CPU than this host's: build it here, or with MACHINE=linux_gcc_x86_64)"
    else
      log_error "  (an Illegal instruction means the build is for a newer CPU — try --fd-asset firedancer-linux-amd64)"
    fi
    remote "rm -f ${FD_DIR}/firedancer.incoming ${FD_DIR}/firedancer.incoming.source"
    exit 1
  fi
  RELEASE_NAME="${FD_TAG:-${NEW_VERSION%% *}}"
  # A build made here is named by its tag. FireBAM's says which it is, so it
  # never shares a directory with vanilla Firedancer built at the same tag.
  if [[ -n "$FD_BUILD_TAG" ]]; then
    RELEASE_NAME="$FD_BUILD_TAG"
    $FD_BAM && RELEASE_NAME="${FD_BUILD_TAG}+firebam"
  fi
  # Becomes a directory name on the host. What a binary says about itself is not
  # always a plain version, so fall back on a name made from the file's checksum.
  [[ "$RELEASE_NAME" =~ $RE_RELEASE_TAG || -z "$FD_BINARY" ]] || RELEASE_NAME="build-$(sha256_local "$FD_BINARY" | cut -c1-12)"
  log_info "Staging ${RELEASE_NAME} (${NEW_VERSION})"
  STAGED_RELEASE="$RELEASE_NAME"

  # Versioned directory plus an atomically renamed symlink, as ascend.sh does. A
  # running Firedancer keeps its open inode until it exits.
  sol_script <<SCRIPT
set -e
cd ${FD_DIR}
mkdir -p "releases/${RELEASE_NAME}"
mv firedancer.incoming "releases/${RELEASE_NAME}/firedancer"
# What a build made on the host was built from: repository, tag and commit
if [ -f firedancer.incoming.source ]; then mv firedancer.incoming.source "releases/${RELEASE_NAME}/SOURCE"; else rm -f "releases/${RELEASE_NAME}/SOURCE"; fi
# Remembered for 'upgrade --previous'
was="\$(readlink firedancer 2>/dev/null | sed -e 's|^releases/||' -e 's|/firedancer\$||')"
if [ -n "\$was" ] && [ "\$was" != "${RELEASE_NAME}" ]; then echo "\$was" > ${FD_PREVIOUS_FILE}; fi
ln -s "releases/${RELEASE_NAME}/firedancer" .firedancer.next
mv -T .firedancer.next firedancer
echo "active: \$(readlink firedancer)"
SCRIPT
elif [[ -z "$(fact fd_release)" ]]; then
  log_error "No Firedancer binary on ${SOL_HOST} yet — pass --fd-tag, --fd-binary or --fd-build"
  exit 1
else
  log_info "Keeping the staged binary: $(fact fd_release) ($(fact fd_version))"
fi

# --- Directories and the arb signer --------------------------------------------
if [[ "$SIGNER_FROM" == "upload" ]]; then
  # Streamed over SSH and created mode 600 — never readable by anyone else
  sol_write_file "${FD_SIGNER_PATH}.incoming" 600 < "$FD_SIGNER"
fi

case "$SIGNER_FROM" in
  none)     SIGNER_STEP="true" ;;
  upload)   SIGNER_STEP="install -o root -g root -m 0600 ${FD_SIGNER_PATH}.incoming ${FD_SIGNER_PATH} && rm -f ${FD_SIGNER_PATH}.incoming" ;;
  generate) SIGNER_STEP="test -e ${FD_SIGNER_PATH} || ${FD_BIN} keys new ${FD_SIGNER_PATH}; chown root:root ${FD_SIGNER_PATH}; chmod 0600 ${FD_SIGNER_PATH}" ;;
  keep)     SIGNER_STEP="true" ;;
  *)        SIGNER_STEP="install -o root -g root -m 0600 -- ${SIGNER_FROM} ${FD_SIGNER_PATH}" ;;
esac

SIGNER_REPORT="echo \"arb signer: \$(${FD_BIN} keys pubkey ${FD_SIGNER_PATH} 2>/dev/null || echo unreadable)\""
if $FD_VANILLA; then
  SIGNER_REPORT="true"
  log_info "Preparing directories"
else
  log_info "Preparing directories and the arb signer"
fi
root_script <<SCRIPT
set -e
if ! id -u ${FDC_USER} >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin ${FDC_USER}
  echo "created user ${FDC_USER}"
fi
mkdir -p "${FDC_BASE}" "${FDC_SNAPSHOTS}" "\$(dirname "${FDC_ACCOUNTS}")"
$(fd_chown_cmd "$FDC_USER") "${FDC_BASE}" "${FDC_SNAPSHOTS}" "\$(dirname "${FDC_ACCOUNTS}")"
chmod ${FD_SNAPSHOTS_MODE} "${FDC_SNAPSHOTS}"

# Firedancer reads the signer as root at boot, before it drops privileges
${SIGNER_STEP}
${SIGNER_REPORT}
SCRIPT

# --- Config: write, check against the real binary, then install -----------------
printf '%s\n' "$CONFIG_TEXT" | sol_write_file "${FD_CONFIG}.new" 640

log_info "Checking the config with 'firedancer mem'"
CHECK=$(mem_check "${FD_CONFIG}.new")
if ! grep -q "Total Memory Locked" <<<"$CHECK"; then
  log_error "Firedancer rejects the generated config — it has NOT been installed:"
  echo "${CHECK:-  (no output — the SSH connection may have dropped)}"
  log_error "Left for inspection at ${FD_CONFIG}.new"
  put_binary_back
  exit 1
fi
while IFS= read -r line; do log_info "  $(sed -E 's/^ +//; s/ +/ /g' <<<"$line")"; done < <(grep -E "Total|Required" <<<"$CHECK")

HUGE_PAGE_OUTLOOK=$(huge_page_outlook "$(required_gigantic_pages "$CHECK")")
LOCKED_GIB=$(grep -m1 "Total Memory Locked" <<<"$CHECK" | grep -oE '[0-9]+ GiB' | head -1 | grep -oE '[0-9]+' || true)
MEM_GIB=$(fact mem_gib)
# Read from the host and used in arithmetic below, where bash would evaluate
# anything that is not a number
[[ "$MEM_GIB" =~ ^[0-9]{1,6}$ ]] || MEM_GIB=""
if [[ -n "$LOCKED_GIB" && -n "$MEM_GIB" ]]; then
  if (( LOCKED_GIB + 16 > MEM_GIB )); then
    log_error "Firedancer locks ${LOCKED_GIB} GiB and this host has ${MEM_GIB} GiB — it will not start"
    exit 1
  elif (( LOCKED_GIB * 100 > MEM_GIB * 75 )); then
    log_warn "Firedancer locks ${LOCKED_GIB} GiB of this host's ${MEM_GIB} GiB — little is left for anything else"
  fi
fi

if [[ "$(fact fd_config)" == "yes" ]]; then
  DIFF_OUT=$(probe "diff -u ${FD_CONFIG} ${FD_CONFIG}.new")
  if [[ -z "$DIFF_OUT" ]]; then
    log_info "${FD_CONFIG} is unchanged"
    remote "rm -f ${FD_CONFIG}.new"
  else
    echo ""
    echo "$DIFF_OUT"
    echo ""
    if confirm "Replace ${FD_CONFIG} with this?"; then
      remote "cp -a ${FD_CONFIG} ${FD_CONFIG}.bak.\$(date +%Y%m%d%H%M%S) && mv ${FD_CONFIG}.new ${FD_CONFIG}"
      log_info "Config replaced — the previous one is kept as ${FD_CONFIG}.bak.*"
    else
      remote "rm -f ${FD_CONFIG}.new"
      log_warn "Left ${FD_CONFIG} as it was"
      if [[ -n "$FD_SWITCH" ]]; then
        # The config that was kept is the other Firedancer's: the new binary
        # would not start with it
        put_binary_back
        log_error "${FD_WAS_LABEL}'s config does not suit ${FD_FLAVOR_LABEL}, so the binary was put back too. Nothing was changed."
        exit 1
      fi
    fi
  fi
else
  remote "mv ${FD_CONFIG}.new ${FD_CONFIG}"
  log_info "Config installed at ${FD_CONFIG}"
fi

# --- systemd unit and firewall -----------------------------------------------
UNIT_PREFETCH=on
$SNAPSHOT_PREFETCH || UNIT_PREFETCH=off
UNIT_TEXT="$(fd_render_unit "$FD_BIN" "$FD_CONFIG" "$AGAVE_SERVICE" "$UNIT_PREFETCH")"
UFW_RULES=""
UFW_SAYS="Control ${FD_CONTROL_PORT} from ${FD_CONTROL_ALLOW}; metrics ${FD_METRICS_PORT} from ${FD_METRICS_ALLOW}; p2p udp ${FD_P2P_UDP_PORTS}"
UFW_OFF_SAYS="ufw is not active — firewall ${FD_CONTROL_PORT}/tcp and ${FD_METRICS_PORT}/tcp to the Hexis addresses yourself"
if $FD_VANILLA; then
  # Nothing of Hexis's to let in: only Firedancer's own p2p ports
  UFW_SAYS="p2p udp ${FD_P2P_UDP_PORTS}"
  UFW_OFF_SAYS="ufw is not active — nothing restricts what reaches this host"
else
  for src in $FD_CONTROL_ALLOW; do
    UFW_RULES+="ufw allow from ${src} to any port ${FD_CONTROL_PORT} proto tcp >/dev/null
"
  done
  UFW_RULES+="ufw allow from ${FD_METRICS_ALLOW} to any port ${FD_METRICS_PORT} proto tcp >/dev/null
"
fi
for port in $FD_P2P_UDP_PORTS; do
  UFW_RULES+="ufw allow ${port}/udp >/dev/null
"
done
if $FD_LEAVES_HEXIS; then
  # What staging the Concorde opened to Hexis. The Control rules stay when the
  # Agave client behind Firedancer is the Hexis one: its Control is that port.
  UFW_RULES+="ufw delete allow from ${FD_METRICS_ALLOW} to any port ${FD_METRICS_PORT} proto tcp >/dev/null 2>&1 || true
"
  UFW_SAYS+="; closed metrics ${FD_METRICS_PORT} to Hexis"
  if [[ "$SOURCE" != "hexis" ]]; then
    for src in $FD_CONTROL_ALLOW; do
      UFW_RULES+="ufw delete allow from ${src} to any port ${FD_CONTROL_PORT} proto tcp >/dev/null 2>&1 || true
"
    done
    UFW_SAYS+=" and Control ${FD_CONTROL_PORT}"
  fi
fi

log_info "Installing firedancer.service (not enabled), log rotation and the firewall rules"
root_script <<SCRIPT
set -e
$(fd_render_prefetch_install "$UNIT_PREFETCH" "${SNAPSHOT_MIRROR:-$FD_SNAPSHOT_MIRROR}" "$FDC_SNAPSHOTS" "$FD_USER" "$FD_CONFIG" "$FDC_LOG")
cat > ${FD_UNIT} <<'UNITEOF'
${UNIT_TEXT}
UNITEOF
$(fd_render_logrotate_install "$FDC_LOG")
$(fd_render_nofile_sysctl)
$(render_needrestart_exclude "$AGAVE_SERVICE")
systemctl daemon-reload
echo "firedancer.service installed — enabled: \$(systemctl is-enabled firedancer 2>/dev/null || true)"

if ufw status 2>/dev/null | grep -q "Status: active"; then
${UFW_RULES}  echo "ufw: ${UFW_SAYS}"
else
  echo "${UFW_OFF_SAYS}"
fi
SCRIPT

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if [[ "$MODE" == "upgrade" ]]; then
  # Config and signer are checked above; the config must also pass with the new binary
  CHECK=$(mem_check "$FD_CONFIG")
  if ! grep -q "Total Memory Locked" <<<"$CHECK"; then
    log_error "${FD_CONFIG} does not pass 'firedancer mem' with the new release — not restarting:"
    echo "$CHECK"
    put_binary_back
    exit 1
  fi
  fd_restart_onto "$OLD_RELEASE" "$(probe "readlink ${FD_BIN}" | sed -e 's|^releases/||' -e 's|/firedancer$||')"
  exit 0
fi

echo ""
log_info "============================================"
if [[ "$RUNNING" == "nothing" ]]; then
  log_info "stage complete — no validator is running on ${SOL_HOST} yet"
else
  log_info "stage complete — ${RUNNING} is still what runs on ${SOL_HOST}"
fi
log_info "============================================"
log_info "Staged:  ${FD_BIN} -> $(probe "readlink ${FD_BIN}")"
if $FD_VANILLA; then
  log_info "         ${FD_CONFIG}, ${FD_UNIT}"
else
  log_info "         ${FD_CONFIG}, ${FD_SIGNER_PATH}, ${FD_UNIT}"
fi
log_info ""
[[ -n "${HUGE_PAGE_OUTLOOK:-}" ]] && log_info "Huge pages: ${HUGE_PAGE_OUTLOOK}"
if $FD_YUCA; then
  # The pubkeys are worked out on the host; nothing but letters and digits is shown
  YUCA_KEYS=$(probe "$(fd_key_info_cmd "/home/${SOL_USER}/staked_identity.json" "/home/${SOL_USER}/unstaked_identity.json")")
  YUCA_STAKED=$(grep -m1 -F "/home/${SOL_USER}/staked_identity.json|" <<<"$YUCA_KEYS" | cut -d'|' -f3 || true)
  YUCA_STANDBY=$(grep -m1 -F "/home/${SOL_USER}/unstaked_identity.json|" <<<"$YUCA_KEYS" | cut -d'|' -f3 || true)
  [[ "$YUCA_STAKED" =~ ^[A-Za-z0-9]{32,44}$ ]] || YUCA_STAKED=""
  [[ "$YUCA_STANDBY" =~ ^[A-Za-z0-9]{32,44}$ ]] || YUCA_STANDBY=""
  while IFS= read -r line; do log_info "$line"; done < <(yuca_tell_team "$YUCA_STAKED" "$YUCA_STANDBY" "$(fact ip)")
  log_info ""
fi
log_info "Nothing was stopped or started. When you are ready:"
log_info "  $(system_cmd "$FD_GOAL")"
if $HAS_AGAVE; then
  log_info "and to go back to ${SOURCE_LABEL} afterwards:"
  log_info "  $(system_cmd "$BACK_GOAL")"
fi
