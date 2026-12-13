#!/bin/sh
# test/work.t - behavioral test for bin/work's ARGUMENT GRAMMAR:
#
# conventions: allow -- the dashes in the grammar below are work's OWN
# end-of-options separator, the syntax under test, not punctuation.
#   work | work enter [profile] | work run [profile] -- CMD ...
#
# The property under test is that nothing is ever GUESSED. work is the sole
# sudo entry point, so a word it fails to classify used to fall through to the
# re-exec and HANG with no TTY. The grammar removes the guess, and this test
# holds it there.
#
# `sudo` is stubbed, and reaching it is the SIGNAL rather than a failure: a
# well-formed invocation SHOULD reach the re-exec (that is work doing its job,
# and the stub stops it before anything privileged happens), while a malformed
# one must be rejected with usage BEFORE sudo is touched. The stub records each
# call so both directions are assertable.
#
# Nothing outside the scratch dir is read or written.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init work

WORK=$HERE/bin/work
WCLIB=$HERE/lib/work-context_lib
PG=$T/pg
mkdir -p "$PG" "$T/bin"

# The sudo stub: records the attempt and its argv, then fails so nothing
# privileged runs and `exec` cannot escape the test.
{ echo '#!/bin/sh'
  printf 'printf "%%s\\n" "$*" >> %s/sudo-argv\n' "$T"
  echo 'exit 97'
} > "$T/bin/sudo"
chmod +x "$T/bin/sudo"

work() {
  rm -f "$T/sudo-argv"
  env -u WORK_PROFILE -u WORK_REEXEC -u WC_CONFIG \
    SEVERANCE_LIB="$WCLIB" WC_PROFILES_DIR="$PG" \
    WC_DEFAULT_FILE="$T/default" PATH="$T/bin:$PATH" \
    SEVERANCE_ENCLAVES_DIR="$T/enclaves" ${SSP+SEVERANCE_SYS_PREFIX=$SSP} \
    sh "$WORK" "$@"
}
sudo_reached() { [ -e "$T/sudo-argv" ]; }

# THE READER COMES FROM THE PACKAGE AND NOWHERE ELSE. A relocated copy of
# bin/work with no lib/ beside it must fail loud naming the path it wanted,
# even with a reader planted at every retired spelling, including an
# integrator's ~/lib/work shim, which bin/work used to fall back to.
RH=$T/rh; RW=$T/relocated/bin/work
mkdir -p "$RH/.local/libexec/severance" "$RH/lib/work" "${RW%/*}"
cp "$WORK" "$RW"
for f in .local/libexec/severance/work-context_lib \
  lib/work/work-context_lib lib/work/work-context.sh; do
  printf 'echo PLANTED; exit 98\n' > "$RH/$f"
done
rc=0
out=$(env -u SEVERANCE_LIB HOME="$RH" sh "$RW" run -- true 2>&1) || rc=$?
case "$rc $out" in
  "1 "*"reader is missing ($T/relocated/bin/../lib/work-context_lib)"*) ;;
  *) fail "a missing reader: rc=$rc '$out'" ;; esac
# ...and the same copy WITH lib/ beside it resolves it from there.
mkdir -p "$T/relocated/lib"
cp "$WCLIB" "$T/relocated/lib/"
rc=0
out=$(env -u SEVERANCE_LIB HOME="$RH" WC_PROFILES_DIR="$PG" \
  SEVERANCE_ENCLAVES_DIR="$T/none" sh "$RW" run -- true 2>&1) || rc=$?
case $out in *PLANTED*|*"reader is missing"*)
  fail "the reader beside work was not used: rc=$rc '$out'" ;; esac

mkprof() { printf 'work_group=%s\nwork_dir=/tmp/wk-%s\n' "$2" "$1" > "$PG/$1"; }

# A group we do NOT hold, so work always takes the acquire-then-re-exec path
# and never runs a real session.
NONE=severance-no-such-group
mkprof alpha "$NONE"

# --- well-formed forms reach the re-exec -------------------------------------
# rc 97 is the stub's, proving work got all the way to `exec sudo`.
for form in "" "enter" "enter alpha"; do
  rc=0
  # shellcheck disable=SC2086
  work $form >/dev/null 2>&1 || rc=$?
  [ "$rc" = 97 ] || fail "work ${form:-(bare)}: rc=$rc, want 97 (reached sudo)"
  sudo_reached || fail "work ${form:-(bare)}: did not reach the re-exec"
done

# conventions: allow -- `work run -- CMD` is severance's own CLI separator,
# so these assertion messages quote the signature under test
rc=0; work run -- echo hi >/dev/null 2>&1 || rc=$?
[ "$rc" = 97 ] || fail "work run -- CMD: rc=$rc, want 97"
rc=0; work run alpha -- echo hi >/dev/null 2>&1 || rc=$?
[ "$rc" = 97 ] || fail "work run alpha -- CMD: rc=$rc, want 97"

# --- the re-exec forwards a NORMALISED argv, not the user's words ------------
# The profile travels in WORK_PROFILE, so re-parsing on the other side cannot
# reach a different answer than this pass did.
work run alpha -- npm test >/dev/null 2>&1 || true
argv=$(cat "$T/sudo-argv")
case $argv in
  *"WORK_PROFILE=alpha"*) ;;
  *) fail "re-exec: profile not forwarded in WORK_PROFILE: $argv" ;;
esac
case $argv in
  *"run -- npm test") ;;
  *) fail "re-exec: argv not normalised to 'run -- CMD': $argv" ;;
esac
work enter alpha >/dev/null 2>&1 || true
case $(cat "$T/sudo-argv") in
  *enter) ;;
  *) fail "re-exec: enter not normalised: $(cat "$T/sudo-argv")" ;;
esac

# --- malformed forms are rejected BEFORE sudo --------------------------------
# This is the property the old grammar lacked: an unclassifiable word became a
# command and fell through to a TTY-less sudo prompt.
for bad in \
  "npm" \
  "npm test" \
  "alpha" \
  "enter alpha extra" \
  "run" \
  "run alpha" \
  "run npm test" \
  "run --" \
  "enter --" \
  "bogusverb"; do
  rc=0
  # shellcheck disable=SC2086
  work $bad >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "work $bad: rc=$rc, want 2 (usage)"
  sudo_reached && fail "work $bad: reached sudo instead of printing usage"
done

# `work alpha` deserves its own note: it names a REAL profile, and under the
# old grammar that made it an enter. It is now a usage error, because the
# profile slot follows a verb. This is the deliberate breaking change.
rc=0; work alpha >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "work <profile> should be usage now, got rc=$rc"

# --- usage goes to stderr, never stdout --------------------------------------
out=$(work bogusverb 2>/dev/null) || true
[ -z "$out" ] || fail "usage leaked to stdout: '$out'"
err=$(work bogusverb 2>&1 >/dev/null) || true
case $err in
  *"usage: work"*) ;;
  *) fail "no usage on stderr for an unknown verb: '$err'" ;;
esac

# --- the query verbs are GONE from work --------------------------------------
# They moved to `severance current`. work must not answer them, and must not
# silently treat them as a profile or a command either.
for gone in "check" "current" "check 1" "current 1"; do
  rc=0
  # shellcheck disable=SC2086
  work $gone >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "work $gone: rc=$rc, want 2 (verb removed)"
  sudo_reached && fail "work $gone: reached sudo"
done

# --- a missing profile on a multi-profile box fails loud, never guesses ------
mkprof beta "$NONE"
rc=0; work >/dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] || fail "bare work with 2 profiles and no default: rc=$rc, want 1"
sudo_reached && fail "bare work with an unresolved profile reached sudo"

# ...and naming one resolves it.
rc=0; work enter beta >/dev/null 2>&1 || rc=$?
[ "$rc" = 97 ] || fail "work enter beta: rc=$rc, want 97 (resolved, re-exec'd)"

# A DEFAULT MARKER DOES NOT CHOOSE for work: with two targets the name is
# required whatever `severance use` says, and the refusal lists them.
echo alpha > "$T/default"
rc=0; out=$(work 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "bare work with 2 profiles AND a default: rc=$rc, want 1"
sudo_reached && fail "bare work let the default marker choose"
case $out in *"(alpha beta)"*) ;; *) fail "refusal lists no names: $out" ;;
esac
# conventions: allow -- work's own separator, quoted from the grammar
rc=0; work run -- true >/dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] || fail "work run with no name and 2 profiles: rc=$rc, want 1"
rm -f "$T/default"
# ...but INSIDE a group session the session's own profile answers, so a
# nested bare work stays where it is rather than refusing.
rc=0
env -u WORK_REEXEC -u WC_CONFIG WORK_PROFILE=beta \
  SEVERANCE_LIB="$WCLIB" WC_PROFILES_DIR="$PG" WC_DEFAULT_FILE="$T/default" \
  PATH="$T/bin:$PATH" SEVERANCE_ENCLAVES_DIR="$T/enclaves" \
  sh "$WORK" >/dev/null 2>&1 || rc=$?
[ "$rc" = 97 ] || fail "nested bare work in a session refused: rc=$rc"

# --- work knows NOTHING about the box's shell framework ----------------------
# A session's environment (PATH, toolchain managers, history) is the ENCLAVE's
# business, set in its .workrc, which both paths source. work used to hardcode
# ~/lib/load_helper_funcs and call env_load/sh_history_start by name, one
# provisioner's private dotfile convention baked into the boundary, and not
# even a public tool. It also made a standalone box's interactive session fail
# outright, because the rc emitted that source line unconditionally.
#
# Asserted against the SOURCE because the interactive rc needs a TTY to
# exercise: this is a guard against reintroduction, which is the actual risk.
for sym in load_helper_funcs env_load sh_history_start nvm tfenv; do
  grep -n "$sym" "$WORK" | grep -qv '^[0-9]*: *#' && {
    grep -n "$sym" "$WORK" | grep -v '^[0-9]*: *#' >&2
    fail "bin/work references the box shell framework: $sym"
  }
done

# Both paths must still source the enclave's own rc: that IS the seam that
# replaced it, so losing it would strand every session with a bare environment.
[ "$(grep -c '\.workrc' "$WORK")" -ge 2 ] ||
  fail "bin/work no longer sources .workrc in both paths"

# --- ENCLAVES: entered AS the account, through sudo -i ------------------------
# An enclave lives in the registry; getent knows its account (uid 990). The
# helper comes from the SHARED install (SEVERANCE_SYS_PREFIX, the test seam).
ME=$(id -un)
mkdir -p "$T/enclaves" "$T/sys/share/severance/libexec"
printf 'owner=%s\n' "$ME" > "$T/enclaves/acme"
{ echo '#!/bin/sh'
  printf '[ "$1 $2" = "passwd %s-acme" ] &&\n' "$ME"
  printf '  { echo "%s-acme:x:990:990::/home/%s-acme:/bin/sh"; exit 0; }\n' \
    "$ME" "$ME"
  echo 'exec /usr/bin/getent "$@"'
} > "$T/bin/getent"
printf '#!/bin/sh\necho "SESSION $*"\n' \
  > "$T/sys/share/severance/libexec/work-session"
chmod +x "$T/bin/getent" "$T/sys/share/severance/libexec/work-session"
SSP=$T/sys

# No TTY and no cached sudo: refused by name; sudo is never asked to prompt.
rc=0; work enter acme </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] || fail "enclave entry with no TTY: rc=$rc, want 1"

# No TTY, `work run`: POLKIT. A pkexec stub stands FIRST on PATH for every
# case below (the real one would raise a real prompt on the desktop), and
# records its argv and exits with the status in $T/pkx-rc.
LA=$T/sys/share/severance/libexec/work-launch
printf '#!/bin/sh\nexit 0\n' > "$LA"
chmod +x "$LA"
{ echo '#!/bin/sh'
  printf 'printf "%%s\\n" "$*" > %s/pkexec-argv\n' "$T"
  printf 'exit "$(cat %s/pkx-rc)"\n' "$T"
} > "$T/bin/pkexec"
chmod +x "$T/bin/pkexec"
pk() {   # <pkexec status> -> sets rc and err for `work run acme -- make test`
  echo "$1" > "$T/pkx-rc"; rm -f "$T/pkexec-argv"
  rc=0; err=$(work run acme -- make test </dev/null 2>&1 >/dev/null) || rc=$?
}
pk 0
[ "$rc" = 0 ] || fail "a polkit launch that started: rc=$rc ($err)"
[ "$(cat "$T/pkexec-argv")" = "--user $ME-acme $LA acme -- make test" ] ||
  fail "pkexec argv: '$(cat "$T/pkexec-argv")'"
# An app id rides through to the launcher, which names the unit with it.
echo 0 > "$T/pkx-rc"; rm -f "$T/pkexec-argv"
rc=0
err=$(work run acme --app-id org.example.Chat -- chat </dev/null 2>&1 \
  >/dev/null) || rc=$?
[ "$rc" = 0 ] || fail "a launch with an app id: rc=$rc ($err)"
want="--user $ME-acme $LA acme --app-id org.example.Chat -- chat"
[ "$(cat "$T/pkexec-argv")" = "$want" ] ||
  fail "pkexec argv with an app id: '$(cat "$T/pkexec-argv")'"
# A missing, empty or option-like id is a usage error, never "no id": a
# caller's unset variable must not quietly name the unit after argv[0].
for bad in "acme --app-id -- chat" "acme --app-id -x -- chat" \
  "acme --app-id x chat" "--app-id"; do
  rm -f "$T/pkexec-argv"; rc=0
  # shellcheck disable=SC2086
  work run $bad </dev/null >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && [ ! -e "$T/pkexec-argv" ] ||
    fail "work run $bad: rc=$rc, want a usage error"
done
rc=0; work run acme --app-id '' -- chat </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "an empty app id: rc=$rc, want 2"
# The only sudo call is the `-n` probe for cached credentials.
[ -z "$(grep -v '^-n ' "$T/sudo-argv" 2>/dev/null)" ] ||
  fail "a polkit launch also went to sudo: $(cat "$T/sudo-argv")"
# Dismissed (126): the human said no, so exit 126 and NO terminal fallback,
# which a launcher keys on the phrase.
pk 126
[ "$rc" = 126 ] || fail "a dismissed prompt: rc=$rc, want 126"
case $err in *"no terminal to authenticate on"*)
  fail "a dismissed prompt printed the fallback phrase: $err" ;; esac
# Nobody could be asked (127: no agent, or authentication failed): the
# phrase, so the launcher falls back to a terminal.
pk 127
case "$rc $err" in "1 "*"no terminal to authenticate on"*) ;;
  *) fail "polkit unavailable: rc=$rc '$err'" ;; esac
# No launcher in the shared install: refused by phrase, pkexec never asked.
rm -f "$LA"
pk 0
case "$rc $err" in "1 "*"no terminal to authenticate on"*) ;;
  *) fail "no launcher: rc=$rc '$err'" ;; esac
[ -e "$T/pkexec-argv" ] && fail "pkexec was asked without a launcher"
printf '#!/bin/sh\nexit 0\n' > "$LA"; chmod +x "$LA"
# ENTER never goes to polkit: an interactive shell needs a terminal.
echo 0 > "$T/pkx-rc"; rm -f "$T/pkexec-argv"
rc=0; work enter acme </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/pkexec-argv" ] ||
  fail "enter with no TTY went to polkit (rc=$rc)"
rm -f "$T/bin/pkexec"
# Cached credentials (`sudo -n` succeeds): entry reaches sudo -i.
{ echo '#!/bin/sh'
  echo '[ "$1" = -n ] && exit 0'
  printf 'printf "%%s\\n" "$*" >> %s/sudo-argv\n' "$T"
  echo 'exit 97'
} > "$T/bin/sudo"
chmod +x "$T/bin/sudo"
want="-iu $ME-acme $T/sys/share/severance/libexec/work-session"
rc=0; work enter acme </dev/null >/dev/null 2>&1 || rc=$?
[ "$rc" = 97 ] || fail "enclave entry did not reach sudo: rc=$rc"
[ "$(cat "$T/sudo-argv")" = "$want" ] ||
  fail "enclave entry argv: '$(cat "$T/sudo-argv")', want '$want'"
case $(cat "$T/sudo-argv") in *SSH_AUTH_SOCK*|*WAYLAND*|*DISPLAY*)
  fail "enclave entry forwarded a personal session resource" ;; esac
rc=0; work run acme -- make test </dev/null >/dev/null 2>&1 || rc=$?
# RUN must not go through a login shell (`-i` re-parses the command and
# leaves `$` unescaped, so the enclave's shell would expand it first).
wantr="-H -u $ME-acme -- $T/sys/share/severance/libexec/work-session"
[ "$(cat "$T/sudo-argv")" = "$wantr make test" ] ||
  fail "enclave run argv: '$(cat "$T/sudo-argv")', want '$wantr make test'"
# Bare `work` with an enclave of mine AND a profile, no default: it asks.
rc=0; out=$(work </dev/null 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "bare work with an enclave AND a profile: rc=$rc"
case $out in *"name one"*) ;; *) fail "no reason given: $out" ;; esac
sudo_reached && fail "bare work guessed and reached sudo"
# ...and with only the enclave, bare `work` enters it.
mkdir -p "$T/aside"; mv "$PG/alpha" "$PG/beta" "$T/aside/"
rc=0; work </dev/null >/dev/null 2>&1 || rc=$?
[ "$(cat "$T/sudo-argv" 2>/dev/null)" = "$want" ] ||
  fail "bare work with one enclave did not enter it: rc=$rc"
mv "$T/aside/alpha" "$T/aside/beta" "$PG/"
# Declared but not provisioned (no account): refused by name.
printf 'owner=%s\n' "$ME" > "$T/enclaves/gamma"
rc=0; out=$(work enter gamma </dev/null 2>&1) || rc=$?
case "$rc $out" in "1 "*"not provisioned"*) ;; *) fail "gamma: $rc $out" ;;
esac
# A shared install that is not there is refused by name. Pointed at a dir
# that cannot exist, not at the real /opt/severance, which a provisioned box
# HAS (this case once read the box and broke the day it was published).
SSP=$T/no-shared-install
rc=0; out=$(work enter acme </dev/null 2>&1) || rc=$?
unset SSP
case "$rc $out" in "1 "*"shared install is missing"*) ;;
  *) fail "no shared install: $rc $out" ;; esac

pass
