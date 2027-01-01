#!/bin/sh
# test/severance.t - the `severance install` VERB, and the retired verbs.
# The install itself is setup.t's; the registry, provisioning and queries
# are enclaves.t, provision.t and current.t.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init severance

SEVROOT=$HERE
SEV=$SEVROOT/bin/severance
RETIRED="list show use init seal runner check validate doctor guard context"

# ============================ INSTALL (standalone) ==========================
# The install itself lives in setup.sh and is covered by setup.t (payload,
# links, migration, uninstall). What belongs HERE is the VERB: `severance
# install` is a spelling of setup.sh, and the one thing that can go wrong with
# a spelling is that it resolves the wrong source.
#
# A valet-key stub so nothing reaches a real one; git is real (via PATH).
IB=$T/ibin; mkdir -p "$IB"
printf '#!/bin/sh\nexit 0\n' > "$IB/valet-key"; chmod +x "$IB/valet-key"
# SEVERANCE_SHARED_BIN is pinned to a dir that holds nothing: on a box
# where severance IS published in /usr/local/bin, an unpinned run would
# (correctly) not link it, and this case would be testing the box. The
# deps list is pinned empty for the same reason: install probes it first.
: > "$T/no-deps"
inst() {   # <home> <verb>
  env -i PATH="$IB:/usr/bin:/bin" HOME="$1" \
    SEVERANCE_SHARED_BIN="$T/no-shared-bin" \
    SEVERANCE_DEPS_LIST="$T/no-deps" "$SEV" "$2"
}
gget() {   # <home> -> the global include.path values
  env -i PATH="$IB:/usr/bin:/bin" HOME="$1" \
    git config --global --get-all include.path 2>/dev/null
}

# From a CHECKOUT the verb reaches setup.sh and installs the payload. HOME is
# the only destination control here (no PREFIX), which is the standalone user's
# path: ~/.local, derived.
H1=$T/h1; mkdir -p "$H1"
inst "$H1" install >/dev/null 2>&1 || fail "install exited non-zero"
PAY1=$H1/.local/share/severance
[ -d "$PAY1" ] && [ ! -L "$PAY1" ] || fail "install: no payload tree"
for _c in severance work; do
  [ "$(readlink "$H1/.local/bin/$_c")" = "$PAY1/bin/$_c" ] \
    || fail "install: $_c does not link into the payload"
done
# The retired root, which is the published path this change moves.
[ -e "$H1/.local/libexec/severance" ] \
  && fail "install: recreated the retired libexec root"

# ...and it touched NOTHING else. These are the two it used to write.
gget "$H1" | grep -q work-context.gen \
  && fail "install wrote an include into the user's git config"
[ -e "$H1/.config/valet-key/context" ] \
  && fail "install wrote into valet-key's config dir"

# It must SAY so rather than leaving the user to wonder why nothing is wired.
hint=$(inst "$H1" install 2>&1) || fail "install (rerun) exited non-zero"
case $hint in
  *"NOT wired by install"*) ;;
  *) fail "install did not report that integrations are unwired" ;;
esac

# idempotent: a second run still leaves a payload and the links.
[ "$(readlink "$H1/.local/bin/severance")" = "$PAY1/bin/severance" ] \
  || fail "install (rerun): link lost"

# THE VERB RUN FROM THE INSTALLED PAYLOAD MUST REFUSE, and this is the whole
# reason the install moved to setup.sh. bin/severance self-locates, which is
# right for finding its own libexec and wrong for finding a SOURCE: from the
# payload the verb's "package root" IS its own destination. While the install
# was five symlinks that was a harmless no-op; now that it copies and swaps, an
# installer pointed at its own output is a tree staged over itself. There is no
# setup.sh in a payload, so the verb says so instead of guessing.
pay_rc=0
env -i PATH="$IB:/usr/bin:/bin" HOME="$H1" "$PAY1/bin/severance" install \
  >/dev/null 2>"$T/payerr" || pay_rc=$?
[ "$pay_rc" = 1 ] || fail "install from the payload: rc=$pay_rc, want 1"
payerr=$(cat "$T/payerr")
case $payerr in
  *"no setup.sh"*"setup.sh install"*) ;;
  *) fail "install from the payload did not name setup.sh: $payerr" ;;
esac
# It refused, so it must not have touched the payload it was aimed at.
[ -d "$PAY1" ] && [ ! -e "$PAY1.new" ] \
  || fail "a refused install still staged over the payload"

# uninstall removes the payload and the links.
inst "$H1" uninstall >/dev/null 2>&1 || fail "uninstall exited non-zero"
[ -e "$PAY1" ] || [ -L "$PAY1" ] && fail "uninstall: left the payload"
[ -L "$H1/.local/bin/severance" ] && fail "uninstall: left the severance link"

# --- no dead code: a defined function must be CALLED ------------------------
# wc_account survived as a definition nobody called after the guard stopped
# resolving through it, and it carried the last hardcoded knowledge of a
# specific tool's PERSONAL directory (~/.claude) with it. Dead code in a
# boundary is worse than dead code elsewhere: it reads as a supported path.
for _f in $(grep -rho '^[a-z_][a-z_0-9]*()' "$SEVROOT/bin" "$SEVROOT/lib" \
            | tr -d '()' | sort -u); do
  # A call is any mention that is not the definition line itself and not a
  # comment. Tests count: a function driven only by the suite is still live.
  _n=$(grep -rho "\b$_f\b" "$SEVROOT/bin" "$SEVROOT/lib" "$SEVROOT/test" \
       | wc -l)
  [ "$_n" -gt 1 ] || fail "dead function (defined, never called): $_f"
done

# --- docs/breaking-changes.md must not outlive the code ---------------------
# It is a migration record, so it ages differently from the man page: its
# claims were true when written and quietly stopped being so. It carried an
# exit code the code no longer returns, and pointed at a share/hooks/ that had
# been deleted, while ALSO stating the corrected exit two paragraphs earlier,
# so it contradicted itself.
BC=$SEVROOT/docs/breaking-changes.md
[ -r "$BC" ] || fail "docs/breaking-changes.md missing"

# The exit it quotes for the retired verb, against what the binary returns.
_rc=0
env -i PATH="/usr/bin:/bin" HOME="$T" \
  "$SEV" context resolve >/dev/null 2>&1 || _rc=$?
grep -q "exits \*\*$_rc\*\*" "$BC" ||
  fail "breaking-changes quotes the wrong exit for 'context' (code: $_rc)"

# It must not present a path the package no longer ships as current. Historical
# mentions are fine; the test is that any path it names either exists or is
# spoken of in the past tense.
for _p in $(grep -o '`share/[a-z/]*`' "$BC" | tr -d '`' | sort -u); do
  [ -e "$SEVROOT/$_p" ] && continue
  grep -q "briefly shipped .$_p" "$BC" ||
    grep -q "^    removed  $_p\b" "$BC" ||
    fail "breaking-changes names a shipped path that does not exist: $_p"
done

# --- no doc may promise something that does not exist -----------------------
# The machine-interface promise read "will not change without a major version
# bump", against a package with no version, no --version, and no way to bump
# one. A stability guarantee nobody can check is not a guarantee; it is a
# sentence. Either carry a version or promise something true.
_has_ver=0
env -i PATH="/usr/bin:/bin" HOME="$T" "$SEV" --version \
  >/dev/null 2>&1 && _has_ver=1
if [ "$_has_ver" = 0 ]; then
  for _d in "$SEVROOT/README.md" "$SEVROOT/man/man1/severance.1" \
            "$SEVROOT/bin/severance" "$SEVROOT/docs/breaking-changes.md"; do
    grep -q "version bump" "$_d" &&
      fail "${_d##*/} promises a version bump, but there is no version to bump"
  done
fi

# --- the MAN PAGE must not present a retired verb as usable -----------------
# --help is already held to the code below; the man page is the other thing an
# integrator reads, and it drifted the same way: it listed `context` under
# COMMANDS as "the discovery seam" long after that verb was retired, and
# quoted the wrong exit code for it. Retirement notes are fine; presenting
# one as a live command is not.
MAN=$SEVROOT/man/man1/severance.1
[ -r "$MAN" ] || fail "man page missing"
for _v in $RETIRED; do
  sed -n '/^\.SH COMMANDS/,/^\.SH /p' "$MAN" | grep -q "^\.BI* $_v\b" &&
    fail "the man page lists the retired '$_v' under COMMANDS"
done

# The exit code it quotes for the retired verb must be the one the code uses.
_rc=0
env -i PATH="/usr/bin:/bin" HOME="$T" \
  "$SEV" context resolve >/dev/null 2>&1 || _rc=$?
grep -q "exits $_rc" "$MAN" ||
  fail "man quotes the wrong exit for the retired verb (code exits $_rc)"

# --- `--help` must not drift from what the code does ------------------------
# Three separate times this session, usage text outlived the behaviour it
# described: it advertised `show --shell` after that was retired, claimed
# `current` "always exits 0" after it grew an error case, and said install
# wires host hooks after it stopped. Docs drifting from behaviour is not
# cosmetic here: usage IS the contract an integrator reads.
help_out=$(env -i PATH="/usr/bin:/bin" HOME="$T" "$SEV" --help 2>&1 || true)

# Nothing retired may be advertised.
for gone in --shell "work check" "work current" "severance context" \
            label work_group profile seal runner doctor guard validate; do
  case $help_out in
    *"$gone"*) fail "--help still advertises the retired '$gone'" ;;
  esac
done

# Every verb the dispatcher accepts is documented, so a reader can find it.
# The RETIRED verbs are the deliberate exception: kept only as a loud error,
# and listing them would invite use.
verbs=$(sed -n '/^case \$cmd in/,/^esac/p' "$SEV" \
        | sed -n 's/^  \([a-z|]*\)).*/\1/p' | tr '|' '\n' | grep -v '^$')
[ -n "$verbs" ] || fail "could not extract the verb list from bin/severance"
for v in $verbs; do
  case " $RETIRED " in *" $v "*) continue ;; esac
  case $help_out in
    *"$v"*) ;;
    *) fail "verb '$v' is dispatched but absent from --help" ;;
  esac
done

# ...and the machine-interface block names the stable contracts.
case $help_out in
  *"machine interface"*) ;;
  *) fail "--help lost the machine-interface section" ;;
esac
for c in current enclave-of enclaves; do
  case $help_out in
    *"machine interface"*"$c"*) ;;
    *) fail "--help does not list '$c' as a stable contract" ;;
  esac
done

# --- the GROUP MODEL's verbs fail CLOSED, saying why -------------------------
# Exit 1, never 2: `guard` was a veto contract in which 2 meant "warn, then
# proceed", so a stale hook must still refuse.
for _v in $RETIRED; do
  _rc=0
  _err=$(env -i PATH="/usr/bin:/bin" HOME="$T" "$SEV" "$_v" x 2>&1 \
    >/dev/null) || _rc=$?
  [ "$_rc" = 1 ] || fail "retired '$_v': rc=$_rc, want 1"
  case $_err in *"retired"*"breaking-changes.md 24"*) ;;
    *) [ "$_v" = context ] ||
         fail "retired '$_v' does not say why: $_err" ;; esac
done

pass "install verb, retired verbs, docs held to the code"
