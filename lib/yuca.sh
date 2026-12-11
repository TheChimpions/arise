#!/usr/bin/env bash
#
# Yuca leader client definitions for arise.sh, reawaken.sh and system.sh.
#
# Sourced, never executed, and only after lib/hexis.sh — it reuses that file's
# logging and checksum verification. Two builds carry the client: FireYuca
# (Firedancer) and AgaveYuca (jito-solana). In a validator's leader slots a Yuca
# builder builds the block and the validator executes and shreds it; with no
# builder active the validator builds its own.
#
# Reference: https://github.com/yuca-gg/fireyuca
#            https://github.com/yuca-gg/agaveyuca

# Defaults below are read by the sourcing script, not by this file.
# shellcheck disable=SC2034

YUCA_FIRE_REPO="yuca-gg/fireyuca"
YUCA_AGAVE_REPO="yuca-gg/agaveyuca"
YUCA_FIRE_LABEL="FireYuca (Firedancer with the Yuca client)"
YUCA_AGAVE_LABEL="AgaveYuca (Jito with the Yuca client)"
YUCA_AGAVE_ASSET="agave-validator-linux-amd64"
# Where the AgaveYuca binary lives on the host: releases/<tag>/agave-validator,
# with agave-validator a link to the active one, ahead of everything on PATH.
YUCA_DIR_NAME="yuca"

# The builders are given by the Yuca team once they have listed the validator's
# identities and addresses. Plaintext gRPC: host:port, no scheme.
RE_YUCA_BUILDER='^[A-Za-z0-9][A-Za-z0-9.-]*:[0-9]{1,5}$'

# yuca_check_builders <"a:port[,b:port]"> — one or two different builders, each
# as host:port. Says what is wrong on stderr.
yuca_check_builders() {
  local list="$1" b n=0 first=""
  local IFS=,
  for b in $list; do
    n=$((n + 1))
    if [[ ! "$b" =~ $RE_YUCA_BUILDER ]]; then
      log_error "--yuca-builders: '${b}' is not host:port (plaintext gRPC, so no http:// or https://)" >&2
      return 1
    fi
    [[ $n -eq 1 ]] && first="$b"
    if [[ $n -eq 2 && "$b" == "$first" ]]; then
      log_error "--yuca-builders names the same builder twice: ${b}" >&2
      return 1
    fi
  done
  if [[ $n -lt 1 || $n -gt 2 || "$list" == *,,* || "$list" == ,* || "$list" == *, ]]; then
    log_error "--yuca-builders takes one or two builders, primary first: <host:port>[,<host:port>]" >&2
    return 1
  fi
}

yuca_check_streams() {
  [[ "$1" =~ ^[1-4]$ ]] || { log_error "--yuca-bundle-streams must be 1 to 4: $1" >&2; return 1; }
}

# A release of one build is told from the other, and from a Hexis one, by its tag
yuca_is_fire_tag()  { [[ "$1" == *+fireyuca.* ]]; }
yuca_is_agave_tag() { [[ "$1" == *+agaveyuca.* ]]; }

# yuca_checksums_name <repo> <tag> — the checksum file a release carries:
# fireyuca_26.11.3+fireyuca.1_checksums.txt for v26.11.3+fireyuca.1
yuca_checksums_name() { printf '%s_%s_checksums.txt' "${1##*/}" "${2#v}"; }

# The releases are public, so they are fetched with curl and no GitHub login.
# '+' in a tag has to be written %2B in a URL.
yuca_asset_url() { printf 'https://github.com/%s/releases/download/%s/%s' "$1" "${2//+/%2B}" "${3//+/%2B}"; }

# yuca_download <repo> <tag> <asset> <dir> — echoes the local path of the asset,
# after it has matched the checksum file of its release. Logging goes to stderr
# so the caller's command substitution gets only the path.
yuca_download() {
  local repo="$1" tag="$2" asset="$3" dir="$4" sums
  sums=$(yuca_checksums_name "$repo" "$tag")
  if ! curl --proto '=https' --tlsv1.2 -fsSL -o "${dir}/${asset}" "$(yuca_asset_url "$repo" "$tag" "$asset")" >&2; then
    log_error "Could not download ${asset} from ${repo} release ${tag}" >&2
    return 1
  fi
  if ! curl --proto '=https' --tlsv1.2 -fsSL -o "${dir}/${sums}" "$(yuca_asset_url "$repo" "$tag" "$sums")" >&2; then
    log_error "Release ${tag} of ${repo} has no ${sums} — ${asset} cannot be verified, so it is not used" >&2
    return 1
  fi
  hexis_verify_checksum "$dir" "$asset" >&2 || return 1
  echo "${dir}/${asset}"
}

# yuca_latest_tag <repo> — the newest published release, or nothing
yuca_latest_tag() {
  local tag
  tag=$(curl --proto '=https' --tlsv1.2 -fsSL -m 20 -H 'Accept: application/vnd.github+json' \
          "https://api.github.com/repos/$1/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1) || true
  [[ "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]{0,80}$ ]] || return 1
  printf '%s' "$tag"
}

# yuca_render_fd_table <builders> [bundle streams] — the client's table in a
# Firedancer config. bundle_streams is left to the build's default when not given.
yuca_render_fd_table() {
  local b first=true
  local IFS=,
  printf '\n# The Yuca leader client. The builders are the ones the Yuca team gave for this\n'
  printf '# validator, primary first: plaintext gRPC, outbound TCP, nothing listens.\n'
  printf '[tiles.yucacl]\n    enabled = true\n    builders = [ '
  for b in $1; do
    $first || printf ', '
    printf '"%s"' "$b"
    first=false
  done
  printf ' ]\n'
  [[ -n "${2:-}" ]] && printf '    bundle_streams = %s\n' "$2"
  return 0
}

# yuca_cfg_builders <Firedancer config text> — the builders its [tiles.yucacl]
# names, as "a:port,b:port". Only plain host:port values are passed on.
yuca_cfg_builders() {
  awk '/^[[:space:]]*\[/ { s = ($1 == "[tiles.yucacl]") } s && $1 == "builders" { print; exit }' <<<"$1" \
    | grep -oE '"[^"]*"' | tr -d '"' | grep -E "$RE_YUCA_BUILDER" | paste -sd, - || true
}

# yuca_cfg_streams <Firedancer config text> — its bundle_streams, or nothing
yuca_cfg_streams() {
  awk '/^[[:space:]]*\[/ { s = ($1 == "[tiles.yucacl]") } s && $1 == "bundle_streams" { print $3; exit }' <<<"$1" \
    | grep -xE '[1-4]' || true
}

# yuca_tell_team <identity pubkey> <standby pubkey> <ip> — what the builders
# have to list before a session comes up, as lines for the caller to log.
yuca_tell_team() {
  echo "The builders take sessions only from identities and addresses on their list. Send the Yuca team:"
  echo "  validator identity   ${1:-<staked identity pubkey>}"
  echo "  standby identity     ${2:-<unstaked identity pubkey of this host>}"
  echo "  public IPv4          ${3:-<this host>}"
}
