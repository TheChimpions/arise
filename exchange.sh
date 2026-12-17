#!/usr/bin/env bash
#
# exchange.sh — move a validator's staked identity from one running host to another.
#
# Named for Shadow Exchange: the two trade places. The host that holds the
# identity drops to its unstaked key, and the standby that is already caught up
# takes the staked one. Neither validator restarts.
#
#   exchange.sh --from <host> --to <host> [OPTIONS]
#
# It runs on your machine and talks to both hosts itself. Neither host logs in
# to the other, so no key of one is ever placed on the other, and the vote
# history is passed along through this machine.
#
# Either host may run Agave (any build: Jito, Hexis, AgaveYuca) or Firedancer
# (any build: vanilla, Hexis Concorde, FireYuca), in any pairing.

set -euo pipefail

HEXIS_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/hexis.sh"
if [[ ! -f "$HEXIS_LIB" ]]; then
  echo "Missing $HEXIS_LIB — run this from a checkout, not as a lone copied file" >&2
  exit 1
fi
# shellcheck source=lib/hexis.sh
source "$HEXIS_LIB"
REMOTE_LIB="$(dirname "$HEXIS_LIB")/remote.sh"
if [[ ! -f "$REMOTE_LIB" ]]; then
  echo "Missing $REMOTE_LIB — run this from a checkout, not as a lone copied file" >&2
  exit 1
fi
# shellcheck source=lib/remote.sh
source "$REMOTE_LIB"

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
FROM_HOST=""
TO_HOST=""
SSH_KEY_BOTH=""
FROM_KEY=""
TO_KEY=""
SOL_USER="sol"
ADMIN_USER="monarch"
MIN_IDLE_TIME=2
MAX_DELINQUENT_STAKE=5
USE_VOTE_HISTORY=true
RPC_URL=""
ASSUME_YES=false
DRY_RUN=false

usage() {
  cat <<EOF
Usage: $([[ -n "${ARISE_CMD:-}" ]] && echo "${ARISE_CMD} exchange" || echo "$0") --from <host> --to <host> [OPTIONS]

Moves the staked identity from the validator that is voting (--from) to a
standby that is running and caught up on its unstaked identity (--to). Neither
restarts. Run it from your machine: it logs in to both hosts itself, and
neither host needs a key for the other.

What it does, in order:
  1. Reads both hosts and refuses if anything is off (see "Checks")
  2. Waits for a window with no leader slot
  3. --from: switches to ~/unstaked_identity.json, and points ~/identity.json
     at it so a restart does not bring the staked identity back
  4. Passes the vote history file from --from to --to, through this machine
  5. --to: switches to ~/staked_identity.json and points ~/identity.json at it
  6. Checks that --to now runs the staked identity

If step 4 or 5 fails and --to did not take the identity, --from is given it back.

Required:
  --from <host>                 The host that holds the staked identity now.
                                An address or a Host alias from your SSH config
  --to <host>                   The standby that takes it

Either may run Agave or Firedancer, in any pairing. Between two Firedancer
hosts the window is found with 'firedancer wait' on --from, which needs
Firedancer 26.11 or newer there. That one command runs as root, through the
admin user; everything else runs as the validator user.

Options:
  --ssh-key <path>              SSH key for both hosts (default: the alias's
                                IdentityFile)
  --from-ssh-key <path>         SSH key for --from only
  --to-ssh-key <path>           SSH key for --to only
  --sol-user <name>             The validator user on both hosts (default: sol)
  --admin-user <name>           The user that holds sudo on --from (default:
                                monarch). Only used between two Firedancer
                                hosts: 'firedancer wait' has to run as root
  --min-idle-time <minutes>     Minutes without a leader slot to wait for
                                (default: 2)
  --max-delinquent-stake <pct>  Do not go ahead while more than this share of
                                stake is delinquent (default: 5)
  --no-vote-history             Do not pass the vote history file along.
                                Instead, wait until everything --from can have
                                voted on is finalized, and only then give --to
                                the identity. Slower by about half a minute.
                                For when --to cannot read the file --from writes
  --rpc-url <url>               An RPC of the cluster the validators are on.
                                Only needed for --no-vote-history between two
                                Firedancer hosts, where neither has an RPC of
                                its own to ask about finality
  --yes                         Do not ask before step 3
  --dry-run                     Read both hosts, run the checks, print what
                                would run, and change nothing
  -h, --help                    Show this help

Checks before anything changes:
  - both validators are running, and --to reports itself caught up (Agave: its
    RPC health; Firedancer: replay_is_caught_up in its metrics)
  - ~/staked_identity.json is the same key on both hosts
  - --to is not already running the staked identity
  - the two hosts do not share an unstaked identity
  - both vote for the same account (validator.sh, or the Firedancer config)
  - the vote history file is there on --from (unless --no-vote-history)
EOF
  exit "${1:-1}"
}

die() { log_error "$*"; exit 1; }

RE_HOST='^[A-Za-z0-9][A-Za-z0-9._:-]*$'
RE_USER='^[a-z_][a-z0-9_-]{0,31}$'
RE_PUBKEY='^[1-9A-HJ-NP-Za-km-z]{32,44}$'
RE_PATH='^/[A-Za-z0-9._/+-]+$'
RE_URL='^https?://[A-Za-z0-9._:/?=&%-]+$'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from)                 need_arg "$@"; FROM_HOST="$2";            shift 2 ;;
    --to)                   need_arg "$@"; TO_HOST="$2";              shift 2 ;;
    --ssh-key)              need_arg "$@"; SSH_KEY_BOTH="$2";         shift 2 ;;
    --from-ssh-key)         need_arg "$@"; FROM_KEY="$2";             shift 2 ;;
    --to-ssh-key)           need_arg "$@"; TO_KEY="$2";               shift 2 ;;
    --sol-user)             need_arg "$@"; SOL_USER="$2";             shift 2 ;;
    --admin-user)           need_arg "$@"; ADMIN_USER="$2";           shift 2 ;;
    --min-idle-time)        need_arg "$@"; MIN_IDLE_TIME="$2";        shift 2 ;;
    --max-delinquent-stake) need_arg "$@"; MAX_DELINQUENT_STAKE="$2"; shift 2 ;;
    --no-vote-history)      USE_VOTE_HISTORY=false;                   shift ;;
    --rpc-url)              need_arg "$@"; RPC_URL="$2";              shift 2 ;;
    --yes)                  ASSUME_YES=true;                          shift ;;
    --dry-run)              DRY_RUN=true;                             shift ;;
    -h|--help)              usage 0 ;;
    *)                      log_error "Unknown option: $1"; usage ;;
  esac
done

[[ -n "$FROM_HOST" ]] || { log_error "--from is required"; usage; }
[[ -n "$TO_HOST" ]]   || { log_error "--to is required"; usage; }
[[ "$FROM_HOST" =~ $RE_HOST ]] || die "--from is not a valid host: $FROM_HOST"
[[ "$TO_HOST" =~ $RE_HOST ]]   || die "--to is not a valid host: $TO_HOST"
[[ "$SOL_USER" =~ $RE_USER ]]  || die "--sol-user is not a valid user name: $SOL_USER"
[[ "$ADMIN_USER" =~ $RE_USER ]] || die "--admin-user is not a valid user name: $ADMIN_USER"
[[ "$MIN_IDLE_TIME" =~ ^[0-9]{1,4}$ ]] || die "--min-idle-time must be a number of minutes: $MIN_IDLE_TIME"
[[ "$MAX_DELINQUENT_STAKE" =~ ^[0-9]{1,3}$ ]] || die "--max-delinquent-stake must be a percentage: $MAX_DELINQUENT_STAKE"
[[ -z "$RPC_URL" || "$RPC_URL" =~ $RE_URL ]] || die "--rpc-url is not a valid http(s) URL"

# ---------------------------------------------------------------------------
# The two hosts. Each has its own address, key and SSH options.
# ---------------------------------------------------------------------------
# side_resolve <host> <key given for this side> — sets SSH_HOST and SSH_KEY
side_resolve() {
  SSH_HOST="$1"
  SSH_KEY="${2:-$SSH_KEY_BOTH}"
  resolve_host_alias
  [[ -n "$SSH_KEY" ]] || die "No SSH key for $1: pass --ssh-key, or give its entry in your SSH config an IdentityFile"
  [[ -f "$SSH_KEY" ]] || die "SSH key not found: $SSH_KEY"
}
# Agent and port forwarding are off for both: nothing of this machine's is
# lent to either host, and an alias's LocalForward is not opened. A connection
# that goes quiet is given up on after half a minute, so a step never hangs
# while the identity runs on neither host.
side_opts() {
  printf '%s\n' -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o IdentitiesOnly=yes \
    -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
    -o ForwardAgent=no -o ClearAllForwardings=yes \
    -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -i "$1"
}

side_resolve "$FROM_HOST" "$FROM_KEY"
FROM_ADDR="$SSH_HOST"
FROM_OPTS=()
while IFS= read -r o; do FROM_OPTS+=("$o"); done < <(side_opts "$SSH_KEY")
side_resolve "$TO_HOST" "$TO_KEY"
TO_ADDR="$SSH_HOST"
TO_OPTS=()
while IFS= read -r o; do TO_OPTS+=("$o"); done < <(side_opts "$SSH_KEY")

[[ "$FROM_ADDR" != "$TO_ADDR" ]] || die "--from and --to are the same host ($FROM_ADDR)"

FROM_SOL="${SOL_USER}@${FROM_ADDR}"
TO_SOL="${SOL_USER}@${TO_ADDR}"

from_ssh() { ssh "${FROM_OPTS[@]}" "$FROM_SOL" "$@"; }
to_ssh()   { ssh "${TO_OPTS[@]}" "$TO_SOL" "$@"; }

# ---------------------------------------------------------------------------
# Step 1: read both hosts
# ---------------------------------------------------------------------------
# The same questions for both. Everything is read as the validator user.
probe_script() {
  cat <<PROBE
# exchange probe: $1
PROBE
  cat <<'PROBE'
export PATH="$HOME/.local/share/solana/install/releases/active_release/bin:$HOME/.local/share/solana/install/active_release/bin:$PATH"
f() { printf 'FACT|%s|%s\n' "$1" "$2"; }
f agave_active "$(systemctl is-active sol 2>/dev/null || true)"
f fd_active "$(systemctl is-active firedancer 2>/dev/null || true)"
VSH="$HOME/validator.sh"
LEDGER=""; RPC_PORT=8899
if [ -r "$VSH" ]; then
  LEDGER=$(sed -n 's/.*--ledger[ =]\([^ \\]*\).*/\1/p' "$VSH" | head -1)
  [ -n "$LEDGER" ] || LEDGER=$(sed -n 's/.*[[:space:]]-l[ =]\([^ \\]*\).*/\1/p' "$VSH" | head -1)
  P=$(sed -n 's/.*--rpc-port[ =]\([0-9]*\).*/\1/p' "$VSH" | head -1)
  [ -n "$P" ] && RPC_PORT="$P"
  f vote_account "$(sed -n 's/.*--vote-account[ =]\([^ \\]*\).*/\1/p' "$VSH" | head -1)"
fi
f ledger "$LEDGER"
f rpc_port "$RPC_PORT"
AGAVE_BIN=""
PID=$(systemctl show -p MainPID --value sol 2>/dev/null || true)
if [ -n "$PID" ] && [ "$PID" != "0" ]; then AGAVE_BIN=$(readlink "/proc/$PID/exe" 2>/dev/null || true); fi
f agave_bin "$AGAVE_BIN"
FD_EXEC=$(systemctl cat firedancer 2>/dev/null | sed -n 's/^ExecStart=//p' | head -1)
FD_BIN=${FD_EXEC%% *}
FD_CONFIG=$(printf '%s\n' "$FD_EXEC" | sed -n 's/.*--config[ =]\([^ ]*\).*/\1/p')
f fd_bin "$FD_BIN"
f fd_config "$FD_CONFIG"
FD_WAIT=no
if [ -n "$FD_BIN" ] && "$FD_BIN" --help 2>&1 | grep -q '^ *wait '; then FD_WAIT=yes; fi
f fd_wait "$FD_WAIT"
if [ -n "$FD_CONFIG" ] && [ -r "$FD_CONFIG" ]; then
  f fd_vote_account "$(awk '$1=="vote_account" { gsub(/"/,"",$3); print $3; exit }' "$FD_CONFIG")"
fi
f solana "$(command -v solana 2>/dev/null || true)"
FD_NOW=""
if [ -n "$FD_BIN" ] && [ -n "$FD_CONFIG" ] && systemctl is-active --quiet firedancer 2>/dev/null; then
  FD_NOW=$("$FD_BIN" get-identity --config "$FD_CONFIG" 2>/dev/null | tail -1 || true)
fi
f fd_identity_now "$FD_NOW"
# Firedancer has no RPC to ask for its health: its metrics say whether replay has caught up
FD_UP=""
if [ -n "$FD_NOW" ]; then
  M_ADDR=$(awk '/^\[/{s=$0} s=="[tiles.metric]" && $1=="prometheus_listen_address" { gsub(/"/,"",$3); print $3; exit }' "$FD_CONFIG")
  M_PORT=$(awk '/^\[/{s=$0} s=="[tiles.metric]" && $1=="prometheus_listen_port" { print $3; exit }' "$FD_CONFIG")
  FD_UP=$(curl -s -m 5 "http://${M_ADDR:-127.0.0.1}:${M_PORT:-7999}/metrics" 2>/dev/null | awk '$1 ~ /^replay_is_caught_up/ { print $2; exit }' || true)
fi
f fd_caught_up "$FD_UP"
FD_BASE=""
if [ -n "$FD_CONFIG" ] && [ -r "$FD_CONFIG" ]; then
  FD_BASE=$(awk '/^\[/{s=$0} s=="[paths]" && $1=="base" { gsub(/"/,"",$3); print $3; exit }' "$FD_CONFIG")
fi
f fd_base "$FD_BASE"
STAKED=""; UNSTAKED=""
if command -v solana-keygen >/dev/null 2>&1; then
  STAKED=$(solana-keygen pubkey "$HOME/staked_identity.json" 2>/dev/null || true)
  UNSTAKED=$(solana-keygen pubkey "$HOME/unstaked_identity.json" 2>/dev/null || true)
  f keygen yes
else
  f keygen no
fi
f staked "$STAKED"
f unstaked "$UNSTAKED"
f identity_link "$(readlink "$HOME/identity.json" 2>/dev/null || true)"
NOW=""
if [ -n "$AGAVE_BIN" ] && [ -n "$LEDGER" ]; then
  NOW=$("$AGAVE_BIN" --ledger "$LEDGER" contact-info 2>/dev/null | awk '$1 == "Identity:" { print $2; exit }' || true)
fi
f identity_now "$NOW"
f health "$(curl -s -m 5 -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"getHealth"}' "http://127.0.0.1:${RPC_PORT}" 2>/dev/null | sed -n 's/.*"result":"\([a-z]*\)".*/\1/p' || true)"
for dir in "$LEDGER" "$FD_BASE"; do
  [ -n "$dir" ] && [ -n "$STAKED" ] || continue
  VH="$dir/vote_history-$STAKED.bin"
  if [ -s "$VH" ]; then f "vote_history_$( [ "$dir" = "$FD_BASE" ] && echo fd || echo agave )" "$VH"; fi
done
echo PROBE_DONE
PROBE
}

fact() { awk -F'|' -v k="$2" '$1 == "FACT" && $2 == k { print $3; exit }' <<<"$1"; }

log_info "Step 1: Reading both hosts"
ERR=$(mktemp)
trap 'rm -f "$ERR"' EXIT
if ! FROM_FACTS=$(probe_script from | from_ssh "bash -s" 2>"$ERR") || ! grep -q '^PROBE_DONE$' <<<"$FROM_FACTS"; then
  log_error "Cannot read ${FROM_SOL}: $(tr '\n' ' ' < "$ERR")"
  exit 1
fi
if ! TO_FACTS=$(probe_script to | to_ssh "bash -s" 2>"$ERR") || ! grep -q '^PROBE_DONE$' <<<"$TO_FACTS"; then
  log_error "Cannot read ${TO_SOL}: $(tr '\n' ' ' < "$ERR")"
  exit 1
fi

# --- the host that gives the identity up ---
FROM_CLIENT=""
if [[ "$(fact "$FROM_FACTS" fd_active)" == "active" ]]; then FROM_CLIENT="firedancer"
elif [[ "$(fact "$FROM_FACTS" agave_active)" == "active" ]]; then FROM_CLIENT="agave"
else die "No validator is running on ${FROM_SOL}: neither sol.service nor firedancer.service is active"
fi
[[ "$(fact "$FROM_FACTS" keygen)" == "yes" ]] || die "solana-keygen was not found on ${FROM_SOL}, so its identity keys cannot be read"
STAKED_PK=$(fact "$FROM_FACTS" staked)
FROM_UNSTAKED_PK=$(fact "$FROM_FACTS" unstaked)
[[ "$STAKED_PK" =~ $RE_PUBKEY ]] || die "${FROM_SOL} has no readable ~/staked_identity.json"
[[ "$FROM_UNSTAKED_PK" =~ $RE_PUBKEY ]] || die "${FROM_SOL} has no readable ~/unstaked_identity.json to drop to"
[[ "$FROM_UNSTAKED_PK" != "$STAKED_PK" ]] || die "On ${FROM_SOL}, unstaked_identity.json is the staked key"
FROM_HOME="/home/${SOL_USER}"

if [[ "$FROM_CLIENT" == "agave" ]]; then
  FROM_BIN=$(fact "$FROM_FACTS" agave_bin)
  FROM_LEDGER=$(fact "$FROM_FACTS" ledger)
  [[ "$FROM_BIN" =~ $RE_PATH ]]    || die "Could not find the running validator binary on ${FROM_SOL}"
  [[ "$FROM_LEDGER" =~ $RE_PATH ]] || die "Could not read --ledger from validator.sh on ${FROM_SOL}"
  FROM_NOW=$(fact "$FROM_FACTS" identity_now)
  [[ "$FROM_NOW" == "$STAKED_PK" ]] || die "${FROM_SOL} is not running the staked identity (it runs ${FROM_NOW:-an identity that could not be read}) — nothing to move from it"
  FROM_VH=$(fact "$FROM_FACTS" vote_history_agave)
  FROM_DROP="${FROM_BIN} --ledger ${FROM_LEDGER} set-identity ${FROM_HOME}/unstaked_identity.json"
  FROM_TAKE_BACK="${FROM_BIN} --ledger ${FROM_LEDGER} set-identity ${FROM_HOME}/staked_identity.json"
else
  FROM_BIN=$(fact "$FROM_FACTS" fd_bin)
  [[ "$FROM_BIN" =~ $RE_PATH ]] || die "Could not read the Firedancer binary from firedancer.service on ${FROM_SOL}"
  FROM_FD_CONFIG=$(fact "$FROM_FACTS" fd_config)
  [[ "$FROM_FD_CONFIG" =~ $RE_PATH ]] || die "Could not read --config from firedancer.service on ${FROM_SOL}"
  FROM_NOW=$(fact "$FROM_FACTS" fd_identity_now)
  [[ "$FROM_NOW" == "$STAKED_PK" ]] || die "${FROM_SOL} is not running the staked identity (it runs ${FROM_NOW:-an identity that could not be read}) — nothing to move from it"
  FROM_VH=$(fact "$FROM_FACTS" vote_history_fd)
  # Every firedancer command is given the config: without it the command builds
  # a default setup that does not match the running validator.
  FROM_DROP="${FROM_BIN} set-identity ${FROM_HOME}/unstaked_identity.json --config ${FROM_FD_CONFIG}"
  # Taking it back, Firedancer is handed the history it set aside when it let go
  FROM_TAKE_BACK="if [ -s ${FROM_VH}.bak ]; then ${FROM_BIN} set-identity ${FROM_HOME}/staked_identity.json --vote-history-file ${FROM_VH}.bak --config ${FROM_FD_CONFIG}; else ${FROM_BIN} set-identity ${FROM_HOME}/staked_identity.json --config ${FROM_FD_CONFIG}; fi"
fi
# Firedancer renames the file of the identity it lets go of to .bak. Whichever
# of the two is there and newer is the history as of the moment it let go.
if [[ "$FROM_CLIENT" == "firedancer" ]]; then
  FROM_VH_READ="if [ -s ${FROM_VH}.bak ] && { [ ! -e ${FROM_VH} ] || [ ${FROM_VH}.bak -nt ${FROM_VH} ]; }; then cat ${FROM_VH}.bak; else cat ${FROM_VH}; fi"
else
  FROM_VH_READ="cat ${FROM_VH:-}"
fi
# Read from the host and put into commands run there: a plain path, or nothing
[[ -z "$FROM_VH" || "$FROM_VH" =~ $RE_PATH ]] || die "The vote history path read from ${FROM_SOL} is not a plain path: ${FROM_VH}"
if $USE_VOTE_HISTORY; then
  [[ "$FROM_VH" =~ $RE_PATH ]] || die "No vote history file for ${STAKED_PK} on ${FROM_SOL}. Pass --no-vote-history to wait for finality instead"
fi

# --- the host that takes it ---
TO_CLIENT=""
if [[ "$(fact "$TO_FACTS" fd_active)" == "active" ]]; then TO_CLIENT="firedancer"
elif [[ "$(fact "$TO_FACTS" agave_active)" == "active" ]]; then TO_CLIENT="agave"
else die "No validator is running on ${TO_SOL}. The standby must be up and caught up before it can take the identity"
fi
BOTH_FD=false
if [[ "$TO_CLIENT" == "firedancer" && "$FROM_CLIENT" == "firedancer" ]]; then
  BOTH_FD=true
  [[ "$(fact "$FROM_FACTS" fd_wait)" == "yes" ]] \
    || die "Both hosts run Firedancer, and the one on ${FROM_SOL} has no 'wait' command to find a window with no leader slot (it came with 26.11). Upgrade it first"
  if ! $USE_VOTE_HISTORY; then
    [[ -n "$RPC_URL" ]] || die "--no-vote-history between two Firedancer hosts needs --rpc-url: neither has an RPC of its own to ask about finality"
    [[ "$(fact "$TO_FACTS" solana)" =~ $RE_PATH ]] || die "The solana command was not found on ${TO_SOL}, so finality cannot be asked about from there"
  fi
fi
TO_HOME="/home/${SOL_USER}"
[[ "$(fact "$TO_FACTS" staked)" == "$STAKED_PK" ]] || die "staked_identity.json on ${TO_SOL} is not the identity ${FROM_SOL} holds (${STAKED_PK}). Found: $(fact "$TO_FACTS" staked)"
if [[ "$TO_CLIENT" == "agave" ]]; then
  TO_BIN=$(fact "$TO_FACTS" agave_bin)
  TO_LEDGER=$(fact "$TO_FACTS" ledger)
  [[ "$TO_BIN" =~ $RE_PATH ]]    || die "Could not find the running validator binary on ${TO_SOL}"
  [[ "$TO_LEDGER" =~ $RE_PATH ]] || die "Could not read --ledger from validator.sh on ${TO_SOL}"
  TO_NOW=$(fact "$TO_FACTS" identity_now)
  TO_HEALTHY=false
  [[ "$(fact "$TO_FACTS" health)" == "ok" ]] && TO_HEALTHY=true
  TO_VH="${TO_LEDGER}/vote_history-${STAKED_PK}.bin"
  TO_IDENTITY_NOW="${TO_BIN} --ledger ${TO_LEDGER} contact-info"
  if $USE_VOTE_HISTORY; then
    TO_TAKE="${TO_BIN} --ledger ${TO_LEDGER} set-identity ${TO_HOME}/staked_identity.json"
  else
    TO_TAKE="${TO_BIN} --ledger ${TO_LEDGER} set-identity --do-not-require-vote-history ${TO_HOME}/staked_identity.json"
  fi
else
  TO_BIN=$(fact "$TO_FACTS" fd_bin)
  TO_FD_CONFIG=$(fact "$TO_FACTS" fd_config)
  TO_FD_BASE=$(fact "$TO_FACTS" fd_base)
  [[ "$TO_BIN" =~ $RE_PATH ]]       || die "Could not read the Firedancer binary from firedancer.service on ${TO_SOL}"
  [[ "$TO_FD_CONFIG" =~ $RE_PATH ]] || die "Could not read --config from firedancer.service on ${TO_SOL}"
  [[ "$TO_FD_BASE" =~ $RE_PATH ]]   || die "Could not read [paths] base from the Firedancer config on ${TO_SOL}"
  TO_NOW=$(fact "$TO_FACTS" fd_identity_now)
  TO_HEALTHY=false
  [[ "$(fact "$TO_FACTS" fd_caught_up)" == "1" ]] && TO_HEALTHY=true
  TO_VH="${TO_FD_BASE}/vote_history-${STAKED_PK}.bin"
  TO_IDENTITY_NOW="${TO_BIN} get-identity --config ${TO_FD_CONFIG}"
  if $USE_VOTE_HISTORY; then
    TO_TAKE="${TO_BIN} set-identity ${TO_HOME}/staked_identity.json --vote-history-file ${TO_VH} --config ${TO_FD_CONFIG}"
  else
    TO_TAKE="${TO_BIN} set-identity ${TO_HOME}/staked_identity.json --config ${TO_FD_CONFIG}"
  fi
fi
[[ "$TO_NOW" =~ $RE_PUBKEY ]] || die "Could not read the identity ${TO_SOL} is running (it did not answer — is it still starting?)"
[[ "$TO_NOW" != "$STAKED_PK" ]] || die "${TO_SOL} is already running the staked identity ${STAKED_PK}"
[[ "$TO_NOW" != "$FROM_UNSTAKED_PK" ]] || die "Both hosts have the same unstaked identity (${TO_NOW}). After the move they would both run it — give one of them a new unstaked_identity.json first"
$TO_HEALTHY || die "${TO_SOL} does not report itself healthy and caught up — it is not ready to take the identity"
# The running client's own setup says which account it votes for
if [[ "$FROM_CLIENT" == "firedancer" ]]; then FROM_VOTE=$(fact "$FROM_FACTS" fd_vote_account); else FROM_VOTE=$(fact "$FROM_FACTS" vote_account); fi
if [[ "$TO_CLIENT" == "firedancer" ]]; then TO_VOTE=$(fact "$TO_FACTS" fd_vote_account); else TO_VOTE=$(fact "$TO_FACTS" vote_account); fi
if [[ -n "$FROM_VOTE" && -n "$TO_VOTE" && "$FROM_VOTE" != "$TO_VOTE" ]]; then
  die "The hosts vote for different accounts: ${FROM_VOTE} on ${FROM_SOL}, ${TO_VOTE} on ${TO_SOL}"
fi
[[ -n "$FROM_VOTE" ]] || log_warn "No vote account found in the setup of ${FROM_SOL}: could not check that both vote for the same account"
[[ -n "$TO_VOTE" ]] || log_warn "No vote account found in the setup of ${TO_SOL}: could not check that both vote for the same account"

# A host that runs Agave is the one asked about the leader schedule and about
# slots. Between two Firedancer hosts, the one holding the identity is asked for
# the window with its own 'wait' (nothing stops, so its snapshot check is left
# out), and slots are asked of the RPC given with --rpc-url.
for rpc_port_of in "$FROM_FACTS" "$TO_FACTS"; do
  [[ "$(fact "$rpc_port_of" rpc_port)" =~ ^[0-9]{0,5}$ ]] || die "The RPC port read from a host's validator.sh is not a number"
done
WINDOW_ARGS="--min-idle-time ${MIN_IDLE_TIME} --max-delinquent-stake ${MAX_DELINQUENT_STAKE} --skip-new-snapshot-check"
if $BOTH_FD; then
  RPC_SIDE="to"
  WINDOW_WHERE="$FROM_SOL"
  WINDOW_CMD="${FROM_BIN} wait --min-idle-seconds $((MIN_IDLE_TIME * 60)) --max-delinquent-stake ${MAX_DELINQUENT_STAKE} --skip-snapshot-check --config ${FROM_FD_CONFIG}"
  RPC_SOLANA="$(fact "$TO_FACTS" solana) -u '${RPC_URL}'"
elif [[ "$FROM_CLIENT" == "agave" ]]; then
  RPC_SIDE="from"
  WINDOW_WHERE="$FROM_SOL"
  WINDOW_CMD="${FROM_BIN} --ledger ${FROM_LEDGER} wait-for-restart-window ${WINDOW_ARGS}"
  RPC_SOLANA="$(dirname "$FROM_BIN")/solana -u http://127.0.0.1:$(fact "$FROM_FACTS" rpc_port)"
else
  RPC_SIDE="to"
  WINDOW_WHERE="$TO_SOL"
  WINDOW_CMD="${TO_BIN} --ledger ${TO_LEDGER} wait-for-restart-window --identity ${STAKED_PK} ${WINDOW_ARGS}"
  RPC_SOLANA="$(dirname "$TO_BIN")/solana -u http://127.0.0.1:$(fact "$TO_FACTS" rpc_port)"
fi
rpc_ssh() { if [[ "$RPC_SIDE" == "from" ]]; then from_ssh "$@"; else to_ssh "$@"; fi; }

log_info "  Identity:      ${STAKED_PK}"
[[ -n "$TO_VOTE" ]] && log_info "  Vote account:  ${TO_VOTE}"
log_info "  From:          ${FROM_SOL}  (${FROM_CLIENT}, drops to ${FROM_UNSTAKED_PK})"
log_info "  To:            ${TO_SOL}  (${TO_CLIENT}, now running ${TO_NOW}, caught up)"
if $USE_VOTE_HISTORY; then
  log_info "  Vote history:  ${FROM_VH} -> ${TO_VH}"
else
  log_info "  Vote history:  not passed along — waits for finality instead"
fi

if $DRY_RUN; then
  log_info ""
  log_info "[DRY RUN] Nothing was changed. A real run would:"
  if $BOTH_FD; then
    log_info "[DRY RUN]   on ${ADMIN_USER}@${FROM_ADDR}, as root:  ${WINDOW_CMD}"
  else
    log_info "[DRY RUN]   on ${WINDOW_WHERE}:  ${WINDOW_CMD}"
  fi
  log_info "[DRY RUN]   on ${FROM_SOL}:  ${FROM_DROP}"
  log_info "[DRY RUN]   on ${FROM_SOL}:  ln -sfn unstaked_identity.json ${FROM_HOME}/identity.json"
  if $USE_VOTE_HISTORY; then
    log_info "[DRY RUN]   copy ${FROM_SOL}:${FROM_VH} to ${TO_SOL}:${TO_VH}, through this machine"
  else
    log_info "[DRY RUN]   wait until the slot the cluster is on when ${FROM_SOL} lets go is finalized"
  fi
  log_info "[DRY RUN]   on ${TO_SOL}:  ${TO_TAKE}"
  log_info "[DRY RUN]   on ${TO_SOL}:  ln -sfn staked_identity.json ${TO_HOME}/identity.json"
  exit 0
fi

from_drop() { from_ssh "$FROM_DROP" </dev/null; }
from_take_back() { from_ssh "$FROM_TAKE_BACK" </dev/null; }
to_identity_now() {
  # Agave prints "Identity: <pubkey>" among other lines; Firedancer prints the pubkey last
  to_ssh "$TO_IDENTITY_NOW" </dev/null 2>/dev/null \
    | awk '$1 == "Identity:" { print $2; found = 1; exit } { last = $1 } END { if (!found) print last }' || true
}

# 'firedancer wait' refuses to run without root. Settled before anything is
# asked or changed: how the admin user on --from reaches root.
if $BOTH_FD; then
  SSH_OPTS=("${FROM_OPTS[@]}")
  ADMIN_HOST="${ADMIN_USER}@${FROM_ADDR}"
  can_ssh "$ADMIN_HOST" || die "Cannot log in as ${ADMIN_HOST}, which is needed to run 'firedancer wait' as root. Pass --admin-user if the user that holds sudo has another name"
  ask_sudo_pass || die "No root access on ${FROM_ADDR} — nothing was changed"
  # Root is about to run ${FROM_BIN}, and that path is the validator user's
  # answer. It is run only when root's own reading of firedancer.service names
  # the same binary and config: the unit already runs them as root. Without
  # this, the validator user of a host that runs Agave could say it runs
  # Firedancer, name a file of its own, and have it run as root.
  UNIT_EXEC=$(admin_root_exec "systemctl cat firedancer" </dev/null 2>/dev/null | sed -n 's/^ExecStart=//p' | head -1 || true)
  if [[ "$UNIT_EXEC" != "${FROM_BIN} "* || " ${UNIT_EXEC} " != *" --config ${FROM_FD_CONFIG} "* ]]; then
    die "firedancer.service on ${FROM_ADDR}, read as root, does not run ${FROM_BIN} with ${FROM_FD_CONFIG} — not running that as root. Nothing was changed"
  fi
fi

if ! $ASSUME_YES; then
  echo ""
  read -r -p "Move ${STAKED_PK} from ${FROM_ADDR} to ${TO_ADDR}? Type yes to go ahead: " ANSWER || ANSWER=""
  [[ "$ANSWER" == "yes" ]] || die "Not confirmed — nothing was changed"
fi

# ---------------------------------------------------------------------------
# Step 2: a window with no leader slot
# ---------------------------------------------------------------------------
log_info "Step 2: Waiting for ${MIN_IDLE_TIME} minutes without a leader slot (asked of ${WINDOW_WHERE})"
if $BOTH_FD; then
  admin_root_exec "$WINDOW_CMD" </dev/null || die "No window was found — nothing was changed"
elif [[ "$WINDOW_WHERE" == "$FROM_SOL" ]]; then
  from_ssh "$WINDOW_CMD" </dev/null || die "No window was found — nothing was changed"
else
  to_ssh "$WINDOW_CMD" </dev/null || die "No window was found — nothing was changed"
fi

# ---------------------------------------------------------------------------
# Step 3: the old host lets go
# ---------------------------------------------------------------------------
log_info "Step 3: ${FROM_SOL} drops to its unstaked identity"
from_drop || die "${FROM_SOL} did not switch identity — nothing was changed. The staked identity is still there"
# From here on the staked identity runs nowhere until step 5 is done.

# give_back <what failed> — the standby did not take the identity: hand it back
# to the old host, unless the standby turns out to be running it after all.
give_back() {
  log_error "$1"
  local now
  now=$(to_identity_now)
  if [[ "$now" == "$STAKED_PK" ]]; then
    log_error "${TO_SOL} is running the staked identity all the same. ${FROM_SOL} was left on its unstaked one."
    log_error "Check it, and finish by hand: ${TO_SOL}: ln -sfn staked_identity.json ${TO_HOME}/identity.json"
    exit 1
  fi
  if [[ ! "$now" =~ $RE_PUBKEY ]]; then
    log_error "Could not read which identity ${TO_SOL} is running, so the staked one was NOT given back to ${FROM_SOL}."
    log_error "Find out first:   ${TO_IDENTITY_NOW}"
    log_error "If it is not ${STAKED_PK}, give it back on ${FROM_ADDR}:"
    log_error "  { ${FROM_TAKE_BACK}; } && ln -sfn staked_identity.json ${FROM_HOME}/identity.json"
    exit 1
  fi
  log_warn "${TO_SOL} still runs ${now}. Giving the staked identity back to ${FROM_SOL}"
  if from_take_back && from_ssh "ln -sfn staked_identity.json ${FROM_HOME}/identity.json" </dev/null; then
    log_error "The move did not happen. ${FROM_SOL} runs the staked identity again."
  else
    log_error "${FROM_SOL} did not take the staked identity back. NO HOST IS RUNNING IT. On ${FROM_ADDR}:"
    log_error "  { ${FROM_TAKE_BACK}; } && ln -sfn staked_identity.json ${FROM_HOME}/identity.json"
  fi
  exit 1
}

# A restart of the old host must not bring the staked identity back. If the
# link cannot be changed the move is undone, not carried on with: a host that
# still boots the staked key would run it beside the new one after its next restart.
FROM_LINKED=false
for _ in 1 2 3; do
  if from_ssh "ln -sfn unstaked_identity.json ${FROM_HOME}/identity.json" </dev/null; then FROM_LINKED=true; break; fi
  sleep "${EXCHANGE_RETRY_SECONDS:-3}"
done
$FROM_LINKED || give_back "Could not point ${FROM_HOME}/identity.json at the unstaked key on ${FROM_SOL}"

# ---------------------------------------------------------------------------
# Step 4: what the identity has voted on goes to the new host
# ---------------------------------------------------------------------------
if $USE_VOTE_HISTORY; then
  log_info "Step 4: Passing the vote history to ${TO_SOL}"
  # Written beside its final name and moved into place, so the validator never reads half a file
  if ! from_ssh "$FROM_VH_READ" </dev/null | to_ssh "cat > ${TO_VH}.exchange && test -s ${TO_VH}.exchange && mv ${TO_VH}.exchange ${TO_VH}"; then
    give_back "The vote history file did not reach ${TO_SOL}"
  fi
else
  log_info "Step 4: Waiting for finality instead of passing the vote history"
  # Everything the old host voted on is at or before the slot the cluster is on
  # now. Once that slot is finalized, nothing the standby votes on can conflict.
  MARK=$(rpc_ssh "${RPC_SOLANA} slot --commitment processed" </dev/null 2>/dev/null || true)
  [[ "$MARK" =~ ^[0-9]+$ ]] || give_back "Could not read the current slot"
  FINAL=0
  for _ in $(seq 1 60); do
    FINAL=$(rpc_ssh "${RPC_SOLANA} slot --commitment finalized" </dev/null 2>/dev/null || true)
    [[ "$FINAL" =~ ^[0-9]+$ ]] || FINAL=0
    (( FINAL >= MARK )) && break
    sleep 2
  done
  (( FINAL >= MARK )) || give_back "Slot ${MARK} was not finalized within two minutes"
  log_info "  slot ${MARK} is finalized"
fi

# ---------------------------------------------------------------------------
# Step 5: the new host takes the identity
# ---------------------------------------------------------------------------
log_info "Step 5: ${TO_SOL} takes the staked identity"
to_ssh "$TO_TAKE" </dev/null || give_back "${TO_SOL} refused the identity"
to_ssh "ln -sfn staked_identity.json ${TO_HOME}/identity.json" </dev/null \
  || log_warn "Could not point ${TO_HOME}/identity.json at the staked key on ${TO_SOL} — do it by hand, or a restart there drops the staked identity"

# ---------------------------------------------------------------------------
# Step 6: check
# ---------------------------------------------------------------------------
NOW=$(to_identity_now)
if [[ "$NOW" != "$STAKED_PK" ]]; then
  log_error "${TO_SOL} reports identity ${NOW:-unknown} after the switch, not ${STAKED_PK}. Check it: ${TO_IDENTITY_NOW}"
  exit 1
fi
log_info "============================================"
log_info "${STAKED_PK} now runs on ${TO_ADDR}"
log_info "============================================"
log_info "  ${FROM_ADDR} is still running, on its unstaked identity ${FROM_UNSTAKED_PK}."
log_info "  Watch the votes land:  solana validators | grep ${STAKED_PK}"
log_info "  A watchtower that names a host (perch's [[hosts]] entry) still points at ${FROM_ADDR}."
