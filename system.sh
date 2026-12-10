#!/usr/bin/env bash
#
#  ███████╗██╗   ██╗███████╗████████╗███████╗███╗   ███╗
#  ██╔════╝╚██╗ ██╔╝██╔════╝╚══██╔══╝██╔════╝████╗ ████║
#  ███████╗ ╚████╔╝ ███████╗   ██║   █████╗  ██╔████╔██║
#  ╚════██║  ╚██╔╝  ╚════██║   ██║   ██╔══╝  ██║╚██╔╝██║
#  ███████║   ██║   ███████║   ██║   ███████╗██║ ╚═╝ ██║
#  ╚══════╝   ╚═╝   ╚══════╝   ╚═╝   ╚══════╝╚═╝     ╚═╝
#
# Look at a validator host, say what runs there, and move it to any of the
# clients these scripts know: Jito, plain Agave, the Hexis Agave client,
# Firedancer with the Hexis Concorde, or vanilla Firedancer. Each move is
# handed to the script that owns it:
#
#   arise.sh    a server with no validator yet; Jito and plain Agave builds
#   ascend.sh   install or upgrade the Hexis Agave client
#   reawaken.sh   move to Firedancer, upgrade it, change which Firedancer, or go back
#   exchange.sh   move the staked identity from one running host to another
#
#   system.sh --host <ip> --ssh-key <key>             what is there, what you can do
#   system.sh <goal> --host <ip> --ssh-key <key>      run the step that gets you there
#   system.sh exchange --from <host> --to <host>      move the staked identity between two hosts
#
# Without a goal nothing is run and nothing on the host is changed. With one,
# the command is shown and handed to the script that owns it, which asks before
# it stops or starts a validator.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for lib in hexis.sh firedancer.sh remote.sh; do
  if [[ ! -f "${ROOT}/lib/${lib}" ]]; then
    echo "Missing ${ROOT}/lib/${lib} — run this from a checkout, not as a lone copied file" >&2
    exit 1
  fi
done
# shellcheck source=lib/hexis.sh
source "${ROOT}/lib/hexis.sh"
# shellcheck source=lib/firedancer.sh
source "${ROOT}/lib/firedancer.sh"
# shellcheck source=lib/remote.sh
source "${ROOT}/lib/remote.sh"

AGAVE_ASSET="agave-validator-linux-amd64"
FD_ASSET_GENERIC="firedancer-linux-amd64"

GOAL=""
SSH_HOST=""
SSH_KEY=""
SOL_USER="sol"
ADMIN_USER="monarch"
ADMIN_USER_SET=false         # true when --admin-user was given: then it is not second-guessed
AGAVE_SERVICE="sol"
TAG=""
PRINT_ONLY=false
HOST_KEY_FP=""
PASS=()

usage() {
  cat <<EOF
Usage: $0 [goal] --host <ip-or-hostname> --ssh-key <path> [OPTIONS] [-- <args for the script>]
       $0 [goal] --host <alias in your SSH config>        (address and key come from the config)
       $0 exchange --from <host> --to <host> [OPTIONS]    (two hosts; see below)

Without a goal: report what runs on the host and what can be done from there. At a
terminal it then asks which of those to do, and runs it. This is the only script you need
to run: it hands each step to the script that owns it.

A new server, with no validator yet, is set up by the goal for its client (jito, agave or
firedancer), with your keys and choices after '--'; they go to arise.sh:
  ./system.sh jito --host <ip> --ssh-key <path> -- --identity <staked_identity.json> \\
      --vote-account <pubkey> --network mainnet --jito-region frankfurt --bam

Goals — each names the client the host should end up running:
  upgrade      A newer release of the client the host runs today
  jito         Onto Jito
  agave        Onto plain Agave
  hexis        Onto the Hexis Agave client
  firedancer   Onto Firedancer with the Hexis Concorde
  vanilla      Onto vanilla Firedancer, from a binary you built for the host

Between two hosts:
  exchange     Move the staked identity from the host that is voting (--from) to a
               standby that is running and caught up (--to). Neither restarts, and
               neither host needs a key for the other. Everything after 'exchange'
               goes to exchange.sh: '$0 exchange --help' lists its options

From an Agave-family client to either Firedancer is two steps: the goal stages it,
and once it is staged the same goal cuts over. Between the two Firedancers, and
back from Firedancer to the client it ran before, is one step.

Jito and plain Agave are built on the host by arise.sh, which rewrites validator.sh
from its flags. It is run from here with the flags it recorded on the host on its
last run, and asks for your staked identity file. On a host where it has recorded
nothing, the flags are read back from validator.sh, and it is run only at a
terminal, after you have seen the command.

Options:
  --host-key-fingerprint <fp>
                       SHA256:... fingerprint of the server's SSH host key. The host
                       must have that key or nothing connects
  --tag <tag>          Release to use instead of the newest
  --user <name>        Validator user (default: ${SOL_USER})
  --admin-user <name>  Admin user that holds sudo (default: ${ADMIN_USER})
  --agave-service <n>  Agave systemd unit (default: ${AGAVE_SERVICE})
  --print              Show the command for the goal, do not run it. Without a goal:
                       show, under each move, the command it runs
  -h, --help           Show this help

Everything after '--' goes to the script that is run, e.g. '-- --dry-run' or '-- --now'.
EOF
  exit "${1:-1}"
}

# Two hosts, not one: exchange.sh reads both itself
if [[ "${1:-}" == "exchange" ]]; then
  shift
  EXCHANGE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/exchange.sh"
  [[ -x "$EXCHANGE" ]] || { log_error "Missing $EXCHANGE — run this from a checkout"; exit 1; }
  exec "$EXCHANGE" "$@"
fi

case "${1:-}" in
  upgrade|hexis|firedancer|vanilla|jito|agave) GOAL="$1"; shift ;;
esac

while [[ $# -gt 0 ]]; do
  case $1 in
    --host)          need_arg "$@"; SSH_HOST="$2"; shift 2 ;;
    --ssh-key)       need_arg "$@"; SSH_KEY="$2"; shift 2 ;;
    --host-key-fingerprint) need_arg "$@"; HOST_KEY_FP="$2"; shift 2 ;;
    --user)          need_arg "$@"; SOL_USER="$2"; shift 2 ;;
    --admin-user)    need_arg "$@"; ADMIN_USER="$2"; ADMIN_USER_SET=true; shift 2 ;;
    --agave-service) need_arg "$@"; AGAVE_SERVICE="$2"; shift 2 ;;
    --tag)           need_arg "$@"; TAG="$2"; shift 2 ;;
    --print)         PRINT_ONLY=true; shift ;;
    --)              shift; PASS=("$@"); break ;;
    -h|--help)       usage 0 ;;
    *) log_error "Unknown option or goal: $1"; usage ;;
  esac
done

[[ -z "$SSH_HOST" ]] && { log_error "--host is required";    usage; }
resolve_host_alias
[[ -z "$SSH_KEY"  ]] && { log_error "--ssh-key is required (or --host <an alias in your SSH config that has an IdentityFile>)"; usage; }
[[ ! -f "$SSH_KEY" ]] && { log_error "SSH key not found: $SSH_KEY"; exit 1; }

SSH_HOST="${SSH_HOST##*@}"
# These go into commands run on the host and into the command this script
# hands over to, so each is checked before it is used anywhere.
[[ "$SSH_HOST" =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] || { log_error "--host is not a hostname or IP: $SSH_HOST"; exit 1; }
for name_check in "--user|$SOL_USER" "--admin-user|$ADMIN_USER" "--agave-service|$AGAVE_SERVICE"; do
  [[ "${name_check#*|}" =~ ^[A-Za-z_][A-Za-z0-9_.@-]{0,63}$ ]] || { log_error "${name_check%%|*} is not a valid name: ${name_check#*|}"; exit 1; }
done
[[ -z "$TAG" || "$TAG" =~ $RE_RELEASE_TAG ]] || { log_error "--tag is not a valid release tag: $TAG"; exit 1; }
SOL_HOST="${SOL_USER}@${SSH_HOST}"
VALIDATOR_SH="/home/${SOL_USER}/validator.sh"
FD_DIR="/home/${SOL_USER}/firedancer"
# With a fingerprint the host key is settled before the first connection. The
# script handed over to then finds it in known_hosts.
HOST_KEY_CHECK="accept-new"
if [[ -n "$HOST_KEY_FP" ]]; then
  pin_host_key "$SSH_HOST" "$HOST_KEY_FP" || exit 1
  HOST_KEY_CHECK="yes"
fi
# Key login only, as in lib/remote.sh: a failed key never falls back to a
# password prompt.
SSH_OPTS=(
  -o "StrictHostKeyChecking=${HOST_KEY_CHECK}"
  -o ConnectTimeout=10
  -o IdentitiesOnly=yes
  -o BatchMode=yes
  -o PasswordAuthentication=no
  -o KbdInteractiveAuthentication=no
  -i "$SSH_KEY"
)
[[ -n "${KNOWN_HOSTS_FILE:-}" ]] && SSH_OPTS+=(-o "UserKnownHostsFile=${KNOWN_HOSTS_FILE}")
# Builds the arguments every printed command carries. Called again when the
# admin user turns out to be someone other than the default.
set_host_args() {
  # %q: the key path is the one value here that is not pattern-checked, and
  # the command built from this is handed to eval at the end.
  # A host given as an SSH config alias is printed as that alias, and without
  # the key when the config supplied it: the script handed over to reads the
  # same config. The alias matched RE_HOST_ALIAS, so it is safe in the command.
  if [[ -n "$HOST_ALIAS" ]]; then
    HOST_ARGS="--host ${HOST_ALIAS}"
    $KEY_FROM_CONFIG || HOST_ARGS+=" --ssh-key $(printf '%q' "$SSH_KEY")"
  else
    HOST_ARGS="--host ${SSH_HOST} --ssh-key $(printf '%q' "$SSH_KEY")"
  fi
  [[ "$SOL_USER" != "sol" ]] && HOST_ARGS+=" --user ${SOL_USER}"
  [[ "$ADMIN_USER" != "monarch" ]] && HOST_ARGS+=" --admin-user ${ADMIN_USER}"
  # arise.sh takes the same, apart from --user: it only knows the user 'sol'
  ARISE_HOST_ARGS="${HOST_ARGS/ --user ${SOL_USER}/}"
  # The same, for this script: it also needs to know a unit that is not the default
  SYSTEM_ARGS="$HOST_ARGS"
  [[ "$AGAVE_SERVICE" != "sol" ]] && SYSTEM_ARGS+=" --agave-service ${AGAVE_SERVICE}"
  return 0
}
set_host_args

probe() { ssh -n "${SSH_OPTS[@]}" "$SOL_HOST" "$@" 2>/dev/null || true; }
fact() { sed -n "s/^$1=//p" <<<"$FACTS" | head -1; }

# ---------------------------------------------------------------------------
# What is on the host
# ---------------------------------------------------------------------------
STATE=""
SOURCE=""
HEXIS_DIR=""
VSH=""
if [[ "$(probe "echo ok")" != *ok* ]]; then
  STATE="unreachable"
else
  VSH=$(probe "cat ${VALIDATOR_SH}")
  [[ -z "$VSH" ]] && STATE="fresh"
fi

# The flags arise.sh recorded on its last run here. The validator user can
# write that file, so only lines that are a plain flag and value are taken,
# and they are printed, never run.
ARISE_RECORDED=""
ARISE_RECORDED_ON=""
if [[ -z "$STATE" ]]; then
  ARISE_FLAGS=$(probe "head -n 100 /home/${SOL_USER}/${ARISE_FLAGS_NAME}")
  ARISE_RECORDED=$(arise_flags_command "$ARISE_FLAGS")
  ARISE_RECORDED_ON=$(arise_flags_date "$ARISE_FLAGS")
  set_host_args
fi

# A Firedancer that is running from somewhere other than ${FD_DIR}: one these
# scripts did not install, e.g. an upstream build taking Jito bundles. Found by
# its process, since it has no validator.sh and may have any unit name.
OTHER_FD=""
OTHER_FD_KIND=""
if [[ "$STATE" != "unreachable" ]]; then
  OTHER_FD=$(probe ": other-firedancer
ps -eo args 2>/dev/null | awk '\$1 ~ /(^|\\/)(firedancer|fdctl)\$/ && \$2 == \"run\" { for (i = 3; i < NF; i++) if (\$i == \"--config\") { print \$(i + 1); exit } }'")
  if [[ -n "$OTHER_FD" && ! "$OTHER_FD" =~ ^/[A-Za-z0-9._/+-]+$ ]]; then
    # The path is read from a process's command line, which any user on the
    # host can write. One that is not a plain path is reported, never used.
    OTHER_FD="(a config path with unusual characters)"
    OTHER_FD_KIND="plain"
    STATE="other-firedancer"
  elif [[ -n "$OTHER_FD" && "$OTHER_FD" != "${FD_DIR}/config.toml" ]]; then
    OTHER_FD_KIND=$(probe ": other-firedancer-kind
if grep -q '^\[arb\]' '${OTHER_FD}' 2>/dev/null; then echo hexis
elif awk '/^[[:space:]]*\[/ { t = \$0 } t ~ /tiles\.bundle/ && /^[[:space:]]*enabled[[:space:]]*=[[:space:]]*true/ { f = 1 } END { exit !f }' '${OTHER_FD}' 2>/dev/null; then echo jito
else echo plain; fi")
    STATE="other-firedancer"
  else
    OTHER_FD=""
  fi
fi

# Paths and names read from validator.sh go into commands run on the host, so
# each is checked first; one that is not plain is not used.
RE_HOST_PATH='^/[A-Za-z0-9._/+-]+$'
RE_PUBKEY='^[1-9A-HJ-NP-Za-km-z]{32,44}$'
vsh_path() { local v; v=$(fd_vsh_flag "$VSH" "$1"); [[ "$v" =~ $RE_HOST_PATH ]] && printf '%s' "$v"; return 0; }
LEDGER_PATH=$(vsh_path "--ledger")
ACCOUNTS_PATH=$(vsh_path "--accounts")
IDENTITY_PATH=$(vsh_path "--identity")
RPC_PORT=$(fd_vsh_flag "$VSH" "--rpc-port")
[[ "$RPC_PORT" =~ ^[0-9]{1,5}$ ]] || RPC_PORT="8899"

FACTS=""
CLUSTER_GENESIS=$(fd_vsh_flag "$VSH" "--expected-genesis-hash")
NOT_MAINNET=false
[[ -n "$CLUSTER_GENESIS" && "$CLUSTER_GENESIS" != "$MAINNET_GENESIS_HASH" ]] && NOT_MAINNET=true
# The cluster as arise.sh's --network names it, when the genesis hash is one of its two
HOST_NETWORK=""
case "$CLUSTER_GENESIS" in
  "$MAINNET_GENESIS_HASH") HOST_NETWORK="mainnet" ;;
  "$TESTNET_GENESIS_HASH") HOST_NETWORK="testnet" ;;
esac

if [[ -z "$STATE" ]]; then
  SOURCE=$(fd_detect_source "$VSH")
  [[ "$SOURCE" == "hexis" ]] && HEXIS_DIR=$(dirname "$(fd_vsh_flag "$VSH" "--arb-config")")
  FACTS=$(probe ": system-facts
echo \"agave_active=\$(systemctl is-active ${AGAVE_SERVICE} 2>/dev/null)\"
echo \"fd_active=\$(systemctl is-active firedancer 2>/dev/null)\"
echo \"fd_enabled=\$(systemctl is-enabled firedancer 2>/dev/null)\"
echo \"fd_release=\$(readlink ${FD_DIR}/firedancer 2>/dev/null | sed -e 's|^releases/||' -e 's|/firedancer\$||')\"
echo \"fd_config=\$(test -f ${FD_DIR}/config.toml && echo yes || echo no)\"
echo \"fd_arb=\$(if [ ! -r ${FD_DIR}/config.toml ]; then echo unknown; elif grep -q '^\[arb\]' ${FD_DIR}/config.toml; then echo yes; else echo no; fi)\"
echo \"fd_signer=\$(test -e ${FD_DIR}/arb-signer.json && echo yes || echo no)\"
echo \"fd_previous=\$(cat ${FD_DIR}/.previous-release 2>/dev/null)\"
echo \"jag_snap=\$(ss -lnt 2>/dev/null | grep -q ':18899 ' && echo up || echo down)\"
echo \"perch_local=\$($(perch_local_rpc_dead_cmd "$SOL_USER"))\"
echo \"chk_root_owner=\$(stat -c %U / 2>/dev/null)\"
echo \"chk_groups=\$(id -nG 2>/dev/null)\"
echo \"chk_sudo=\$(sudo -k -n true 2>/dev/null && echo nopass || echo no)\"
echo \"chk_ufw=\$(grep -qs '^ENABLED=yes' /etc/ufw/ufw.conf && echo active || echo inactive)\"
echo \"chk_keys=\$(find /home/${SOL_USER} -maxdepth 1 -type f -name '*.json' -perm /077 2>/dev/null | tr '\\n' ' ')\"
echo \"agave_version=\$(exe=\$(readlink /proc/\$(systemctl show -p MainPID --value ${AGAVE_SERVICE} 2>/dev/null)/exe 2>/dev/null); [ -x \"\$exe\" ] && \"\$exe\" --version 2>/dev/null | head -1)\"
echo \"agave_since=\$(t=\$(systemctl show -p ActiveEnterTimestamp --value ${AGAVE_SERVICE} 2>/dev/null); [ -n \"\$t\" ] && echo \$(( \$(date +%s) - \$(date -d \"\$t\" +%s) )))\"
echo \"fd_since=\$(t=\$(systemctl show -p ActiveEnterTimestamp --value firedancer 2>/dev/null); [ -n \"\$t\" ] && echo \$(( \$(date +%s) - \$(date -d \"\$t\" +%s) )))\"
echo \"disk_ledger=\$(df -Ph ${LEDGER_PATH:-/nonexistent} 2>/dev/null | awk 'NR==2 { print \$5 \" \" \$4 }')\"
echo \"disk_accounts=\$(df -Ph ${ACCOUNTS_PATH:-/nonexistent} 2>/dev/null | awk 'NR==2 { print \$5 \" \" \$4 }')\"
echo \"disk_root=\$(df -Ph / 2>/dev/null | awk 'NR==2 { print \$5 \" \" \$4 }')\"
echo \"clock_synced=\$(timedatectl show -p NTPSynchronized --value 2>/dev/null)\"
echo \"reboot_required=\$(test -f /var/run/reboot-required && echo yes || echo no)\"
echo \"perch_active=\$(systemctl is-active perch 2>/dev/null)\"
echo \"agave_release=\$(readlink ${HEXIS_DIR:-/nonexistent}/agave-validator 2>/dev/null | sed -e 's|^releases/||' -e 's|/agave-validator\$||')\"")
  if [[ "$(fact fd_enabled)" == "enabled" ]]; then
    STATE="firedancer"
  else
    STATE="$SOURCE"
  fi
fi

# ---------------------------------------------------------------------------
# How the validator is doing, asked of its own RPC on the host. Read-only, and
# everything read back is checked before it is shown.
# ---------------------------------------------------------------------------
HEALTH=""
ID_TARGET=""
ID_PUBKEY=""
VOTE_PUBKEY=""
if [[ -n "$FACTS" ]]; then
  VOTE_ARG=$(fd_vsh_flag "$VSH" "--vote-account")
  VOTE_FILE=""
  if [[ "$VOTE_ARG" =~ $RE_PUBKEY ]]; then VOTE_PUBKEY="$VOTE_ARG"
  elif [[ "$VOTE_ARG" =~ $RE_HOST_PATH ]]; then VOTE_FILE="$VOTE_ARG"; fi
  if [[ -n "$IDENTITY_PATH" ]]; then
    # shellcheck disable=SC2086
    KEY_INFO=$(probe "$(fd_key_info_cmd "$IDENTITY_PATH" $VOTE_FILE)")
    ID_TARGET=$(grep -m1 -F "${IDENTITY_PATH}|" <<<"$KEY_INFO" | cut -d'|' -f2 || true)
    ID_PUBKEY=$(grep -m1 -F "${IDENTITY_PATH}|" <<<"$KEY_INFO" | cut -d'|' -f3 || true)
    [[ -n "$VOTE_FILE" ]] && VOTE_PUBKEY=$(grep -m1 -F "${VOTE_FILE}|" <<<"$KEY_INFO" | cut -d'|' -f3 || true)
    [[ "$ID_TARGET" =~ $RE_HOST_PATH ]] || ID_TARGET=""
    [[ "$ID_PUBKEY" =~ $RE_PUBKEY ]] || ID_PUBKEY=""
    [[ "$VOTE_PUBKEY" =~ $RE_PUBKEY ]] || VOTE_PUBKEY=""
  fi
  HEALTH=$(probe "$(host_health_cmd "$RPC_PORT" "$ID_PUBKEY" "$VOTE_PUBKEY")")
  set_host_args
fi
# The version the running Agave-family validator reports of itself: asked of
# the binary the unit's process is executing, so it is what runs, not what is
# installed. Empty when the unit is not running or the answer is not a version.
AGAVE_VERSION=""
RE_VERSION_LINE='^[a-z-]+ ([0-9]+\.[0-9]+\.[0-9]+)( |$)'
[[ "$(fact agave_version)" =~ $RE_VERSION_LINE ]] && AGAVE_VERSION="${BASH_REMATCH[1]}"
# health <key> — a number or a plain word from the health answer, or nothing
health() { local v; v=$(sed -n "s/^$1=//p" <<<"$HEALTH" | head -1); [[ "$v" =~ ^[a-z0-9]{1,20}$ ]] && printf '%s' "$v"; return 0; }
# num_fact <key> — a fact that must be a number, or nothing
num_fact() { local v; v=$(fact "$1"); [[ "$v" =~ ^[0-9]{1,12}$ ]] && printf '%s' "$v"; return 0; }
human_secs() {
  local s="$1"
  if (( s >= 86400 )); then echo "$((s / 86400))d $((s % 86400 / 3600))h"
  elif (( s >= 3600 )); then echo "$((s / 3600))h $((s % 3600 / 60))m"
  elif (( s >= 60 )); then echo "$((s / 60))m"
  else echo "${s}s"; fi
}
# disk_line <label> <fact> — "label 61% used, 1.2T free", or nothing
disk_line() {
  local v; v=$(fact "$2")
  [[ "$v" =~ ^([0-9]{1,3})%\ ([0-9.]+[KMGTP]?)$ ]] || return 0
  printf '%s %s%% used, %s free' "$1" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

report_health() {
  local line since unit_since pair part lag stake
  if [[ -n "$IDENTITY_PATH" && ( -n "$ID_PUBKEY" || -n "$ID_TARGET" ) ]]; then
    line="$IDENTITY_PATH"
    [[ -n "$ID_TARGET" && "$ID_TARGET" != "$IDENTITY_PATH" ]] && line+=" -> ${ID_TARGET}"
    echo "  Identity:        ${line}${ID_PUBKEY:+  ${ID_PUBKEY}}"
    case "$(health vote_here)" in
      yes) echo "                   the vote account votes through this identity: this is the voting node" ;;
      no)  echo "                   the vote account votes through another identity: this host is not the voting node" ;;
    esac
  fi
  unit_since=$(num_fact agave_since)
  [[ "$STATE" == "firedancer" ]] && unit_since=$(num_fact fd_since)
  since=""
  [[ -n "$unit_since" ]] && since=", running for $(human_secs "$unit_since")"
  case "$(health rpc)" in
    up)
      case "$(health behind)" in
        0)       echo "  Sync:            caught up${since}" ;;
        unknown) echo "  Sync:            not healthy yet — the node does not say how far behind it is${since}" ;;
        "")      ;;
        *)       echo "  Sync:            $(health behind) slots behind${since}" ;;
      esac ;;
    down)
      if [[ "$STATE" == "firedancer" ]]; then
        echo "  Sync:            not read — nothing answers on 127.0.0.1:${RPC_PORT} (Firedancer runs without an RPC unless staged with --enable-rpc)${since}"
      else
        echo "  Sync:            not read — the RPC on 127.0.0.1:${RPC_PORT} does not answer (not running, or still starting)${since}"
      fi ;;
  esac
  lag=$(health vote_lag); [[ -n "$lag" ]] && lag=", last vote ${lag} slots back"
  stake=$(health stake_sol); [[ -n "$stake" ]] && stake=", ${stake} SOL active stake"
  case "$(health vote)" in
    current)    echo "  Vote account:    voting${VOTE_PUBKEY:+ (${VOTE_PUBKEY})}${lag}${stake}" ;;
    delinquent) echo "  Vote account:    DELINQUENT${VOTE_PUBKEY:+ (${VOTE_PUBKEY})}${lag}, as this node sees it" ;;
    absent)     echo "  Vote account:    ${VOTE_PUBKEY} is not among the vote accounts this node knows" ;;
  esac
  if [[ -n "$(health leader_total)" ]]; then
    if [[ -n "$(health leader_in)" ]]; then
      line="next in about $(human_secs $(( $(health leader_in) * 2 / 5 ))); $(health leader_left) left of $(health leader_total) this epoch"
    elif [[ "$(health leader_total)" == "0" ]]; then
      line="none this epoch for this identity"
    else
      line="none left this epoch ($(health leader_total) done)"
    fi
    [[ -n "$(health epoch)" ]] && line+="   (epoch $(health epoch), $(health epoch_pct)% through)"
    echo "  Leader slots:    ${line}"
  fi
  return 0
}

# report_machine — the disks and the machine itself
report_machine() {
  local line pair part
  line=""
  for pair in "ledger|disk_ledger" "accounts|disk_accounts" "/|disk_root"; do
    part=$(disk_line "${pair%%|*}" "${pair#*|}")
    [[ -n "$part" ]] && line+="${line:+   }${part}"
  done
  [[ -n "$line" ]] && echo "  Disks:           ${line}"
  line=""
  case "$(fact clock_synced)" in
    yes) line="clock synchronised" ;;
    no)  line="clock NOT synchronised" ;;
  esac
  [[ "$(fact reboot_required)" == "yes" ]] && line+="${line:+, }a reboot is pending (package updates)"
  case "$(fact perch_active)" in
    active) line+="${line:+, }perch is watching" ;;
    "")     ;;
    *)      line+="${line:+, }perch is not running" ;;
  esac
  [[ -n "$line" ]] && echo "  Machine:         ${line}"
  return 0
}

# ---------------------------------------------------------------------------
# Who holds sudo here
#
# The scripts this one hands over to do their root work through the admin user.
# A host set up before that user existed has no such login. When the default
# does not take this key, the host's other login accounts are tried with it, and
# the first that gets in and holds sudo goes into the commands printed below.
# An --admin-user given on the command line is taken as is.
# ---------------------------------------------------------------------------
admin_login() { ssh -n "${SSH_OPTS[@]}" "$1@${SSH_HOST}" "$2" 2>/dev/null; }

ADMIN_NOTE=""
ADMIN_MISSING=false
if [[ -n "$FACTS" ]] && ! $ADMIN_USER_SET && ! admin_login "$ADMIN_USER" true; then
  ADMIN_FOUND=""
  ADMIN_SUDO=""
  for candidate in $(probe ": admin-candidates
awk -F: -v me='${SOL_USER}' '\$3 >= 1000 && \$3 < 60000 && \$1 != me && \$7 !~ /(nologin|false)\$/ { print \$1 }' /etc/passwd | head -4"); do
    [[ "$candidate" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || continue
    ADMIN_SUDO=$(admin_login "$candidate" ": admin-sudo
if sudo -k -n true 2>/dev/null; then echo nopass; elif id -nG | tr ' ' '\n' | grep -qxE 'sudo|admin|wheel'; then echo pass; fi" || true)
    if [[ "$ADMIN_SUDO" == "nopass" || "$ADMIN_SUDO" == "pass" ]]; then ADMIN_FOUND="$candidate"; break; fi
  done
  if [[ -n "$ADMIN_FOUND" ]]; then
    ADMIN_NOTE="${ADMIN_FOUND}, with $([[ "$ADMIN_SUDO" == "nopass" ]] && echo "passwordless sudo" || echo "sudo by password") — there is no '${ADMIN_USER}' login for this key"
    ADMIN_USER="$ADMIN_FOUND"
    set_host_args
  else
    ADMIN_MISSING=true
  fi
fi

# ---------------------------------------------------------------------------
# Host checks: things about the machine itself that are wrong whatever client
# runs on it. Read as the validator user, changed by nobody. A value that could
# not be read is not reported on.
# ---------------------------------------------------------------------------
HOST_FINDINGS=()
HOST_CHECKED=false
[[ -n "$(fact chk_root_owner)$(fact chk_groups)$(fact chk_ufw)" ]] && HOST_CHECKED=true
ADMIN_SSH="ssh -o IdentitiesOnly=yes -i ${SSH_KEY} ${ADMIN_USER}@${SSH_HOST}"
if [[ -n "$(fact chk_root_owner)" && "$(fact chk_root_owner)" != "root" ]]; then
  HOST_FINDINGS+=("/ is owned by $(fact chk_root_owner), not root: its owner can swap out /etc or /usr and become root|${ADMIN_SSH} 'sudo chown root:root /'")
fi
if grep -qw docker <<<"$(fact chk_groups)"; then
  HOST_FINDINGS+=("${SOL_USER} is in the docker group, which is root in all but name|${ADMIN_SSH} 'sudo gpasswd -d ${SOL_USER} docker'   (jag-snap is then managed through sudo)")
fi
if [[ "$(fact chk_sudo)" == "nopass" ]] || grep -qwE 'sudo|admin|wheel' <<<"$(fact chk_groups)"; then
  HOST_FINDINGS+=("${SOL_USER}, the user the validator runs as, holds sudo|run arise.sh once with --root-user ${SOL_USER}: it moves sudo to a separate admin user")
fi
if [[ "$(fact chk_ufw)" == "inactive" ]]; then
  HOST_FINDINGS+=("the firewall (ufw) is not enabled|arise.sh sets it up; or by hand: ${ADMIN_SSH} 'sudo ufw status'")
fi
if [[ -n "$(fact chk_keys | tr -d ' ')" ]]; then
  HOST_FINDINGS+=("readable by other users: $(fact chk_keys | sed 's/ *$//')|ssh -o IdentitiesOnly=yes -i ${SSH_KEY} ${SOL_HOST} 'chmod 600 $(fact chk_keys | sed 's/ *$//')'")
fi

report_host() {
  [[ -n "$ADMIN_NOTE" ]] && echo "  Admin user:      ${ADMIN_NOTE}"
  if $ADMIN_MISSING; then
    echo "  Admin user:      none found — '${ADMIN_USER}' does not take this key and no other login with sudo does."
    echo "                   The commands below need one: pass --admin-user <name>, or run arise.sh"
    echo "                   with --root-user <a user that has sudo> to create '${ADMIN_USER}'."
  fi
  if [[ ${#HOST_FINDINGS[@]} -gt 0 ]]; then
    echo "  Host checks:"
    local finding
    for finding in "${HOST_FINDINGS[@]}"; do
      echo "    !  ${finding%%|*}"
      echo "       fix: ${finding#*|}"
    done
  elif $HOST_CHECKED; then
    echo "  Host checks:     nothing found (owner of /, ${SOL_USER}'s privileges, firewall, key file modes)"
  fi
  return 0
}

# The Firedancer in ${FD_DIR}: the Hexis Concorde, or a vanilla build the
# operator made, told apart by whether its config has an [arb] table.
FD_IS_VANILLA=false
[[ "$(fact fd_config)" == "yes" && "$(fact fd_arb)" == "no" ]] && FD_IS_VANILLA=true
$FD_IS_VANILLA && FD_FLAVOR_LABEL="$FD_VANILLA_LABEL"

case "$SOURCE" in
  hexis) SOURCE_LABEL="Hexis Agave" ;;
  jito)  SOURCE_LABEL="Jito" ;;
  *)     SOURCE_LABEL="plain Agave" ;;
esac

# ---------------------------------------------------------------------------
# Newest releases
# ---------------------------------------------------------------------------
NEW_AGAVE=""
NEW_FD=""
if [[ -n "$TAG" ]]; then
  NEW_AGAVE="$TAG"
  NEW_FD="$TAG"
elif command -v gh &>/dev/null && gh auth status &>/dev/null; then
  RELEASES=$(hexis_release_lines 2>/dev/null || true)
  NEW_AGAVE=$(hexis_latest_tag "$RELEASES" "$AGAVE_ASSET" || true)
  NEW_FD=$(hexis_latest_tag "$RELEASES" "$FD_ASSET_GENERIC" || true)
  # A tag name is whatever the publisher typed, and it ends up in the command
  # run below. One that is not a plain tag is treated as not found.
  for tag_var in NEW_AGAVE NEW_FD; do
    if [[ -n "${!tag_var}" && ! "${!tag_var}" =~ $RE_RELEASE_TAG ]]; then
      log_warn "Ignoring a release whose tag has unexpected characters — pass --tag to choose one"
      printf -v "$tag_var" '%s' ""
    fi
  done
fi

# ---------------------------------------------------------------------------
# Routing: goal -> the one command that moves this host towards it
# ---------------------------------------------------------------------------
# Sets CMD (empty when there is nothing to run), NOTE (why, or what follows),
# NEED (what the command still needs from you: fd-binary, identity, signer,
# block-engine), THEN (a second command that completes the move),
# ARISE_GUESSED (the arise.sh flags were read back from validator.sh, not
# recorded by arise.sh) and ARISE_BLOCKED (the move is arise.sh's and its
# flags could not be worked out).
ALL_GOALS="upgrade hexis firedancer vanilla jito agave"
pass_has() { local a; for a in ${PASS[@]+"${PASS[@]}"}; do [[ "$a" == "$1" ]] && return 0; done; return 1; }
client_label() {
  case "$1" in
    hexis) echo "Hexis Agave" ;;
    jito)  echo "Jito" ;;
    *)     echo "plain Agave" ;;
  esac
}

# arise_route <client> — the move is arise.sh's: it builds Jito and plain Agave
# on the host and rewrites validator.sh from its flags. Run from here only with
# the flags it recorded on the host; guessed ones would set the host up anew.
arise_route() {
  local from_host
  if [[ "$SOL_USER" != "sol" ]]; then
    NOTE="arise.sh does this, and it only knows the validator user 'sol'"
  elif [[ -n "$ARISE_RECORDED" ]]; then
    CMD="./arise.sh ${ARISE_HOST_ARGS} $(arise_flags_for "$ARISE_RECORDED" "$1" "$TAG") --restart"
    NEED="identity"
    NOTE="with the flags arise.sh recorded on this host${ARISE_RECORDED_ON:+ (${ARISE_RECORDED_ON})}. Credentials and files on your machine are not among them: add any you used after '--'"
  elif from_host=$(arise_flags_from_host); then
    # Nothing recorded: the settings are read back from validator.sh. That is
    # a reconstruction, so it is only ever run with the operator looking at it.
    CMD="./arise.sh ${ARISE_HOST_ARGS} $(arise_flags_for "$from_host" "$1" "$TAG") --restart"
    NEED="identity"
    ARISE_GUESSED=true
    NOTE="arise.sh has recorded no flags on this host, so these were worked out from validator.sh there. Check them before you run it"
  else
    ARISE_BLOCKED=true
    ARISE_CLIENT="$1"
    NOTE="arise.sh does this, and it has recorded no flags on this host yet"
  fi
}

# arise_flags_from_host — the arise.sh flags that would write the validator.sh
# this host has: for a host where arise.sh has recorded none. Fails when the
# vote account or the cluster could not be read, or the ledger is somewhere
# arise.sh would not put it — it would then write a validator.sh for another
# ledger. Disks and perch are left as they are.
arise_flags_from_host() {
  local out v cores poh iface
  [[ -n "$VOTE_PUBKEY" && -n "$HOST_NETWORK" ]] || return 1
  case "$LEDGER_PATH" in
    /mnt/ledger|"/home/${SOL_USER}/ledger") ;;
    *) return 1 ;;
  esac
  out="--vote-account ${VOTE_PUBKEY} --network ${HOST_NETWORK}"
  v=$(fd_vsh_flag "$VSH" "--commission-bps")
  [[ "$v" =~ ^[0-9]{1,5}$ ]] && out+=" --commission-bps ${v}"
  # XDP, under the flag names Agave has used for it
  cores=$(fd_vsh_flag "$VSH" "--xdp-cpu-cores");       [[ -n "$cores" ]] || cores=$(fd_vsh_flag "$VSH" "--experimental-retransmit-xdp-cpu-cores")
  poh=$(fd_vsh_flag "$VSH" "--poh-pinned-cpu-core");   [[ -n "$poh" ]]   || poh=$(fd_vsh_flag "$VSH" "--experimental-poh-pinned-cpu-core")
  iface=$(fd_vsh_flag "$VSH" "--xdp-interface");       [[ -n "$iface" ]] || iface=$(fd_vsh_flag "$VSH" "--experimental-retransmit-xdp-interface")
  if [[ "$cores" =~ ^[0-9][0-9,-]*$ ]]; then
    out+=" --xdp-cpu-cores ${cores}"
    [[ "$poh" =~ ^[0-9]{1,4}$ ]] && out+=" --poh-pinned-core ${poh}"
    [[ "$iface" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && out+=" --xdp-interface ${iface}"
    if fd_vsh_has "$VSH" "--xdp-zero-copy" || fd_vsh_has "$VSH" "--experimental-retransmit-xdp-zero-copy"; then out+=" --xdp-zero-copy on"
    else out+=" --xdp-zero-copy off"; fi
  else
    out+=" --no-xdp"
  fi
  # The cluster metrics endpoint validator.sh exports, when it is a plain value
  v=$(sed -n 's/^[[:space:]]*export[[:space:]]\{1,\}SOLANA_METRICS_CONFIG="\(.*\)"[[:space:]]*$/\1/p' <<<"$VSH" | head -1)
  [[ "$v" =~ $RE_ARISE_FLAG_VALUE ]] && out+=" --metrics-config ${v}"
  out+=" --no-auto-disks --no-perch"
  printf '%s' "$out"
}

# The arise.sh command for a host with nothing recorded: what could be read
# from validator.sh is filled in, the rest is for the operator.
arise_blocked_cmd() {
  printf './arise.sh %s --identity <staked_identity.json> --vote-account %s --network %s --client %s --client-version %s --restart' \
    "$ARISE_HOST_ARGS" "${VOTE_PUBKEY:-<pubkey>}" "${HOST_NETWORK:-<net>}" "$1" "${TAG:-<tag>}"
}

route() {
  CMD=""; NOTE=""; NEED=""; THEN=""; ARISE_BLOCKED=false; ARISE_CLIENT=""; ARISE_GUESSED=false
  ROUTED="$1"
  local fd_staged="" unfinished=false want other
  if $NOT_MAINNET && [[ "$1" == "hexis" || "$1" == "firedancer" ]]; then
    NOTE="the Hexis builds are mainnet only, and this validator is on another cluster (genesis ${CLUSTER_GENESIS:0:8}…)"
    return 0
  fi
  # Which Firedancer is in ${FD_DIR}, when one is
  if [[ -n "$(fact fd_release)" && "$(fact fd_config)" == "yes" ]]; then
    fd_staged="concorde"
    $FD_IS_VANILLA && fd_staged="vanilla"
  fi
  # A cutover that needed a reboot for huge pages: Firedancer came up by itself
  # and the last steps (jag-snap, perch's endpoints) are still to do.
  if [[ "$STATE" == "firedancer" && "$(fact fd_active)" == "active" ]] \
     && [[ "$(fact jag_snap)" == "up" || "$(fact perch_local)" == "yes" ]]; then
    unfinished=true
  fi

  case "$1" in
    upgrade)
      case "$STATE" in
        firedancer)
          if $FD_IS_VANILLA && [[ -n "$TAG" ]]; then
            NOTE="vanilla Firedancer has no releases to name with --tag: it is upgraded from a binary you built. For a Hexis release the goal is 'firedancer'"
          elif $FD_IS_VANILLA; then
            CMD="./reawaken.sh upgrade ${HOST_ARGS}"; NEED="fd-binary"
          elif [[ -z "$NEW_FD" ]]; then NOTE="could not read the release list — pass --tag"
          elif [[ "$NEW_FD" == "$(fact fd_release)" ]]; then NOTE="already on ${NEW_FD}"
          else CMD="./reawaken.sh upgrade ${HOST_ARGS} --fd-tag '${NEW_FD}'"; fi ;;
        hexis)
          if [[ -z "$NEW_AGAVE" ]]; then NOTE="could not read the release list — pass --tag"
          elif [[ "$NEW_AGAVE" == "$(fact agave_release)" ]]; then NOTE="already on ${NEW_AGAVE}"
          else CMD="./ascend.sh upgrade ${HOST_ARGS} --hexis-tag '${NEW_AGAVE}' --restart"; fi ;;
        *) arise_route "$SOURCE" ;;
      esac ;;
    hexis)
      case "$STATE" in
        hexis) NOTE="already runs the Hexis Agave client (goal: upgrade)" ;;
        firedancer)
          if [[ "$SOURCE" == "hexis" ]]; then CMD="./reawaken.sh rollback ${HOST_ARGS}"
          elif [[ -z "$NEW_AGAVE" ]]; then NOTE="could not read the release list — pass --tag"
          else
            # The Hexis Agave client is installed behind Firedancer, which
            # keeps running; going back then starts it instead of ${SOURCE_LABEL}.
            # One stop of the validator, not two.
            CMD="./ascend.sh migrate ${HOST_ARGS} --hexis-tag '${NEW_AGAVE}'"
            THEN="./reawaken.sh rollback ${HOST_ARGS}"
            NOTE="pass the Hexis signer after '--': -- --hexis-signer <signing_key.json>"
          fi ;;
        *)
          if [[ -z "$NEW_AGAVE" ]]; then NOTE="could not read the release list — pass --tag"
          else CMD="./ascend.sh migrate ${HOST_ARGS} --hexis-tag '${NEW_AGAVE}' --restart"; NOTE="pass the Hexis signer after '--': -- --hexis-signer <signing_key.json>"; fi ;;
      esac ;;
    firedancer|vanilla)
      want="concorde"; other="vanilla"
      [[ "$1" == "vanilla" ]] && { want="vanilla"; other="firedancer"; }
      if [[ "$STATE" == "firedancer" && "$fd_staged" == "$want" ]]; then
        if $unfinished; then
          CMD="./reawaken.sh cutover ${HOST_ARGS}"
          NOTE="Firedancer is running; this finishes the cutover (jag-snap and perch still point at Agave's RPC)"
        else
          NOTE="already runs ${FD_FLAVOR_LABEL} (goal: upgrade)"
        fi
      elif [[ "$STATE" == "firedancer" ]]; then
        # The other Firedancer runs here: one restart moves between the two
        if $unfinished; then
          NOTE="the cutover to ${FD_FLAVOR_LABEL} is not finished: finish it first (goal: ${other})"
        elif [[ "$want" == "vanilla" ]]; then
          CMD="./reawaken.sh upgrade ${HOST_ARGS} --vanilla"; NEED="fd-binary"
        elif [[ -z "$NEW_FD" ]]; then
          NOTE="could not read the Hexis release list — pass --tag"
        else
          CMD="./reawaken.sh upgrade ${HOST_ARGS} --fd-tag '${NEW_FD}'"
        fi
      elif [[ "$fd_staged" == "$want" ]]; then
        CMD="./reawaken.sh cutover ${HOST_ARGS}"
        NOTE="$(fact fd_release) is staged; this stops ${SOURCE_LABEL} and starts it"
      elif [[ "$want" == "vanilla" ]]; then
        CMD="./reawaken.sh stage ${HOST_ARGS} --vanilla"; NEED="fd-binary"
        NOTE="stages only; run the same goal again to cut over"
      elif [[ -z "$NEW_FD" ]]; then
        NOTE="could not read the Hexis release list — pass --tag"
      else
        CMD="./reawaken.sh stage ${HOST_ARGS} --fd-tag '${NEW_FD}'"
        NOTE="stages only; run the same goal again to cut over"
      fi
      # The Concorde signs its arb with a keypair: the one already on the host,
      # the Hexis Agave client's, or one to be given
      if [[ "$want" == "concorde" && "$CMD" == *"--fd-tag"* && "$(fact fd_signer)" != "yes" && "$SOURCE" != "hexis" ]]; then
        NEED+="${NEED:+ }signer"
      fi ;;
    jito|agave)
      if [[ "$STATE" == "firedancer" && "$SOURCE" == "$1" ]]; then
        CMD="./reawaken.sh rollback ${HOST_ARGS}"
      elif [[ "$STATE" == "$1" ]]; then
        NOTE="already runs ${SOURCE_LABEL} (goal: upgrade)"
      else
        arise_route "$1"
      fi ;;
  esac
  # A plain Agave validator.sh names no Block Engine, and the first Firedancer
  # config on a host has nowhere else to take one from
  if [[ "$CMD" == *"reawaken.sh stage"* && "$SOURCE" == "agave" && "$(fact fd_config)" != "yes" ]]; then
    NEED+="${NEED:+ }block-engine"
  fi
  return 0
}

# show_cmd — CMD as it is printed: with a placeholder for what it still needs
# from you. The placeholders never reach the command that is run.
show_cmd() {
  local c="$CMD"
  [[ " $NEED " == *" fd-binary "* ]] && ! pass_has --fd-binary && c+=" --fd-binary <path>"
  [[ " $NEED " == *" identity "* ]] && ! pass_has --identity && c+=" --identity <staked_identity.json>"
  printf '%s' "$c"
}

# ---------------------------------------------------------------------------
# Hosts with no validator: only arise.sh applies, and it needs your keys
# ---------------------------------------------------------------------------
# A setup that stopped part-way: arise.sh records its flags as its last step, so
# a host with a validator.sh, no record, and no validator running is one it did
# not finish. Given the keys again, the same command carries on with it.
UNFINISHED=false
if [[ "$STATE" != "unreachable" && "$STATE" != "fresh" && -z "${ARISE_FLAGS:-}" ]] && pass_has --identity && pass_has --vote-account; then
  case "$GOAL" in
    jito|agave|firedancer)
      if [[ "$(fact agave_active)" != "active" && "$(fact fd_active)" != "active" ]]; then
        STATE="fresh"
        UNFINISHED=true
      fi
      ;;
  esac
fi

if [[ "$STATE" == "unreachable" || "$STATE" == "fresh" ]]; then
  if $UNFINISHED; then
    log_info "${SOL_HOST} has a ${VALIDATOR_SH}, but arise.sh never finished there: it recorded no flags, and no validator is running."
    log_info "Carrying on with the setup."
  elif [[ "$STATE" == "unreachable" ]]; then
    log_warn "Cannot SSH to ${SOL_HOST} with ${SSH_KEY}."
    log_ssh_failure log_warn "$SOL_HOST"
    log_warn "If this is a new server, the ${SOL_USER} user does not exist yet:"
  else
    log_info "${SOL_HOST} is reachable but has no ${VALIDATOR_SH}: no validator is set up."
  fi
  # A new server is set up by arise.sh, and from here like everything else: the
  # goal names the client, and what only you can give, your keys and choices,
  # comes after '--'.
  case "$GOAL" in
    jito|agave|firedancer)
      if pass_has --identity && pass_has --vote-account; then
        CMD="./arise.sh ${ARISE_HOST_ARGS} --client ${GOAL}"
        if [[ -n "$TAG" ]]; then
          if [[ "$GOAL" == "firedancer" ]]; then CMD+=" --fd-tag $(printf '%q' "$TAG")"
          else CMD+=" --client-version $(printf '%q' "$TAG")"; fi
        fi
        CMD+="$(printf ' %q' "${PASS[@]}")"
        if $PRINT_ONLY; then
          log_info "Would run: ${CMD}"
          exit 0
        fi
        log_info "Running: ${CMD}"
        echo ""
        cd "$ROOT"
        rc=0
        eval "${CMD}" || rc=$?
        echo ""
        if [[ $rc -ne 0 ]]; then
          log_error "'${GOAL}' did not finish (exit ${rc})."
          log_error "See what state the host is in:  $0 ${SYSTEM_ARGS}"
        fi
        exit "$rc"
      fi
      log_error "Setting up a new server needs your staked identity and vote account after '--':"
      ;;
  esac
  NEW_GOAL="jito"
  [[ "$GOAL" == "agave" || "$GOAL" == "firedancer" ]] && NEW_GOAL="$GOAL"
  echo ""
  echo "  ./system.sh ${NEW_GOAL} ${SYSTEM_ARGS} -- \\"
  echo "      --identity <staked_identity.json> --vote-account <pubkey> \\"
  echo "      --commission-bps <bps> --network mainnet"
  echo ""
  echo "  The goal is the client: jito, agave or firedancer. Everything after '--' goes to"
  echo "  arise.sh, which sets the server up (./arise.sh --help), e.g. --jito-region frankfurt --bam"
  [[ -n "$GOAL" ]] && exit 1
  exit 0
fi

# ---------------------------------------------------------------------------
# A Firedancer from somewhere else: reported, never touched
# ---------------------------------------------------------------------------
if [[ "$STATE" == "other-firedancer" ]]; then
  case "$OTHER_FD_KIND" in
    hexis) OTHER_LABEL="Firedancer with the Hexis Concorde" ;;
    jito)  OTHER_LABEL="Firedancer taking Jito bundles" ;;
    *)     OTHER_LABEL="Firedancer" ;;
  esac
  echo ""
  echo "  Host:            ${SOL_HOST}"
  echo "  Runs:            ${OTHER_LABEL}, config ${OTHER_FD}"
  echo ""
  log_warn "That Firedancer was not installed by these scripts (theirs lives in ${FD_DIR}),"
  log_warn "so nothing here upgrades, moves or rolls it back. reawaken.sh starts from a"
  log_warn "validator.sh, which this host ${VSH:+has but is not running from}${VSH:-does not have}."
  [[ -n "$GOAL" ]] && exit 1
  exit 0
fi

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
describe_fd() {
  if [[ -z "$(fact fd_release)" ]]; then echo "not installed"
  elif [[ "$STATE" == "firedancer" ]]; then echo "$(fact fd_release), firedancer.service $(fact fd_active)"
  else echo "$(fact fd_release) staged, not running"; fi
}

# paint — colour for the report, when colour is on; otherwise the text goes
# through untouched. It is applied to finished lines, so what the report says
# is the same with and without it.
paint() {
  if ! $UI_COLOR; then cat; return 0; fi
  local e=$'\033'
  local b="${e}[1m" d="${e}[2m" g="${e}[32m" y="${e}[33m" r="${e}[31m" c="${e}[36m" n="${e}[0m"
  sed -E \
    -e "s/^(  Host: +)(.*)$/\\1${b}\\2${n}/" \
    -e "s/^(  [A-Z][A-Za-z ]{1,15}:)/${c}\\1${n}/" \
    -e "s/(caught up|this is the voting node|clock synchronised|perch is watching|nothing found)/${g}\\1${n}/g" \
    -e "s/(Vote account:[^v]*)voting/\\1${g}voting${n}/" \
    -e "s/(\\.service) active/\\1 ${g}active${n}/g" \
    -e "s/(\\.service) (inactive|failed|activating|deactivating|unknown)/\\1 ${r}\\2${n}/g" \
    -e "s/(DELINQUENT|clock NOT synchronised|[0-9]+ slots behind|perch is not running|not healthy yet)/${r}\\1${n}/g" \
    -e "s/(not read —|this host is not the voting node|a reboot is pending|none found)/${y}\\1${n}/g" \
    -e "s/((9[0-9]|100)% used)/${r}\\1${n}/g" \
    -e "s/(8[0-9]% used)/${y}\\1${n}/g" \
    -e "s/^(    )(!)(  )/\\1${y}\\2${n}\\3/" \
    -e "s/^(       fix: )(.*)$/${d}\\1${n}\\2/" \
    -e "s/^(    )(upgrade|hexis|firedancer|agave)( +)/\\1${b}${g}\\2${n}\\3/" \
    -e "s/^( +)([^ ]*system\\.sh .*)$/\\1${c}\\2${n}/" \
    -e "s/^( +runs: .*)$/${d}\\1${n}/"
}

# The report, in three parts: the validator, the machine under it, and what
# has been released since.
print_report() {
  echo ""
  echo "  Host:            ${SOL_HOST}${HOST_ALIAS:+  (${HOST_ALIAS})}"
  if [[ "$STATE" == "firedancer" ]]; then
    echo "  Runs:            ${FD_FLAVOR_LABEL}"
    echo "  Agave:           ${SOURCE_LABEL}${HEXIS_DIR:+ $(fact agave_release)}, ${AGAVE_SERVICE}.service $(fact agave_active) (kept for going back)"
  else
    # A Hexis host is named by its release; any other by the version that is running
    local runs_version=""
    [[ -z "$HEXIS_DIR" && -n "$AGAVE_VERSION" ]] && runs_version=" ${AGAVE_VERSION}"
    echo "  Runs:            ${SOURCE_LABEL}${HEXIS_DIR:+ $(fact agave_release)}${runs_version}, ${AGAVE_SERVICE}.service $(fact agave_active)"
  fi
  echo "  Firedancer:      $(describe_fd)"
  report_health
  echo ""
  report_machine
  report_host
  echo ""
  echo "  Newest releases: Hexis Agave ${NEW_AGAVE:-unknown}   Firedancer ${NEW_FD:-unknown}"
  echo ""
}
print_report | paint

# describe — sets DESC: what the command in CMD does, in plain words
describe() {
  DESC=""
  case "$CMD" in
    *"ascend.sh upgrade"*)    DESC="Upgrade the Hexis Agave client, $(fact agave_release) -> ${NEW_AGAVE}. Restarts the validator at a safe window" ;;
    *"ascend.sh migrate"*)
      if [[ -n "$THEN" ]]; then DESC="Move from Firedancer to the Hexis Agave client ${NEW_AGAVE}: installs it behind Firedancer, then stops Firedancer and starts it"
      else DESC="Move from ${SOURCE_LABEL} onto the Hexis Agave client ${NEW_AGAVE}. Restarts the validator at a safe window"; fi ;;
    *"reawaken.sh stage"*)
      if [[ "$ROUTED" == "vanilla" ]]; then DESC="Move to vanilla Firedancer, step 1 of 2: put your build on the host. Nothing is stopped or started"
      else DESC="Move to Firedancer, step 1 of 2: put ${NEW_FD} on the host. Nothing is stopped or started"; fi ;;
    *"reawaken.sh cutover"*)
      if [[ "$STATE" == "firedancer" ]]; then DESC="Finish the move to Firedancer: it is running, the last steps are still to do"
      elif [[ "$ROUTED" == "vanilla" ]]; then DESC="Move to vanilla Firedancer, step 2 of 2: stop ${SOURCE_LABEL} and start $(fact fd_release)"
      else DESC="Move to Firedancer, step 2 of 2: stop ${SOURCE_LABEL} and start $(fact fd_release)"; fi ;;
    *"reawaken.sh upgrade"*)
      case "$ROUTED" in
        vanilla)    DESC="Switch from the Hexis Concorde to vanilla Firedancer, from a build of yours. Restarts Firedancer" ;;
        firedancer) DESC="Switch from vanilla Firedancer to the Hexis Concorde, ${NEW_FD}. Restarts Firedancer" ;;
        *)
          if $FD_IS_VANILLA; then DESC="Upgrade vanilla Firedancer, $(fact fd_release) -> a newer build of yours. Restarts it"
          else DESC="Upgrade Firedancer, $(fact fd_release) -> ${NEW_FD}. Restarts it"; fi ;;
      esac ;;
    *"reawaken.sh rollback"*) DESC="Go back from Firedancer to ${SOURCE_LABEL}" ;;
    *"arise.sh"*)
      if [[ "$ROUTED" == "upgrade" ]]; then
        DESC="Upgrade ${SOURCE_LABEL}: arise.sh builds ${TAG:-the release you pick} on the host and restarts onto it at a safe window"
      elif [[ "$STATE" == "firedancer" ]]; then
        DESC="Move from Firedancer to $(client_label "$ROUTED"): arise.sh installs it beside Firedancer, then Firedancer is stopped and it is started"
      else
        DESC="Move from ${SOURCE_LABEL} to $(client_label "$ROUTED"): arise.sh builds it on the host, rewrites validator.sh and restarts at a safe window"
      fi ;;
  esac
}

# print_moves — what can be done from here, each as this script with the goal
print_moves() {
  local g blocked=""
  echo "  From here:"
  for g in $ALL_GOALS; do
    route "$g"
    if [[ -z "$CMD" ]]; then
      $ARISE_BLOCKED && blocked+="${blocked:+ }${g}"
      continue
    fi
    describe
    # What the move does, then the command for it: this script with the goal.
    # What that hands over to is shown only when asked for with --print.
    printf '    %-11s %s\n' "$g" "$DESC"
    printf '    %-11s   %s %s %s\n' "" "$0" "$g" "$SYSTEM_ARGS"
    $PRINT_ONLY && printf '    %-11s   runs: %s\n' "" "$(show_cmd)"
    [[ -n "$THEN" ]] && $PRINT_ONLY && printf '    %-11s   then: %s\n' "" "$THEN"
    [[ -n "$NOTE" ]] && $PRINT_ONLY && printf '    %-11s   (%s)\n' "" "$NOTE"
  done
  route upgrade
  [[ -z "$CMD" && "$NOTE" == already* ]] && echo "    upgrade     nothing to do: ${NOTE}"
  if [[ -n "$blocked" ]] && $PRINT_ONLY; then
    # arise.sh's moves on a host where it has recorded nothing: the command, to
    # be completed with the flags the host was set up with
    for g in $blocked; do
      route "$g"
      printf '    %-11s %s\n' "$g" "by arise.sh, whose flags for this host could not be worked out. Complete this and run it yourself:"
      printf '    %-11s   %s\n' "" "$(arise_blocked_cmd "$ARISE_CLIENT")"
    done
    echo "    (arise.sh rewrites validator.sh from its flags, so give it the ones this host was set up with."
    echo "     It records them on the host from that run on, and these moves are then run from here.)"
  elif [[ -n "$blocked" ]]; then
    echo "    ${blocked// /, }: through arise.sh, whose flags for this host could not be worked out (--print shows the command)"
  fi
  if $NOT_MAINNET; then
    route firedancer
    echo "    hexis, firedancer: not here — ${NOTE}"
  fi
  echo ""
  if [[ ${#MENU[@]} -gt 0 ]] && $PRINT_ONLY; then
    echo "  Each one asks before it stops or starts a validator, and uses the newest release"
    echo "  at the time it is run: add --tag <tag> to hold it to one."
    echo ""
  fi
  return 0
}

MENU=()
if [[ -z "$GOAL" ]]; then
  for g in $ALL_GOALS; do
    route "$g"
    [[ -n "$CMD" ]] && MENU+=("$g")
  done
  print_moves | paint
  # At a terminal: ask which move to make, and carry on with it
  if [[ ${#MENU[@]} -eq 0 ]] || $PRINT_ONLY || ! hexis_can_prompt; then
    exit 0
  fi
  if ui_can_select; then
    # A list to move through; the last line is leaving the host alone
    OPTIONS=()
    for g in "${MENU[@]}"; do
      route "$g"; describe
      OPTIONS+=("$(printf '%-11s %s' "$g" "$DESC")")
    done
    OPTIONS+=("$(printf '%-11s %s' "nothing" "Leave the host as it is")")
    ui_select "What do you want to do?" "${OPTIONS[@]}"
    echo ""
    if (( UI_CHOICE >= 0 && UI_CHOICE < ${#MENU[@]} )); then GOAL="${MENU[$UI_CHOICE]}"; fi
  else
    # No terminal to draw on: the same choice, typed
    echo -e "  ${BOLD}What do you want to do?${NC}"
    i=0
    for g in "${MENU[@]}"; do
      i=$((i + 1))
      route "$g"; describe
      printf '    %b%d)%b %-11s %s\n' "$BOLD" "$i" "$NC" "$g" "$DESC"
    done
    echo "    q) nothing — leave the host as it is"
    IFS= read -rp "  Choice [q]: " choice || choice=""
    echo ""
    if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#MENU[@]} )); then
      GOAL="${MENU[$((choice - 1))]}"
    else
      # A goal typed by name is taken too
      for g in "${MENU[@]}"; do [[ "$choice" == "$g" ]] && GOAL="$g"; done
    fi
  fi
  if [[ -z "$GOAL" ]]; then
    log_info "Nothing was changed."
    exit 0
  fi
fi

route "$GOAL"
if [[ -z "$CMD" ]]; then
  if [[ "$NOTE" == already* ]]; then
    log_info "Nothing to do for '${GOAL}': ${SOL_HOST} ${NOTE}"
    exit 0
  fi
  if $ARISE_BLOCKED; then
    log_warn "'${GOAL}' is arise.sh's to do. It has recorded no flags on ${SOL_HOST}, and they could not be worked out from"
    log_warn "validator.sh there (the vote account, the cluster, or a ledger where arise.sh would put it), so it is not run from here."
    log_warn "Run it yourself, with the flags the host was set up with. What could be read from the host is filled in:"
    echo ""
    echo "  $(arise_blocked_cmd "$ARISE_CLIENT")"
    echo ""
    log_warn "It records its flags on the host from that run on, and this goal is then run from here."
    exit 1
  fi
  log_error "'${GOAL}' does not apply to ${SOL_HOST}: ${NOTE}"
  exit 1
fi

# What a move needs from you and was not given after '--' is asked for here,
# so the script it is handed to does not stop for the lack of it.
need() { [[ " $NEED " == *" $1 "* ]]; }
# ask_file <flag> <what it is> — a file on this machine, asked for until one
# that exists is named, and added to what is passed on. Nothing typed, or
# nobody to ask: the move is not made.
ask_file() {
  local flag="$1" what="$2" path
  pass_has "$flag" && return 0
  $PRINT_ONLY && return 0
  if ! hexis_can_prompt; then
    log_error "'${GOAL}' needs ${what}: pass it after '--':  -- ${flag} <path>"
    exit 1
  fi
  while :; do
    IFS= read -rp "  Path to ${what} (Enter to leave the host as it is): " path || path=""
    if [[ -z "$path" ]]; then
      echo ""
      log_info "Nothing was changed."
      exit 0
    fi
    path="${path/#\~\//$HOME/}"
    if [[ -f "$path" ]]; then PASS+=("$flag" "$path"); break; fi
    echo "  No such file: ${path}"
  done
  echo ""
}

if need fd-binary && ! pass_has --fd-binary && ! $PRINT_ONLY && hexis_can_prompt; then
  echo "  Vanilla Firedancer is published as source only, so this takes a binary you built"
  echo "  for this host's CPU (git checkout <tag>; ./deps.sh; make -j)."
fi
need fd-binary && ask_file --fd-binary "the vanilla Firedancer binary you built"
if need identity && ! pass_has --identity && ! $PRINT_ONLY && hexis_can_prompt; then
  echo "  arise.sh checks the identity on the host against yours before it changes anything."
fi
need identity && ask_file --identity "your staked_identity.json"

if ! $PRINT_ONLY && hexis_can_prompt; then
  if [[ "$CMD" == *"ascend.sh migrate"* ]] && ! pass_has --hexis-signer; then
    echo "  The Hexis arb client signs with a keypair: the signing_key.json Hexis gave you."
    while :; do
      IFS= read -rp "  Path to it on this machine (Enter to have one made on the host): " signer || signer=""
      [[ -z "$signer" ]] && break
      signer="${signer/#\~\//$HOME/}"
      if [[ -f "$signer" ]]; then PASS+=(--hexis-signer "$signer"); break; fi
      echo "  No such file: ${signer}"
    done
    echo ""
  fi
  if need signer && ! pass_has --hexis-signer && ! pass_has --generate-signer; then
    echo "  The Concorde signs its arb with a keypair: the signing_key.json Hexis gave you."
    while :; do
      IFS= read -rp "  Path to it on this machine (Enter to have one made on the host): " signer || signer=""
      if [[ -z "$signer" ]]; then PASS+=(--generate-signer); break; fi
      signer="${signer/#\~\//$HOME/}"
      if [[ -f "$signer" ]]; then PASS+=(--hexis-signer "$signer"); break; fi
      echo "  No such file: ${signer}"
    done
    echo ""
  fi
  if need block-engine && ! pass_has --block-engine-url && ! pass_has --no-block-engine; then
    echo "  ${SOURCE_LABEL} takes no Jito bundles, so validator.sh names no Block Engine for Firedancer to use."
    while :; do
      IFS= read -rp "  Block Engine URL for the region closest to this host (Enter for no bundles): " be_url || be_url=""
      if [[ -z "$be_url" ]]; then PASS+=(--no-block-engine); break; fi
      if [[ ! "$be_url" =~ ^https?://[A-Za-z0-9._/:-]+$ ]]; then echo "  Not a URL: ${be_url}"; continue; fi
      PASS+=(--block-engine-url "$be_url")
      while ! pass_has --commission-bps; do
        if ! IFS= read -rp "  Jito tip commission in basis points (500 = 5%): " be_bps; then
          # Nobody is answering any more: the move is not made on half an answer
          echo ""
          log_info "Nothing was changed."
          exit 0
        fi
        if [[ "$be_bps" =~ ^[0-9]{1,5}$ ]]; then PASS+=(--commission-bps "$be_bps"); else echo "  A number, e.g. 500"; fi
      done
      break
    done
    echo ""
  fi
fi

SHOWN=$(show_cmd)
[[ ${#PASS[@]} -gt 0 ]] && { CMD+="$(printf ' %q' "${PASS[@]}")"; SHOWN+="$(printf ' %q' "${PASS[@]}")"; }
describe
[[ -n "$DESC" ]] && log_info "${GOAL}: ${DESC}"
if $PRINT_ONLY; then
  [[ -n "$NOTE" ]] && log_info "$NOTE"
  log_info "Would run: ${SHOWN}"
  [[ -n "$THEN" ]] && log_info "     then: ${THEN}"
  exit 0
fi

if [[ "$CMD" == *"arise.sh"* ]]; then
  # arise.sh does not ask before it restarts an Agave-family validator, so it
  # is asked here, with the command in front of the operator.
  if $ARISE_GUESSED; then
    log_warn "arise.sh has recorded no flags on ${SOL_HOST}, so the ones below were worked out from validator.sh there:"
    log_warn "vote account, cluster, commission, XDP and metrics. --no-auto-disks and --no-perch leave the disks and perch alone."
    log_warn "arise.sh sets up a host, not only its client. It rewrites validator.sh from these flags, so anything edited"
    log_warn "there by hand is lost, and it applies its own users, SSH hardening and firewall rules: on a host it did not"
    log_warn "set up, that can change more than the client. To see what it would run first, add:  -- --dry-run"
    if ! hexis_can_prompt; then
      echo "  ${CMD}"
      log_error "Flags that were worked out are only run with you there to check them: run this at a terminal, or run the command yourself."
      exit 1
    fi
  else
    log_warn "arise.sh sets ${SOL_HOST} up again from the flags it recorded there${ARISE_RECORDED_ON:+ (${ARISE_RECORDED_ON})}: it rewrites"
    log_warn "validator.sh, and not recorded, so to be added after '--' if you used them, are credentials, --metrics-config and files on this machine."
  fi
  if [[ "$STATE" == "firedancer" ]]; then
    log_warn "Firedancer keeps running while the client is installed; reawaken.sh then asks before it stops it."
  else
    log_warn "It restarts the validator when a window with no leader slot comes, without asking again."
  fi
  echo "  ${CMD}"
  if hexis_can_prompt; then
    IFS= read -rp "  Run it? [y/N]: " answer || answer=""
    echo ""
    if [[ "$answer" != "y" && "$answer" != "Y" && "$answer" != "yes" ]]; then
      log_info "Nothing was changed."
      exit 0
    fi
  fi
fi

if [[ "$CMD" == *"arise.sh"* ]] && ! pass_has --dry-run; then
  # arise.sh keeps no copy of the validator.sh it replaces
  VSH_COPY="${VALIDATOR_SH}.before-arise.$(date +%Y%m%d%H%M%S)"
  if [[ "$(probe "cp -p ${VALIDATOR_SH} ${VSH_COPY} && echo copied")" == "copied" ]]; then
    log_info "The validator.sh there now is kept as ${VSH_COPY}"
  else
    log_error "Could not keep a copy of ${VALIDATOR_SH} on ${SOL_HOST} — not running arise.sh without one."
    exit 1
  fi
fi

log_info "Running: ${CMD}"
echo ""
cd "$ROOT"
# Run, not exec: what comes after a step is said, or offered, from here
STAGED_NOW=false
[[ "$CMD" == *"reawaken.sh stage"* ]] && STAGED_NOW=true
rc=0
eval "${CMD}" || rc=$?
echo ""
if [[ $rc -ne 0 ]]; then
  log_error "'${GOAL}' did not finish (exit ${rc}). Nothing further was done from here."
  log_error "See what state the host is in:  $0 ${SYSTEM_ARGS}"
  exit "$rc"
fi

if $STAGED_NOW && ! pass_has --dry-run; then
  # Step 2 of 2. reawaken.sh asks again before it stops anything.
  NEXT="./reawaken.sh cutover ${HOST_ARGS}"
  log_info "Firedancer is staged; ${SOURCE_LABEL} is still running and nothing was restarted."
  log_info "The next step is the cutover: it stops ${SOURCE_LABEL} and starts Firedancer."
  if hexis_can_prompt; then
    IFS= read -rp "  Cut over now? [y/N]: " answer || answer=""
    echo ""
    if [[ "$answer" == "y" || "$answer" == "Y" || "$answer" == "yes" ]]; then
      log_info "Running: ${NEXT}"
      echo ""
      rc=0
      eval "${NEXT}" || rc=$?
      echo ""
      if [[ $rc -ne 0 ]]; then
        log_error "The cutover did not finish (exit ${rc})."
        log_error "See what state the host is in:  $0 ${SYSTEM_ARGS}"
        exit "$rc"
      fi
      log_info "Done. See how the host is doing:  $0 ${SYSTEM_ARGS}"
      exit 0
    fi
  fi
  log_info "When you are ready:  $0 ${GOAL} ${SYSTEM_ARGS}"
  exit 0
fi

if [[ -n "$THEN" ]]; then
  # The second half of a move that takes two scripts. The script asks before
  # it stops anything; a dry run of the first half is one of the second too.
  pass_has --dry-run && THEN+=" --dry-run"
  log_info "Next: ${THEN}"
  echo ""
  rc=0
  eval "${THEN}" || rc=$?
  echo ""
  if [[ $rc -ne 0 ]]; then
    log_error "'${GOAL}' is half done (exit ${rc}): the first step worked, this one did not finish."
    log_error "See what state the host is in:  $0 ${SYSTEM_ARGS}"
    exit "$rc"
  fi
fi

log_info "Done. See how the host is doing:  $0 ${SYSTEM_ARGS}"
