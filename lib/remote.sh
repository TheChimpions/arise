#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2034
# (SSH_CMD and friends are set here and read by the scripts that source this)
#
# Shared remote-execution helpers: how these scripts reach a server and run
# things on it.
#
# Security model
#   - An admin user holds sudo (password required) and does all root work.
#   - The service user (sol) runs the validator and has no sudo.
#   - Scripts and the sudo password travel over SSH stdin only: never a file,
#     never an argument, so neither shows in a process list on the server.
#   - A remote script runs under `set -euo pipefail` unless the caller set
#     REMOTE_STRICT (ascend.sh and reawaken.sh do, and set error handling in
#     each script). Its exit status is that of the helper that ran it.
#
# The caller sets SSH_KEY, SSH_HOST, SOL_USER, ADMIN_USER and DRY_RUN, then
# calls remote_init. SUDO_PASS is filled in by whoever asks for it.
#
# Works with the stock macOS bash (3.2) — no bash 4+ features in this file.

SUDO_PASS="${SUDO_PASS:-}"
# How the admin user reaches root: "sudo-pass" or "sudo-nopass". Set by
# ask_sudo_pass, which looks at the host rather than assuming.
SUDO_MODE=""

# Tells needrestart to leave the validator alone after a package upgrade.
NEEDRESTART_FILE="/etc/needrestart/conf.d/90-validator.conf"

# render_needrestart_exclude [agave service name]
# Root shell lines that keep package upgrades from restarting the validator,
# whichever client the host runs. needrestart (default on Ubuntu 24.04)
# restarts every service whose libraries an upgrade replaced: an automatic
# libc6 update restarts the validator in the middle of the night, leader slots
# or not. One rule names both units, since a host that moved to Firedancer
# still has the Agave one to go back to. The new libraries are picked up at
# the next restart someone chooses.
render_needrestart_exclude() {
  local units="sol|firedancer"
  case "${1:-sol}" in sol|firedancer) ;; *) units="${units}|$1" ;; esac
  cat <<EOF
mkdir -p "\$(dirname ${NEEDRESTART_FILE})"
cat > ${NEEDRESTART_FILE} <<'NREOF'
# Managed by validator_setup — never restart the validator after a package upgrade
\$nrconf{override_rc}{qr(^(${units})\.service\$)} = 0;
NREOF
echo "package upgrades do not restart the validator (${NEEDRESTART_FILE})"
EOF
}

# needrestart_missing_cmd — prints "missing" on a host that has needrestart and
# no rule of ours. Needs no root: the files are world-readable.
needrestart_missing_cmd() {
  echo "if [ -f /etc/needrestart/needrestart.conf ] && [ ! -f ${NEEDRESTART_FILE} ]; then echo missing; fi"
}

# remote_init — build the SSH options and destinations from the caller's settings.
# Password and keyboard-interactive auth are refused client-side, so a failed
# key login can never fall back to typing a password into the wrong host.
remote_init() {
  local host_key_check="accept-new"
  if [[ -n "${HOST_KEY_FP:-}" ]]; then
    pin_host_key "$SSH_HOST" "$HOST_KEY_FP" || exit 1
  fi
  # ServerAlive: a wait for a restart window sends nothing for as long as it
  # takes. A connection that a firewall drops for being idle leaves ssh waiting
  # on this side for good, while the host carries on and restarts.
  SSH_OPTS=()
  # A host whose key was pinned, here or by the script that ran this one, is
  # reached with that key and no other.
  if [[ "${ARISE_PINNED_HOST:-}" == "$SSH_HOST" && -f "${ARISE_PINNED_FILE:-}" ]]; then
    host_key_check="yes"
    pinned_host_opts
  fi
  SSH_OPTS+=(
    -o "StrictHostKeyChecking=${host_key_check}"
    -o ConnectTimeout=10
    -o ServerAliveInterval=15
    -o ServerAliveCountMax=4
    -o IdentitiesOnly=yes
    -o PasswordAuthentication=no
    -o KbdInteractiveAuthentication=no
    -i "$SSH_KEY"
  )
  SOL_HOST="${SOL_USER}@${SSH_HOST}"
  ADMIN_HOST="${ADMIN_USER}@${SSH_HOST}"
  # Copy-pasteable form of the connection these scripts make themselves.
  # IdentitiesOnly stops ssh offering every agent key and tripping MaxAuthTries.
  SSH_CMD="ssh -o IdentitiesOnly=yes -i ${SSH_KEY}"
  if [[ -n "${KNOWN_HOSTS_FILE:-}" ]]; then
    SSH_OPTS+=(-o "UserKnownHostsFile=${KNOWN_HOSTS_FILE}")
  fi
}

# pin_host_key <host> <SHA256:fingerprint> — make sure the key this host is
# known by is the one with that fingerprint, before anything connects to it.
#
# Without this the first connection takes whatever key it is shown
# (accept-new), and arise.sh then sends the admin password and the validator
# keypairs over it. The fingerprint comes from somewhere the network path to
# the host cannot change: the provider's console, or the server's own
#   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
#
# A key already in known_hosts with that fingerprint is enough. Otherwise the
# host is asked for its keys, and the one that matches is added. The answer to
# that question is not trusted: a key is only added when it has the fingerprint.
# Returns 1, having connected to nothing else, when no key matches.
# KNOWN_HOSTS_FILE names a file other than ~/.ssh/known_hosts.
#
# The matching key is also written, alone, to a file of its own beside
# known_hosts (arise-pinned/<host>), and ARISE_PINNED_HOST / ARISE_PINNED_FILE
# are exported. pinned_host_opts makes ssh read only that file, so another key
# known_hosts holds for the host, such as one an earlier unchecked connection
# accepted, is not accepted now.
# resolve_host_alias — let --host name an entry in the operator's SSH config.
#
# When SSH_HOST is a Host alias there (ssh -G gives it a different HostName),
# SSH_HOST becomes that address and HOST_ALIAS keeps the name that was typed.
# With no --ssh-key, the alias's first IdentityFile that exists is used and
# KEY_FROM_CONFIG is set. The alias's User is not taken: these scripts log in
# as the validator user and the admin user, whatever the config says.
#
# An alias with its own Port, ProxyJump or ProxyCommand is left as it is, so
# ssh keeps applying those settings; only its key is taken.
# An IP address, or a name the config says nothing about, is left alone.
HOST_ALIAS=""
KEY_FROM_CONFIG=false
RE_HOST_ALIAS='^[A-Za-z0-9][A-Za-z0-9._-]*$'
resolve_host_alias() {
  local given="${SSH_HOST##*@}" conf name port via key through=false
  HOST_ALIAS=""; KEY_FROM_CONFIG=false
  # Looked up only when it could be an alias; anything else is for the caller's own check
  [[ "$given" =~ $RE_HOST_ALIAS ]] || return 0
  [[ "$given" =~ ^[0-9.]+$ ]] && return 0
  conf=$(ssh -G "$given" 2>/dev/null) || return 0
  name=$(awk '$1 == "hostname" { print $2; exit }' <<<"$conf")
  [[ -z "$name" || "$name" == "$given" ]] && return 0
  port=$(awk '$1 == "port" { print $2; exit }' <<<"$conf")
  via=$(awk '($1 == "proxyjump" || $1 == "proxycommand") && $2 != "none" { print $1; exit }' <<<"$conf")
  HOST_ALIAS="$given"
  if [[ "${port:-22}" != "22" || -n "$via" ]]; then
    through=true
  else
    SSH_HOST="$name"
  fi
  if [[ -z "${SSH_KEY:-}" ]]; then
    while IFS= read -r key; do
      # ssh -G prints the path as the config has it
      case "$key" in \~/*) key="${HOME}/${key#\~/}" ;; esac
      if [[ -f "$key" ]]; then SSH_KEY="$key"; KEY_FROM_CONFIG=true; break; fi
    done < <(awk '$1 == "identityfile" { print $2 }' <<<"$conf")
  fi
  if $through; then
    log_info "${given} is in your SSH config with its own port or proxy: connecting through that entry"
  else
    log_info "${given} is ${name} in your SSH config"
  fi
  $KEY_FROM_CONFIG && log_info "Using its key: ${SSH_KEY}"
  return 0
}

# ssh_explain_failure <ssh's error output> <user@host> — say in plain words why
# a connection failed, and what to do about it. One or more lines on stdout.
ssh_explain_failure() {
  local err="$1" dest="$2" host="${2#*@}" user="${2%%@*}" pub
  case "$err" in
    *"REMOTE HOST IDENTIFICATION HAS CHANGED"*|*"Host key verification failed"*)
      echo "the host key of ${host} is not the one in known_hosts. If the server was reinstalled, remove the old key with: ssh-keygen -R ${host}"
      echo "If it was not, something sits between you and the server: do not connect." ;;
    *"Could not resolve hostname"*)
      echo "the name ${host} does not resolve: check the spelling, or use the IP address" ;;
    *"Connection timed out"*|*"Operation timed out"*)
      echo "no answer from ${host} within 10 seconds: the server is down, the address is wrong, or a firewall drops SSH from here" ;;
    *"Connection refused"*)
      echo "${host} answers, but nothing accepts SSH on port 22: sshd is not running, or it listens on another port" ;;
    *"No route to host"*|*"Network is unreachable"*)
      echo "there is no network path to ${host} from this machine: check your own connection or VPN" ;;
    *"Too many authentication failures"*)
      echo "the server cut the login off after too many keys were offered: close other SSH sessions to it and try again" ;;
    *"Permission denied"*)
      echo "${host} refused this key for '${user}': that user does not exist there, or the key is not in its authorized_keys"
      if [[ -n "${SSH_KEY:-}" && -f "$SSH_KEY" ]] && ! ssh-keygen -y -P '' -f "$SSH_KEY" >/dev/null 2>&1; then
        pub=$(cut -d' ' -f2 "${SSH_KEY}.pub" 2>/dev/null || true)
        if [[ -z "$pub" ]] || ! ssh-add -L 2>/dev/null | grep -qF "$pub"; then
          echo "${SSH_KEY} also has a passphrase and is not loaded in your ssh-agent. These scripts cannot ask for it: run ssh-add ${SSH_KEY}"
        fi
      fi ;;
    *"Connection closed"*|*"Connection reset"*|*"kex_exchange_identification"*)
      echo "${host} closed the connection before login: fail2ban may have banned this address, or sshd is restarting" ;;
    "")
      echo "ssh gave no reason" ;;
    *)
      echo "ssh said: $(tail -n 1 <<<"$err" | tr -cd '[:print:]' | cut -c1-200)" ;;
  esac
}

# ssh_failure_reason <user@host> — try the connection once more, keeping what
# ssh says, and explain it. Says nothing if the connection now works.
ssh_failure_reason() {
  local err
  if err=$(ssh "${SSH_OPTS[@]}" -o BatchMode=yes "$1" true 2>&1 </dev/null); then return 0; fi
  ssh_explain_failure "$err" "$1"
}

# log_ssh_failure <log function> <user@host> — the reason, through log_error or log_warn
log_ssh_failure() {
  local line
  while IFS= read -r line; do
    [[ -n "$line" ]] && "$1" "  Why: ${line}"
  done < <(ssh_failure_reason "$2")
  return 0
}

# Returns 0 if <host> already has a key in known_hosts
host_key_known() {
  local file="${KNOWN_HOSTS_FILE:-$HOME/.ssh/known_hosts}"
  [[ -f "$file" ]] && ssh-keygen -F "$1" -f "$file" >/dev/null 2>&1
}

# pinned_host_opts — the ssh options that hold a connection to the pinned key.
# ssh takes the first value it is given for an option, so these go first.
pinned_host_opts() {
  SSH_OPTS+=(
    -o "UserKnownHostsFile=${ARISE_PINNED_FILE}"
    -o GlobalKnownHostsFile=/dev/null
    -o UpdateHostKeys=no
  )
}

# keep_pinned_key <host> <known_hosts line> — see pin_host_key
keep_pinned_key() {
  local dir
  dir="$(dirname "${KNOWN_HOSTS_FILE:-$HOME/.ssh/known_hosts}")/arise-pinned"
  (umask 077; mkdir -p "$dir" && printf '%s\n' "$2" > "${dir}/$1") || return 1
  export ARISE_PINNED_HOST="$1" ARISE_PINNED_FILE="${dir}/$1"
}

RE_HOST_KEY_FP='^SHA256:[A-Za-z0-9+/]{43}$'
pin_host_key() {
  local host="$1" want="${2%=}" file="${KNOWN_HOSTS_FILE:-$HOME/.ssh/known_hosts}"
  local line fp seen=""
  if [[ ! "$want" =~ $RE_HOST_KEY_FP ]]; then
    log_error "--host-key-fingerprint must look like SHA256:<43 characters>, as 'ssh-keygen -lf' prints it: $2"
    return 1
  fi
  if [[ -f "$file" ]]; then
    while IFS= read -r line; do
      [[ -z "$line" || "$line" == \#* ]] && continue
      fp=$(printf '%s\n' "$line" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')
      if [[ "$fp" == "$want" ]]; then keep_pinned_key "$host" "$line"; return; fi
    done < <(ssh-keygen -F "$host" -f "$file" 2>/dev/null)
  fi
  while IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    fp=$(printf '%s\n' "$line" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')
    [[ -z "$fp" ]] && continue
    if [[ "$fp" == "$want" ]]; then
      mkdir -p "$(dirname "$file")"
      printf '%s\n' "$line" >> "$file"
      log_info "Host key of ${host} matches ${want} — added to ${file}"
      keep_pinned_key "$host" "$line"
      return
    fi
    seen+="${seen:+, }${fp}"
  done < <(ssh-keyscan -T 10 "$host" 2>/dev/null)
  if [[ -z "$seen" ]]; then
    log_error "Could not read a host key from ${host} to compare with ${want} — not connecting"
  else
    log_error "${host} does not have the host key ${want} — not connecting."
    log_error "It offers: ${seen}"
    log_error "Either the fingerprint is another server's, or something sits between you and this one."
  fi
  return 1
}

# Emit shell assignments for the named local variables, safely quoted, so a
# remote script can use them without any local interpolation into its body.
emit_vars() {
  local name
  for name in "$@"; do
    printf '%s=%q\n' "$name" "${!name}"
  done
}

# Wrap a script (stdin) so that the remote bash parses all of it before running
# any of it, runs it with strict error handling, and gives it /dev/null as
# stdin. A script written before this helper existed can set REMOTE_STRICT to
# the error handling its remote scripts were written for (e.g. ":" when each
# one sets its own). Without this, a command inside the script that reads stdin (apt, ssh,
# mkfs ...) would swallow the rest of the script.
wrap_script() {
  printf '%s\n' "${REMOTE_STRICT:-set -euo pipefail}" '__arise_main() {'
  cat
  printf '\n%s\n' '}' '__arise_main </dev/null'
}

# root_exec <dest> <mode> <password> <remote-command>
# Runs a command as root on the server, passing local stdin through to it.
#   mode root        — dest is root, run directly
#   mode sudo-nopass — dest has passwordless sudo
#   mode sudo-pass   — dest needs a sudo password. The password travels as the
#                      first line of SSH stdin (never argv, never a temp file).
#                      sudo -k makes sudo ignore a cached login and read it.
#                      Only for a dest whose sudo does ask: with passwordless
#                      sudo nothing reads that line and the command would get
#                      the password as its first line of input. ask_sudo_pass
#                      picks the mode from what the host actually does.
root_exec() {
  local dest="$1" mode="$2" pass="$3" cmd="$4"
  case "$mode" in
    root)        ssh "${SSH_OPTS[@]}" "$dest" "$cmd" ;;
    sudo-nopass) ssh "${SSH_OPTS[@]}" "$dest" "sudo -n $cmd" ;;
    sudo-pass)   { printf '%s\n' "$pass"; cat; } | ssh "${SSH_OPTS[@]}" "$dest" "sudo -k -S -p '' $cmd" ;;
    *)           log_error "root_exec: unknown mode $mode"; return 1 ;;
  esac
}

# Returns 0 if <dest> has passwordless sudo
sudo_is_nopass() {
  ssh "${SSH_OPTS[@]}" "$1" "sudo -k -n true" </dev/null 2>/dev/null
}

# Returns 0 if <password> is accepted by sudo for <dest>
check_sudo() {
  local dest="$1" pass="$2"
  printf '%s\n' "$pass" | ssh "${SSH_OPTS[@]}" "$dest" "sudo -k -S -p '' true" 2>/dev/null
}

# Returns 0 if key-based SSH login works for <dest>
can_ssh() {
  ssh "${SSH_OPTS[@]}" "$1" true </dev/null 2>/dev/null
}

# Like can_ssh, but allows a few seconds for sshd to come back after a reload
wait_ssh() {
  local attempt
  for attempt in 1 2 3 4 5 6; do
    if can_ssh "$1"; then return 0; fi
    sleep 2
  done
  return 1
}

# Run a script (stdin) as root on the server via the admin user.
# The exit status is the script's own exit status.
root_script() {
  if $DRY_RUN; then
    echo "[DRY RUN] root script via ${ADMIN_HOST}:"
    cat
    return
  fi
  local rc=0
  wrap_script | admin_root_exec "bash -s" || rc=$?
  # 255 is ssh's own: the connection ended, not the script. The script was
  # sent whole before it began, so the host runs it to its end regardless.
  if [[ "$rc" -eq 255 ]]; then
    log_error "The connection to ${ADMIN_HOST} ended before the steps running there reported back."
    log_error "  They carry on without it. See where the host is before running anything again:  ${ARISE_CMD:-./system.sh} --host ${SSH_HOST}"
  fi
  return "$rc"
}

# admin_root_exec <remote-command> — run a command as root through the admin
# user, passing local stdin through. Refuses to run before ask_sudo_pass has
# settled how sudo behaves on the host.
admin_root_exec() {
  if [[ -z "$SUDO_MODE" ]]; then
    log_error "admin_root_exec: ask_sudo_pass has not run"
    return 1
  fi
  root_exec "$ADMIN_HOST" "$SUDO_MODE" "$SUDO_PASS" "$1"
}

# Run a script (stdin) as the sol user on the server (no sudo)
sol_script() {
  if $DRY_RUN; then
    echo "[DRY RUN] sol script on ${SOL_HOST}:"
    cat
    return
  fi
  wrap_script | ssh "${SSH_OPTS[@]}" "$SOL_HOST" "bash -s"
}

# Run a single command as sol
remote() {
  if $DRY_RUN; then
    echo "[DRY RUN] ssh $SOL_HOST: $*"
  else
    ssh "${SSH_OPTS[@]}" "$SOL_HOST" "$@" </dev/null
  fi
}

# sol_write_file <remote-path> <mode> — write stdin to a file owned by sol,
# atomically. The file never exists with wider permissions than requested, so
# this is also how keypairs and binaries are uploaded.
sol_write_file() {
  local path="$1" mode="$2"
  ssh "${SSH_OPTS[@]}" "$SOL_HOST" "umask 077 && cat > '${path}.arise-tmp' && chmod ${mode} '${path}.arise-tmp' && mv '${path}.arise-tmp' '${path}'"
}

sha256_local() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# Settles how the admin user reaches root, and sets SUDO_MODE and SUDO_PASS.
# A host whose admin has passwordless sudo is never asked for a password, and
# one handed in through the environment is dropped: nothing on the host would
# read it. Otherwise the password is asked for (or taken from the environment)
# and checked.
ask_sudo_pass() {
  [[ -n "$SUDO_MODE" ]] && return 0
  if sudo_is_nopass "$ADMIN_HOST"; then
    SUDO_MODE="sudo-nopass"
    SUDO_PASS=""
    log_info "${ADMIN_HOST} has passwordless sudo — no password needed"
    return 0
  fi
  if [[ -z "$SUDO_PASS" ]]; then
    IFS= read -rsp "Enter sudo password for ${ADMIN_HOST}: " SUDO_PASS
    echo ""
  fi
  if ! check_sudo "$ADMIN_HOST" "$SUDO_PASS"; then
    SUDO_PASS=""
    log_error "Sudo password validation failed for ${ADMIN_HOST}"
    return 1
  fi
  SUDO_MODE="sudo-pass"
}
