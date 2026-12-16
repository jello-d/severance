#!/bin/sh
# test/current.t - `severance current`, the one answer to "which enclave is
# THIS process in", by uid (enclave-of, for another process or a uid, is
# enclaves.t's). The registry is a scratch dir; `id` and `getent` are stubbed
# so this process can stand as an enclave account without one existing.
#
# Nothing outside the scratch dir is read or written.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init current

SEV=$HERE/bin/severance
ED=$T/enclaves
ME=$(id -un)
mkdir -p "$ED" "$T/bin"

# The sudo tripwire: loud, and leaves evidence a later assertion checks.
{ echo '#!/bin/sh'
  echo 'echo "current.t: sudo reached" >&2'
  printf 'touch %s/sudo-called\n' "$T"
  echo 'exit 1'
} > "$T/bin/sudo"
# AS=<uid> makes `id -u` answer that uid; getent knows uid 990 as the
# enclave's account and passes everything else to the real one.
{ echo '#!/bin/sh'
  echo '[ -n "${AS:-}" ] && [ "$*" = -u ] && { echo "$AS"; exit 0; }'
  echo 'exec /usr/bin/id "$@"'
} > "$T/bin/id"
{ echo '#!/bin/sh'
  printf '[ "$1 $2" = "passwd 990" ] &&\n'
  printf '  { echo "%s-acme:x:990:990::/home/%s-acme:/bin/sh"; exit 0; }\n' \
    "$ME" "$ME"
  echo 'exec /usr/bin/getent "$@"'
} > "$T/bin/getent"
chmod +x "$T/bin/sudo" "$T/bin/id" "$T/bin/getent"

sev() {
  env SEVERANCE_ENCLAVES_DIR="$ED" NO_COLOR=1 PATH="$T/bin:$PATH" \
    sh "$SEV" "$@"
}

# --- no enclaves: answered, and the answer is nothing ------------------------
rc=0; out=$(sev current 2>&1) || rc=$?
[ "$rc $out" = "0 " ] || fail "no registry: rc=$rc out='$out', want 0 and ''"

# --- a personal process beside an enclave: still nothing, still exit 0 -------
# Consumers read a non-zero exit as "refuse to act", so "in none" must stay
# exit 0 and silent.
printf 'owner=%s\n' "$ME" > "$ED/acme"
rc=0; out=$(sev current 2>&1) || rc=$?
[ "$rc $out" = "0 " ] || fail "personal process: rc=$rc out='$out'"

# --- the enclave's account: its name ----------------------------------------
rc=0; out=$(AS=990 sev current 2>&1) || rc=$?
[ "$rc $out" = "0 acme" ] || fail "as the account: rc=$rc out='$out'"

# --- a record that does not parse could be this account's: UNANSWERABLE -----
# Reported as "personal" it would be a false negative on the wall.
mv "$ED/acme" "$T/acme.aside"
printf 'owner=%s\nnonsense=1\n' "$ME" > "$ED/acme"
rc=0; AS=990 sev current >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "behind a broken record: rc=$rc, want 2"
mv "$T/acme.aside" "$ED/acme"

# --- argument validation -----------------------------------------------------
# The pid form moved to `enclave-of pid`; a bare number is a usage error.
rc=0; sev current 1 >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "current with an argument: rc=$rc, want 2"
for bad in "" "pid" "pid notapid" "uid -1" "pid 1 2" "1" "1234" "gid 0"; do
  rc=0
  # shellcheck disable=SC2086
  sev enclave-of $bad >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "enclave-of '$bad': rc=$rc, want 2 (usage)"
done

# --- a query NEVER prompts ---------------------------------------------------
[ -e "$T/sudo-called" ] && fail "a query reached sudo"

# --- `context` is retired LOUDLY, not silently aliased -----------------------
rc=0; err=$(sev context resolve 2>&1 >/dev/null) || rc=$?
[ "$rc" = 1 ] || fail "context resolve: got rc=$rc, want 1 (retired)"
case $err in
  *"severance current"*) ;;
  *) fail "context: retirement message does not name the replacement" ;;
esac

# --- severance ships NO adapter for any consumer -----------------------------
# A copy of our own verbs living here for someone else's benefit could only
# go stale, and did. The CLI is the contract.
[ -e "$HERE/share/hooks" ] && fail "severance is shipping an adapter again"
grep -rq "valet" "$HERE/lib" "$HERE/setup.sh" &&
  fail "the package names a specific consumer"

pass "by uid: none, personal, the account, a broken record; never prompts"
