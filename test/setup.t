#!/bin/sh
# setup.t - setup.sh is the package installer, and what it must produce is a
# PAYLOAD: a self-contained copy at <data>/severance with bin, libexec, share
# and man inside it, plus links from <bin> and <man> INTO it. Nothing under the
# prefix may resolve back into the source tree, which is the whole point of the
# conversion: on a provisioned box the source is a cache clone that is
# re-cloned on every sweep, so a link into it is a dangling `work` and a
# dangling `severance` waiting for a cache wipe.
#
# Driven against a scratch PREFIX with HOME faked for EVERY invocation, not
# only the steps that are about HOME. A sandbox must not depend on the
# installer being correct: this suite's job is to break setup.sh, and the one
# variable that bounds the blast radius of a wrong delete is HOME.
#
# The install assertions `check` makes are made directly below.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init setup

TAB=$(printf '\t')
H=$T/home
mkdir -p "$H"
# The install cases probe NO deps: an empty list (the deps cases use theirs).
ND=$T/no-deps; : > "$ND"

# Each scenario gets its OWN prefix, so none has to clean up after another and
# this file never needs an `rm -rf` of its own against a derived path.
P1=$T/p1 P2=$T/p2 P3=$T/p3 P4=$T/p4

# run <prefix> <verb>...
run() {
  _p=$1; shift
  env -i PATH="/usr/bin:/bin" HOME="$H" PREFIX="$_p" \
    SEVERANCE_DEPS_LIST="${DL:-$ND}" \
    SEVERANCE_SHARED_BIN="${SB:-$T/no-shared-bin}" \
    XDG_BIN_HOME="$_p/bin" XDG_DATA_HOME="$_p/share" \
    XDG_CONFIG_HOME="$H/.config" NO_COLOR=1 sh "$HERE/setup.sh" "$@"
}

# --- install: a payload, and links into it -----------------------------------
run "$P1" install >/dev/null 2>&1 || fail "setup.sh install errored"
PAY=$P1/share/severance

[ -d "$PAY" ] && [ ! -L "$PAY" ] || fail "no payload DIRECTORY at $PAY"
# All four roots, because bin/severance self-locates ../libexec and ../share:
# a payload missing one installs a command that cannot find its own reader.
for _d in bin lib share man; do
  [ -d "$PAY/$_d" ] || fail "payload is missing $_d/"
done
for _f in bin/severance bin/work lib/enclave_lib \
          man/man1/severance.1 share/units/severance-dockerd@.service \
          libexec/work-session libexec/work-launch libexec/severance-display \
          libexec/severance-share-chooser \
          share/units/severance-display@.service libexec/severance-notify \
          share/units/severance-notify-owner@.service \
          share/units/severance-notify-enclave@.service \
          share/wireplumber/scripts/severance-access.lua \
          libexec/severance-pipewire-conf \
          libexec/severance-tray \
          share/units/severance-tray@.service \
          share/units/severance-display-enclave@.service \
          libexec/severance-pulse share/units/severance-pulse@.service \
          libexec/severance-raise share/units/severance-raise@.service \
          libexec/severance-launch share/units/severance-launch@.service \
          share/units/severance-graphical@.target \
          share/wireplumber/wireplumber.conf.d/50-severance-access.conf; do
  [ -e "$PAY/$_f" ] || fail "payload is missing $_f"
done
# COPIES, not links into the source. bin/severance is the one that matters
# most, and one file is enough to prove which mode the stage used.
[ -L "$PAY/bin/severance" ] && fail "the payload's severance is a symlink"
[ -x "$PAY/bin/severance" ] || fail "the payload's severance is not executable"

# BOTH commands, because an install that linked one of the two and reported
# success is the exact failure usher's conversion found in itself. `work` is
# the sole sudo entry point, so a missing link there is a boundary with no door.
for _c in severance work; do
  [ "$(readlink "$P1/bin/$_c")" = "$PAY/bin/$_c" ] \
    || fail "$_c does not link into the payload"
done
[ "$(readlink "$P1/share/man/man1/severance.1")" \
  = "$PAY/man/man1/severance.1" ] \
  || fail "the man page does not link into the payload"

# THE RETIRED ROOT IS NOT CREATED. ~/.local/libexec/severance was the
# PUBLISHED path for the reader, so its absence is the breaking half of this
# change and has to be asserted rather than assumed.
[ -e "$P1/libexec/severance" ] && fail "install recreated the retired libexec"

# --- nothing under the prefix resolves into the source -----------------------
# The law itself, asserted directly rather than inferred from the shape above.
for _l in "$P1/bin/severance" "$P1/bin/work" \
          "$P1/share/man/man1/severance.1" "$PAY"; do
  _rp=$(readlink -f "$_l")
  case $_rp in
    "$HERE"/*) fail "$_l resolves into the source tree ($_rp)" ;;
  esac
done

# --- install configures nothing else -----------------------------------------
# It used to write a git include and a consumer's hook file. Nobody installing
# a work/personal boundary expects it to edit their git config.
[ -e "$H/.gitconfig" ] && fail "install wrote the user's git config"
[ -e "$H/.config/valet-key" ] && fail "install wrote into a consumer's config"
hint=$(run "$P1" install 2>&1) || fail "install (rerun) errored"
case $hint in
  *"NOT wired by install"*) ;;
  *) fail "install did not report that integrations are unwired" ;;
esac

# --- idempotent, and the swap REPLACES rather than merges --------------------
# A copying install re-copies on every provision sweep, so running it twice
# must be exactly running it once. The canary proves the new tree was swapped
# in whole rather than copied over a half-deleted one.
echo canary > "$PAY/CANARY"
run "$P1" install >/dev/null 2>&1 || fail "install over a populated payload"
[ -e "$PAY/CANARY" ] && fail "the swap merged into the old payload"
for _c in severance work; do
  [ "$(readlink "$P1/bin/$_c")" = "$PAY/bin/$_c" ] \
    || fail "$_c link lost on re-install"
done

# --- a pre-conversion install is MIGRATED, not left beside the new one -------
# The state every box is in right now: five symlinks into the source, one of
# them the whole-dir share link that the payload must now occupy. Planted
# exactly as the old installer left it, in its own prefix.
mkdir -p "$P2/bin" "$P2/libexec" "$P2/share/man/man1"
ln -sfn "$HERE/bin/severance" "$P2/bin/severance"
ln -sfn "$HERE/bin/work" "$P2/bin/work"
ln -sfn "$HERE/lib" "$P2/libexec/severance"
ln -sfn "$HERE/share" "$P2/share/severance"
ln -sfn "$HERE/man/man1/severance.1" "$P2/share/man/man1/severance.1"

run "$P2" install >/dev/null 2>&1 || fail "install over the old layout errored"
[ -d "$P2/share/severance" ] && [ ! -L "$P2/share/severance" ] \
  || fail "install did not replace the old share link with a payload"
# Reaching THROUGH the old link instead of replacing it would have written
# into the source tree, which is the gotcha this conversion exists to avoid.
[ -e "$HERE/share/bin" ] && fail "install wrote through the old link into src"
[ -e "$P2/libexec/severance" ] || [ -L "$P2/libexec/severance" ] \
  && fail "install left the retired libexec root in place"
for _c in severance work; do
  [ "$(readlink "$P2/bin/$_c")" = "$P2/share/severance/bin/$_c" ] \
    || fail "$_c still links into the source after install"
done

# --- uninstall removes the payload and both generations of link --------------
run "$P2" uninstall >/dev/null 2>&1 || fail "setup.sh uninstall errored"
[ -e "$P2/share/severance" ] || [ -L "$P2/share/severance" ] \
  && fail "uninstall left the payload behind"
for _c in severance work; do
  [ -e "$P2/bin/$_c" ] || [ -L "$P2/bin/$_c" ] \
    && fail "uninstall left the $_c link"
done
[ -L "$P2/share/man/man1/severance.1" ] && fail "uninstall left the man link"

# It must SAY what it kept: enclaves are accounts and homes, which outlive
# the package entirely.
run "$P3" install >/dev/null 2>&1 || fail "install before the kept-files check"
kept=$(run "$P3" uninstall 2>&1) || fail "uninstall (kept-files) errored"
case $kept in
  *"KEPT every enclave"*"severance forget"*) ;;
  *) fail "uninstall did not say the enclaves survive it: $kept" ;;
esac

# --- uninstall touches only links it placed ----------------------------------
# Somebody else's `work` on PATH, or a real file, must survive: this runs in
# ~/.local/bin, which is shared with every other package on the box.
run "$P4" install >/dev/null 2>&1 || fail "install before the foreign check"
rm -f "$P4/bin/work"; printf '#!/bin/sh\n' > "$P4/bin/work"
run "$P4" uninstall >/dev/null 2>&1 || fail "uninstall (foreign file) errored"
[ -f "$P4/bin/work" ] && [ ! -L "$P4/bin/work" ] \
  || fail "uninstall removed a real file it did not place"

# --- paths declares every root, and DERIVES each one -------------------------
# The contract verb: KIND<TAB>PATH, so a consumer acts per kind without
# parsing prose. Asserted against the scratch prefix, which is what proves the
# values are derived rather than written out by hand.
run "$P1" install >/dev/null 2>&1 || fail "install before the paths check"
p=$(run "$P1" paths) || fail "setup.sh paths errored"
for _w in "payload=$PAY" "bin=$P1/bin/severance" "bin=$P1/bin/work" \
          "man=$P1/share/man/man1/severance.1"; do
  printf '%s\n' "$p" | grep -qxF "${_w%%=*}$TAB${_w#*=}" \
    || fail "paths does not declare: $_w"
done
_rel=$(printf '%s\n' "$p" | while IFS="$TAB" read -r _k _v; do
  case $_v in /*) ;; *) printf '%s\n' "$_k $_v" ;; esac
done)
[ -z "$_rel" ] || fail "paths emitted a relative path: $_rel"
# A user install declares NO config: the group model's records and git
# fragment are gone, and an enclave's state is root's.
printf '%s\n' "$p" | grep -q "^config$TAB" &&
  fail "a user install declares a config root: $p"

# --- SYSTEM MODE: the shared install, per-command ----------------------------
# SEVERANCE_SYS_PREFIX is the test seam for /opt/severance. Only the SHARED
# commands are linked there: `work` is the login user's alone, and a system
# copy of it on PATH would shadow the live one.
S=$T/sys
srun() {
  env -i PATH="/usr/bin:/bin" HOME="$H" SEVERANCE_SYS_PREFIX="$S" \
    SEVERANCE_DEPS_LIST="$ND" \
    NO_COLOR=1 ${ST+"SYSTEM_TOOLS=$ST"} sh "$HERE/setup.sh" "$@"
}
[ "$(srun system-tools)" = severance ] ||
  fail "system-tools did not answer exactly 'severance'"
# An empty declaration is a real answer, not a fallback to the default.
rc=0; out=$(ST= srun system-tools) || rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] ||
  fail "SYSTEM_TOOLS= did not declare nothing shared: rc=$rc '$out'"

srun install --system >/dev/null 2>&1 || fail "install --system errored"
[ -d "$S/share/severance/lib" ] || fail "no payload under the system prefix"
[ "$(readlink "$S/bin/severance")" = "$S/share/severance/bin/severance" ] ||
  fail "bin/severance is not linked into the system payload"
[ -e "$S/bin/work" ] || [ -L "$S/bin/work" ] &&
  fail "work was linked at the SYSTEM prefix; it is user-only"
[ -x "$S/share/severance/bin/work" ] ||
  fail "the system payload lost bin/work (the payload is the whole tree)"
"$S/bin/severance" enclaves >/dev/null 2>&1 ||
  fail "the system-installed severance does not run"

out=$(srun paths --system)
printf '%s\n' "$out" | grep -qx "bin${TAB}$S/bin/severance" ||
  fail "paths --system lacks the severance link: $out"
printf '%s\n' "$out" | grep -q "bin${TAB}.*/work" &&
  fail "paths --system declares work: $out"
printf '%s\n' "$out" | grep -qx "config${TAB}/etc/severance/enclaves" ||
  fail "paths --system does not name the registry: $out"
srun check --system >/dev/null 2>&1 || fail "check --system failed"

srun uninstall --system >/dev/null 2>&1 || fail "uninstall --system errored"
[ -e "$S/share/severance" ] && fail "uninstall --system left the payload"
[ -L "$S/bin/severance" ] && fail "uninstall --system left the link"

rc=0; srun install --bogus >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "an unknown option exited $rc, want 2"
# Aimed at the REAL prefix as a non-root user: refused by name, before
# anything is touched. (Skipped as root, where it would be a real install.)
if [ "$(id -u)" != 0 ]; then
  rc=0; out=$(env -i PATH="/usr/bin:/bin" HOME="$H" \
    sh "$HERE/setup.sh" install --system 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "a non-root --system install exited $rc"
  case $out in *"run it as root"*) ;; *) fail "no reason given: $out" ;; esac
fi

# --- a PUBLISHED shared command is not ALSO linked in the user prefix -------
# Once an integrator publishes /usr/local/bin/severance (here
# SEVERANCE_SHARED_BIN), the provisioner's dedup removes a ~/.local copy, so
# the user install must neither re-create it nor fail its check without it,
# or the publish is rolled back. `work` stays user-only throughout.
P5=$T/p5 SB=$T/ulb
mkdir -p "$SB"
ln -s /opt/severance/bin/severance "$SB/severance"
out=$(run "$P5" install 2>&1) || fail "install with severance published: $out"
[ -e "$P5/bin/severance" ] || [ -L "$P5/bin/severance" ] &&
  fail "a published shared command was linked into the user prefix too"
[ -L "$P5/bin/work" ] || fail "work lost its user link"
# A copy left from before the publish is SWEPT on the next install.
ln -s "$P5/share/severance/bin/severance" "$P5/bin/severance"
out=$(run "$P5" install 2>&1)
case $out in *"published at $SB; dropped $P5/bin/severance"*) ;;
  *) fail "the stale user copy was not swept: $out" ;; esac
[ -L "$P5/bin/severance" ] && fail "the stale user copy survived install"
# check accepts the published layout, and calls both copies a failure.
out=$(run "$P5" check 2>&1) || :
case $out in *"severance is shared, published at $SB/severance"*) ;;
  *) fail "check did not accept the published command: $out" ;; esac
case $out in *"does not link"*) fail "check wants a user link: $out" ;; esac
ln -s "$P5/share/severance/bin/severance" "$P5/bin/severance"
out=$(run "$P5" check 2>&1) || :
case $out in *"severance is on PATH twice"*) ;;
  *) fail "two copies on PATH were not reported: $out" ;; esac
rm -f "$P5/bin/severance"
# paths no longer claims the published command.
run "$P5" paths | grep -q "^bin${TAB}$P5/bin/severance$" &&
  fail "paths claims a command the user install no longer owns"
# A "publish" pointing back into the HOME is not a shared tree: linked.
rm -f "$SB/severance"; ln -s "$H/x/severance" "$SB/severance"
run "$P5" install >/dev/null 2>&1
[ -L "$P5/bin/severance" ] || fail "a home-pointing link counted as published"
unset SB

# --- deps: the list, validated; check probes it and never installs -----------
dn() {   # <list> <args>: setup.sh with that deps list and a bare PATH
  _l=$1; shift
  env -i PATH="$T/dbin" HOME="$H" PREFIX="$P5" SEVERANCE_SHARED_BIN="$T/sb" \
    DEPS_OS_RELEASE="$T/os-release" \
    SEVERANCE_DEPS_LIST="$_l" NO_COLOR=1 /bin/sh "$HERE/setup.sh" "$@"
}
mkdir -p "$T/dbin"
for c in dirname python3 cat sed; do
  ln -s "$(command -v "$c")" "$T/dbin/$c"
done
# The wording is per distro (os-release, and its manager on PATH): pinned
# to an apt one, never the box's. This apt-get is never run.
printf 'ID=ubuntu\nID_LIKE=debian\n' > "$T/os-release"
printf '#!/bin/sh\nexit 1\n' > "$T/dbin/apt-get"; chmod +x "$T/dbin/apt-get"
# The real list: validated and joined, exit 0, with no seam at all.
out=$(env -i PATH=/usr/bin:/bin HOME="$H" sh "$HERE/setup.sh" deps) ||
  fail "setup.sh deps exited non-zero on the shipped list"
[ "$out" = "$(. "$HERE/lib/deps_lib"; deps_lines < "$HERE/share/deps")" ] \
  || fail "deps is not share/deps, validated"
case $out in *'#'*|*'\'*) fail "deps printed a comment or a raw \\: $out" ;;
esac
[ -n "$out" ] || fail "deps printed nothing"
rc=0; out=$(dn "$ND" deps --system 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "deps --system exited $rc, want 1 (one list)"
case $out in *"deps takes only 'install'"*) ;; *) fail "deps --system: $out" ;;
esac
# A bad list exits 1 NAMING the line, never 2 ("not adopted").
for bad in 'runtime cmd sh' 'runtime cmd sh sh extra' 'always cmd sh sh' \
    'runtime exe sh sh' 'runtime gi Gtk sh'; do
  printf '# a comment\n\n%s\n' "$bad" > "$T/bad"
  rc=0; out=$(dn "$T/bad" deps 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "deps on '$bad' exited $rc, want 1"
  case $out in deps:3:*) ;; *) fail "'$bad' was not named: $out" ;; esac
  out=$(dn "$T/bad" check 2>&1) || :
  case $out in *"[FAIL] bad is malformed"*) ;;
    *) fail "check on '$bad': $out" ;; esac
done
# check: a present runtime dep counts; a missing one FAILs naming its pkg,
# or says "not an apt package" for -; a missing test dep only warns; an
# optional one is never probed; a probe without its tool names the tool.
printf '%s\n' 'runtime cmd cat coreutils' 'runtime file /nonexistent.x pkg-a' \
  'runtime cmd no-such-cmd -' 'test cmd no-such-test pkg-t' \
  'optional cmd no-such-opt pkg-o' 'runtime gst fakesink gst-tools' \
  'runtime py no_such_module_x pkg-py' > "$T/mix"
# (Its exit is not asserted: P5's own install checks fail on this PATH.)
out=$(dn "$T/mix" check 2>&1) || :
for w in '[FAIL] missing runtime dep: file /nonexistent.x (install pkg-a)' \
    '[FAIL] missing runtime dep: cmd no-such-cmd (not an apt package' \
    '[WARN] missing test dep: cmd no-such-test (install pkg-t)' \
    '[FAIL] cannot probe gst fakesink: its tool is missing (install gstr' \
    '[FAIL] missing runtime dep: py no_such_module_x (install pkg-py)'; do
  case $out in *"$w"*) ;; *) fail "check did not say '$w': $out" ;; esac
done
case $out in *no-such-opt*) fail "an optional dep was probed: $out" ;; esac
case $out in *"run: $HERE/setup.sh deps install"*) ;;
  *) fail "check's FAIL did not name the remedy: $out" ;; esac
case $out in *"deps present"*) fail "OK over a runtime miss: $out" ;; esac
# All present: counted, with the optional ones.
printf '%s\n' 'runtime cmd cat coreutils' 'optional cmd no-such-opt o' \
  > "$T/allok"
out=$(dn "$T/allok" check 2>&1) || :
case $out in *"[OK]   1 runtime and test deps present; 1 optional not probed"*)
  ;; *) fail "an all-present list: $out" ;; esac
# The verdict: a clean install's check exits 0 on that list and 1 on a
# runtime miss, so the deps section counts in check's exit.
printf '%s\n' 'runtime cmd no-such-cmd pkg' > "$T/miss"
P6=$T/p6; run "$P6" install > /dev/null 2>&1 || fail "install into $P6"
rc=0; DL=$T/allok run "$P6" check > /dev/null 2>&1 || rc=$?
rc2=0; DL=$T/miss run "$P6" check > /dev/null 2>&1 || rc2=$?
[ "$rc:$rc2" = 0:1 ] || fail "check exited $rc (all present), $rc2 (a miss)"
# Test deps alone never fail the check.
printf '%s\n' 'test cmd no-such-test pkg-t' > "$T/tonly"
out=$(dn "$T/tonly" check 2>&1) || :
case $out in
  *"[FAIL] missing"*) fail "a test dep failed check: $out" ;;
  *"[WARN] missing test dep"*) ;;
  *) fail "test-only: $out" ;;
esac
# gi: a present namespace counts and an absent one is missing, when gi is.
if python3 -I -c 'import gi' 2>/dev/null; then
  printf '%s\n' 'runtime gi GLib-2.0 g' 'runtime gi NoSuchNs-9.9 pkg-gi' \
    > "$T/gi"
  out=$(dn "$T/gi" check 2>&1) || :
  case $out in *"missing runtime dep: gi NoSuchNs-9.9 (install pkg-gi)"*) ;;
    *) fail "an absent gi namespace: $out" ;; esac
  printf '%s\n' 'runtime gi GLib-2.0 g' > "$T/gi1"
  out=$(dn "$T/gi1" check 2>&1) || :
  case $out in *"[OK]   1 runtime and test deps present"*) ;;
    *) fail "GLib-2.0 did not count: $out" ;; esac
fi

# --- deps install, and install's deps hook (deps_install, deps_ensure) ------
# One runtime dep, a file the stub apt-get creates; sudo and apt only log.
# The stub sudo resets the environment as the real one does, so the stubs
# carry their paths baked in and a dropped pass-through cannot survive.
mkdir -p "$T/dstub"
printf '#!/bin/sh\necho "apt-get $*" >> %s\nshift\n' "'$T/dlog'" \
  > "$T/dstub/apt-get"
# shellcheck disable=SC2016  # the stub body: it expands when the stub runs
printf '%s\n' 'for p; do : > "'"$T"'/dhave-${p#pkg-}"; done' \
  >> "$T/dstub/apt-get"
# shellcheck disable=SC2016  # the stub body: it expands when the stub runs
printf '%s\n' '#!/bin/sh' 'echo "sudo $*" >> '"'$T/dlog'" \
  'exec env -i PATH="$PATH" HOME="$HOME" "$@"' > "$T/dstub/sudo"
chmod +x "$T/dstub/apt-get" "$T/dstub/sudo"
printf 'runtime file %s pkg-a\n' "$T/dhave-a" > "$T/dlist"
printf '%s\n' '# built from source, see the README' \
  "runtime file $T/dhave-z -" > "$T/dlz"
di() {   # <list> <args>: setup.sh with the stubs first on PATH, off a TTY
  _l=$1; shift
  env -i PATH="$T/dstub:/usr/bin:/bin" HOME="$H" PREFIX="$T/p7" \
    DEPS_OS_RELEASE="$T/os-release" \
    SEVERANCE_DEPS_LIST="$_l" SEVERANCE_SHARED_BIN="$T/no-shared-bin" \
    XDG_BIN_HOME="$T/p7/bin" XDG_DATA_HOME="$T/p7/share" \
    ${DI+"DEPS_INTEGRATOR=$DI"} NO_COLOR=1 sh "$HERE/setup.sh" "$@" \
    < /dev/null
}
for a in 'install bogus' 'install runtime bogus' 'nope'; do
  rc=0; out=$(di "$T/dlist" deps $a 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "deps $a exited $rc, want 1"
done
[ ! -e "$T/dlog" ] || fail "a refused deps verb ran apt: $(cat "$T/dlog")"
di "$T/dlist" deps install > "$T/di.out" 2>&1 \
  || fail "deps install failed: $(cat "$T/di.out")"
[ -e "$T/dhave-a" ] || fail "deps install did not install the missing dep"
grep -qx 'sudo apt-get install pkg-a' "$T/dlog" \
  || fail "deps install was not one sudo apt-get: $(cat "$T/dlog")"
grep -q 'needs root' "$T/di.out" \
  || fail "deps install did not say root is needed: $(cat "$T/di.out")"
# Scopes: a test dep is left alone by default and installed when named.
printf 'test file %s pkg-b\n' "$T/dhave-b" > "$T/dlt"
rm -f "$T/dlog"
di "$T/dlt" deps install > /dev/null 2>&1 || fail "deps install, test list"
[ ! -e "$T/dlog" ] || fail "a default deps install took a test dep"
di "$T/dlt" deps install test > /dev/null 2>&1 \
  || fail "deps install test failed"
[ -e "$T/dhave-b" ] || fail "deps install test did not install the test dep"
# A dep apt cannot provide is named with its comment, and fails.
rc=0; out=$(di "$T/dlz" deps install 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "deps install with a - dep missing exited $rc"
case $out in *"built from source"*) ;;
  *) fail "the - dep's note was not shown: $out" ;; esac
# install, off a terminal: names the command, runs no apt, places nothing.
rm -f "$T/dlog" "$T/dhave-a"
rc=0; out=$(di "$T/dlist" install 2>&1) || rc=$?
[ "$rc" != 0 ] || fail "an install off a terminal with a dep missing passed"
case $out in *'deps install (it needs root'*) ;;
  *) fail "the failed install did not name the command: $out" ;; esac
[ ! -e "$T/dlog" ] || fail "an install off a terminal ran apt"
[ ! -e "$T/p7/share/severance" ] || fail "a failed deps hook placed a payload"
# Under an integrator, or for a - dep alone, a miss only warns.
out=$(DI=drydock di "$T/dlist" install 2>&1) \
  || fail "under an integrator, a missing dep failed the install: $out"
case $out in *'WARNING: missing runtime dep'*) ;;
  *) fail "under an integrator, the miss was not named: $out" ;; esac
[ ! -e "$T/dlog" ] || fail "an install under an integrator ran apt"
out=$(di "$T/dlz" install 2>&1) || fail "a - dep failed the install: $out"
case $out in *'WARNING: missing runtime dep'*) ;;
  *) fail "a missing - dep was not named: $out" ;; esac

pass "payload, links, migration, uninstall, paths, system, published, deps,"\
" deps install"
