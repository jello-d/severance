#!/bin/sh
# setup.sh - install / uninstall / audit the severance package in a prefix. The
# SINGLE entry point a consumer or a provisioning layer uses, and the ONLY
# implementation of the install: the `severance install` verb delegates here.
#
#   ./setup.sh install     place the payload, link bin + man, retire the old
#   ./setup.sh uninstall   remove the links, then the payload
#   ./setup.sh check       audit the install
#   ./setup.sh paths       every root this package owns (KIND<TAB>PATH)
#   ./setup.sh deps        the system deps (share/deps), the same in both
#                          modes; `check` probes them and never installs
#   ./setup.sh deps install [runtime|test|optional...]
#                          install the missing ones (default runtime)
#                          with sudo apt-get; `install` offers it
#   ./setup.sh test        run the in-repo test suite (test/run)
#   ./setup.sh version     the packaged version
#   ./setup.sh system-tools  the SHARED commands, one per line, so an
#                          integrator asks this rather than reading disk
#
# install, uninstall, check and paths take `--system` as a second argument:
# the SHARED install, root-owned at /opt/severance, carrying only the
# commands root and the enclave accounts run (SYSTEM_TOOLS). See SYSTEM MODE.
#
# POSIX sh, non-privileged. PREFIX (default ~/.local) and the XDG_* vars
# override every destination, so a test drives it against a scratch dir.
#
# THE INSTALL PLACES A COPY AND NEVER LINKS BACK INTO THE SOURCE (the fleet's
# place-not-link law, 2026-10-01; shared-notes/_install-placement.md). It used
# to leave five ~/.local symlinks pointing into the source tree, and on a
# provisioned box that source is a provisioner's pinned clone in a cache,
# which is re-cloned on every sweep and wiped on demand. So all five were
# dangling links waiting for a cache wipe, and for THIS package that is not a
# cosmetic failure: `work` is the sole sudo entry point, and a boundary
# command that cannot be executed enforces nothing.
#
# WHY bin, lib, libexec, share AND man ALL LIVE INSIDE THE ONE PAYLOAD:
# bin/severance resolves its own real path and reads ../lib and ../share as
# SIBLINGS, which is the one mechanism that makes a checkout, an installed
# payload and a relocated copy all resolve the same way. Splitting them would
# break that invariant, so the nested <payload>/share is kept deliberately.
set -eu

PKG=severance
_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$_root/lib/deps_lib"
# The deps list; SEVERANCE_DEPS_LIST is a TEST seam, so an install test
# does not probe this box's packages.
DEPS_LIST=${SEVERANCE_DEPS_LIST:-$_root/share/deps}

# SYSTEM MODE. Placement is classified PER COMMAND, never per package
# (shared-notes/_install-placement.md): `severance` is run by root (it
# provisions enclave accounts) and BY those accounts, which cannot read the
# login user's home, so it is SHARED: a root-owned tree at /opt/severance,
# published by an integrator as ONE link in /usr/local/bin. `work` is run only
# by the login user and stays in the user install, so no system copy of it can
# ever shadow the live one. `-`, not `:-`, so an integrator can declare that
# nothing is shared: an empty answer is a real answer (hwdp paid for that).
SYSTEM_TOOLS=${SYSTEM_TOOLS-severance}
# Where an integrator PUBLISHES a shared command: one link per command into
# the shared tree. A test seam, like the rest.
SHARED_BIN=${SEVERANCE_SHARED_BIN:-/usr/local/bin}
# _deps_verb deps [install [scope...]]: the list, or installing from it
# (deps_install: what is missing, that root is needed, then sudo apt-get).
# ONE LIST, the same in both modes, so it is dispatched before the --system
# parse. Any other argument is refused with 1: 2 would read as "not adopted".
# The bare list is deps_lines' output: validated (a consumer trusts exit 0),
# continued lines joined, comments dropped.
_deps_verb() {
  if [ "$#" -le 1 ]; then deps_lines < "$DEPS_LIST" || exit 1; exit 0; fi
  [ "$2" = install ] || {
    echo "setup.sh: deps takes only 'install' ('$2'): one list" >&2; exit 1; }
  shift 2
  for _ds; do
    case $_ds in runtime|test|optional) ;;
      *) echo "setup.sh: deps install: no scope '$_ds'" >&2; exit 1 ;; esac
  done
  deps_install "$DEPS_LIST" "$@"; exit
}
[ "${1:-}" != deps ] || _deps_verb "$@"
_sys=0
case ${2:-} in
  '') ;;
  --system) _sys=1 ;;
  *) echo "setup.sh: unknown option '$2'" >&2; exit 2 ;;
esac
if [ "$_sys" = 1 ]; then
  # SEVERANCE_SYS_PREFIX is a TEST seam: the real prefix is root's, and a run
  # aimed at it as anyone else fails here, by name, before touching anything.
  PREFIX=${SEVERANCE_SYS_PREFIX:-/opt/$PKG}
  _bin=$PREFIX/bin _shr=$PREFIX/share
  if [ -z "${SEVERANCE_SYS_PREFIX:-}" ] && [ "$(id -u)" != 0 ]; then
    echo "setup.sh: --system installs to $PREFIX, which is root's: run it" \
      "as root (sudo sh setup.sh ${1:-install} --system)" >&2
    exit 1
  fi
else
  PREFIX=${PREFIX:-$HOME/.local}
  _bin=${XDG_BIN_HOME:-$PREFIX/bin}
  _shr=${XDG_DATA_HOME:-$PREFIX/share}
fi
_man=$_shr/man
_pay=$_shr/$PKG
# THE RETIRED ROOT, named once so install, uninstall and check all act on the
# same spelling instead of each writing it out and drifting.
_oldlib=$PREFIX/libexec/$PKG
RC=0

# Marker contract: the same plain [OK]/[FAIL]/[WARN] strings lib/common_lib
# emits, so a host's check aggregator sees one vocabulary from this package.
# Restated here rather than sourced, because setup.sh is standalone on purpose:
# it is the one entry point a provisioner calls, and a missing lib must never
# be what stops an install.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  _e=$(printf '\033')
  _G="$_e[1;32m"; _R="$_e[1;31m"; _Y="$_e[1;33m"; _O="$_e[0m"
else _G=; _R=; _Y=; _O=; fi
ok()   { printf '  %s[OK]%s   %s\n' "$_G" "$_O" "$1"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$_R" "$_O" "$1"; RC=1; }
warn() { printf '  %s[WARN]%s %s\n' "$_Y" "$_O" "$1"; }

_ln()   { mkdir -p "$(dirname "$2")"; ln -sfn "$1" "$2"; }

# Is <cmd> a SHARED command that an integrator has PUBLISHED, i.e. a link in
# SHARED_BIN pointing outside this user's home? Then the user install must
# not ALSO put it on PATH: a typed command lives on PATH exactly once, and
# the provisioner's dedup removes a ~/.local copy of a published one. A
# shared command that is NOT published is linked here as before, so a box
# without the shared install keeps working.
_published() {   # <cmd>
  case " $SYSTEM_TOOLS " in *" $1 "*) ;; *) return 1 ;; esac
  [ -L "$SHARED_BIN/$1" ] || return 1
  case "$(readlink "$SHARED_BIN/$1")" in "$HOME"/*) return 1 ;; esac
}
# Only ever removes a link we recognise, so an unrelated file at that path, or
# somebody else's link, is left exactly alone.
_rmln() { if [ "$(readlink "$2" 2>/dev/null)" = "$1" ]; then rm -f "$2"; fi; }

# The shipped commands and man pages, discovered rather than listed, so adding
# one to the repo needs no edit here. Bare names by this tree's naming rule (a
# command's name is what you type), so splitting the output on whitespace is
# safe and keeps the callers out of a pipeline subshell, where a `bad` would
# set RC in a child and lose it.
_cmds() {
  for _c in "$_root"/bin/*; do
    if [ -f "$_c" ]; then
      if [ "$_sys" = 1 ]; then
        case " $SYSTEM_TOOLS " in *" ${_c##*/} "*) ;; *) continue ;; esac
      fi
      printf '%s\n' "${_c##*/}"
    fi
  done
}
# Payload-RELATIVE paths (man/man1/severance.1), which is both where the page
# lands inside the payload and, with the leading man/ stripped, where it lands
# under $_man.
_man_pages() {
  for _m in "$_root"/man/man*/*.[0-9]; do
    if [ -e "$_m" ]; then printf '%s\n' "${_m#"$_root"/}"; fi
  done
}

# _payload_stage: build the new payload beside the live one and swap it in.
#
# STAGED AND SWAPPED, never emptied in place. severance is not a long-running
# daemon, but `severance current` and `work` are called from other tools'
# hooks and launchers at arbitrary moments, and emptying the payload first
# would make them UNRUNNABLE for the length of a copy. Two renames is as
# close to atomic as a directory gets.
_payload_stage() {
  _ps_new=$_pay.new
  _ps_old=$_pay.old
  # Expanded and CHECKED before anything is removed, per the standing rule that
  # `rm -rf` never runs against an unexamined value: absolute, nested, and
  # ending in this package's own name, so no empty or surprising PREFIX can
  # aim the delete below at something else.
  case $_pay in
  /*/"$PKG") ;;
  *) bad "refusing to stage a payload at '$_pay'"; return 1 ;;
  esac
  rm -rf -- "$_ps_new" "$_ps_old"
  mkdir -p "$_ps_new" || { bad "could not create $_ps_new"; return 1; }
  for _d in bin lib libexec share man; do
    if [ -d "$_root/$_d" ]; then
      cp -R "$_root/$_d" "$_ps_new/" || { bad "could not copy $_d"; return 1; }
    fi
  done
  # A PARTIAL PAYLOAD IS WORSE THAN NO PAYLOAD, because the commands still
  # install and still run: bin/severance self-locates ../lib, so a copy
  # missing the registry reader produces a severance that cannot answer and
  # a `work` that cannot find its enclaves, at a path that looks installed.
  # Checked
  # before the swap, so a failed copy leaves the live payload untouched.
  for _r in bin/severance bin/work lib/enclave_lib \
            share/units/severance-dockerd@.service libexec/work-session \
            libexec/work-launch \
            share/units/severance-display@.service \
            libexec/severance-display libexec/severance-notify \
            libexec/severance-share-chooser \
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
    if [ ! -e "$_ps_new/$_r" ]; then
      bad "staged payload is missing $_r"
      rm -rf -- "$_ps_new"
      return 1
    fi
  done
  if [ -e "$_pay" ] || [ -L "$_pay" ]; then
    # `mv` on a SYMLINK moves the link, not its target, which is what retires
    # the pre-conversion `$_shr/$PKG -> <source>/share` without ever reaching
    # through it into the source tree.
    mv -- "$_pay" "$_ps_old" || { bad "could not move the old payload"
      return 1; }
  fi
  mv -- "$_ps_new" "$_pay" || {
    bad "could not swap in the new payload"
    if [ -e "$_ps_old" ] || [ -L "$_ps_old" ]; then mv -- "$_ps_old" "$_pay"; fi
    return 1; }
  rm -rf -- "$_ps_old"
}

# _retire_old_layout: a LAYOUT switch removes the layout it replaces. A
# surviving ~/.local/libexec/severance is the two-copies hazard in another
# dress: it is where integrators were once told to find a reader, so leaving
# it means a tool may keep sourcing a copy that no longer moves.
_retire_old_layout() {
  if [ ! -e "$_oldlib" ] && [ ! -L "$_oldlib" ]; then return 0; fi
  case $_oldlib in
  /*/libexec/"$PKG") ;;
  *) warn "not retiring '$_oldlib': unexpected shape"; return 0 ;;
  esac
  rm -rf -- "$_oldlib"
  rmdir "$PREFIX/libexec" 2>/dev/null || :
  echo "$PKG: retired the old layout at $_oldlib"
}

_path_hint() {
  case ":$PATH:" in
  *":$_bin:"*) : ;;
  *) echo "$PKG: NOTE $_bin is not on PATH; add it (e.g. in ~/.profile)" ;;
  esac
}

# What severance does NOT do: wire other tools up to itself. install places
# this package and stops there. It ships no adapter for anyone either: the
# CLI is the contract, and a one-line hook calling it belongs with whoever
# owns the box.
_wiring_hint() {
  echo "$PKG: integrations are NOT wired by install (by design). A"
  echo "  consumer that reads severance drops in its own one-line hook"
  echo "  calling 'severance current'."
}

do_install() {
  # Deps first, before anything is placed: on a terminal the missing ones
  # are installed (sudo asks); off one the command is named and this fails.
  deps_ensure "$DEPS_LIST" "$0" || return 1
  mkdir -p "$_bin" "$_shr"
  _payload_stage || return 1
  for _c in $(_cmds); do
    if [ "$_sys" = 0 ] && _published "$_c"; then
      # Swept, not just skipped: a copy left from before the publish would
      # be the second one on PATH.
      if [ -L "$_bin/$_c" ]; then
        _rmln "$_pay/bin/$_c" "$_bin/$_c"
        echo "$PKG: $_c is published at $SHARED_BIN; dropped $_bin/$_c"
      fi
      continue
    fi
    _ln "$_pay/bin/$_c" "$_bin/$_c"
  done
  for _m in $(_man_pages); do _ln "$_pay/$_m" "$_man/${_m#man/}"; done
  _retire_old_layout
  echo "$PKG: installed to $_pay (+ bin and man links under $PREFIX)"
  if [ "$_sys" = 1 ]; then
    echo "$PKG: SHARED install. Publish each of: $SYSTEM_TOOLS"
    echo "  as ONE link in /usr/local/bin, and drop its ~/.local copy (an"
    echo "  integrator's share step), so it is on PATH exactly once."
    return 0
  fi
  _path_hint
  _wiring_hint
  echo "$PKG: next, as root from the shared install: severance enclave" \
    "add <name> owner=<user>, then severance enclave provision."
}

do_uninstall() {
  for _c in $(_cmds); do
    _rmln "$_pay/bin/$_c" "$_bin/$_c"
    _rmln "$_root/bin/$_c" "$_bin/$_c"       # a pre-conversion install's target
  done
  for _m in $(_man_pages); do
    _rmln "$_pay/$_m" "$_man/${_m#man/}"
    _rmln "$_root/$_m" "$_man/${_m#man/}"
  done
  _retire_old_layout
  if [ -L "$_pay" ]; then
    rm -f -- "$_pay"                 # the pre-conversion share link, not a tree
  elif [ -d "$_pay" ]; then
    # The literal is PRINTED before it is removed, so the exact command that
    # ran is in the output, and the shape is checked first. Same guard as the
    # stage above, for the same reason.
    case $_pay in
    /*/"$PKG") echo "$PKG: removing the payload $_pay"; rm -rf -- "$_pay" ;;
    *) bad "refusing to remove a payload at '$_pay'" ;;
    esac
  fi
  echo "$PKG: removed the links under $PREFIX."
  # A REMOVAL THAT KEPT THINGS MUST SAY SO: enclaves are accounts and homes
  # that no user-level uninstall can or should remove.
  echo "$PKG: KEPT every enclave (its account, home and registry record);"
  echo "  retire one with 'severance forget <enclave>' as root."
}

do_check() {
  echo "== $PKG (package install) =="
  # THE PAYLOAD IS A TREE, NOT A LINK, which is the whole conversion: a symlink
  # here means the install still resolves into a source checkout and dies the
  # moment that checkout moves or is re-cloned.
  if [ -L "$_pay" ]; then
    bad "$_pay is a SYMLINK: this install still depends on a source tree"
  elif [ -d "$_pay" ] && [ -f "$_pay/bin/$PKG" ] && [ -d "$_pay/lib" ] \
      && [ -d "$_pay/share" ]; then
    ok "payload is a self-contained tree ($_pay)"
  else
    bad "no payload tree at $_pay: reinstall severance"
  fi
  # EVERY command, not just the headline one: `work` is the sole sudo entry
  # point, and an install that linked one of the two and reported success is
  # exactly the failure usher's conversion found in itself.
  # A PUBLISHED shared command is expected at SHARED_BIN, NOT here; both is
  # two copies on PATH, which is the failure, not the belt and braces.
  for _c in $(_cmds); do
    if [ "$_sys" = 0 ] && _published "$_c"; then
      if [ -e "$_bin/$_c" ] || [ -L "$_bin/$_c" ]; then
        bad "$_c is on PATH twice: $SHARED_BIN/$_c and $_bin/$_c"
      else
        ok "$_c is shared, published at $SHARED_BIN/$_c"
      fi
    elif [ "$(readlink "$_bin/$_c" 2>/dev/null)" = "$_pay/bin/$_c" ]; then
      ok "bin/$_c links into the payload"
    else
      bad "$_bin/$_c does not link to $_pay/bin/$_c"
    fi
  done
  for _m in $(_man_pages); do
    if [ "$(readlink "$_man/${_m#man/}" 2>/dev/null)" = "$_pay/$_m" ]; then
      ok "${_m##*/} links into the payload"
    else
      bad "$_man/${_m#man/} does not link to $_pay/$_m"
    fi
  done
  # A RETIRED LAYOUT PATH THAT SURVIVED. A FAIL rather than a WARN, unlike
  # mux's equivalent, because this one was a PUBLISHED path: integrators
  # were told to source a reader there, so a surviving copy is a second
  # reader a tool may still be reading.
  if [ -e "$_oldlib" ] || [ -L "$_oldlib" ]; then
    bad "retired layout path survives: $_oldlib (re-run install to drop it)"
  else
    ok "no retired layout path"
  fi
  if [ "$_sys" = 1 ]; then _check_root_owned; fi
  _check_deps
}

# --- deps: share/deps, probed (shared-notes _install-placement.md) ----------
# REPORTS, NEVER INSTALLS: installing is `deps install` (a human) or the
# integrator's engine; a FAIL names that remedy. deps_report (the vendored
# canonical) renders it: a missing runtime dep FAILs naming its package, a
# missing test dep warns, optional ones are counted, not probed.
_check_deps() {
  echo "== $PKG (system deps, share/deps) =="
  deps_report "$DEPS_LIST" '  ' "$0" || RC=1
}

# Root EXECUTES this tree, so nothing in it may be writable by anyone else:
# a user-writable file that root runs is privilege escalation. At a test
# prefix nobody is root, so the assertion says it was not made.
_check_root_owned() {
  if [ -n "${SEVERANCE_SYS_PREFIX:-}" ]; then
    warn "ownership not checked at a test prefix ($PREFIX)"
    return 0
  fi
  _w=$(find "$PREFIX" \( ! -user 0 -o -perm -g+w -o -perm -o+w \) \
    ! -type l -print 2>/dev/null | head -3)
  if [ -z "$_w" ]; then
    ok "$PREFIX is root-owned and not group- or world-writable"
  else
    bad "$PREFIX holds files root runs that others can change: $_w"
  fi
}

# --- paths: the ONE declaration of every root this package owns --------------
# Part of the package contract (the fleet's install-placement rule): one
# declaration feeds the four things that would each otherwise guess, which is
# the argument for a verb over prose: the install audit, a stale-path sweep,
# uninstall saying what it kept, and plain discoverability.
#
# KIND<TAB>PATH per line, two fields, so a consumer can act per KIND (remove a
# payload, never a config) without parsing sentences. Tab-separated because a
# path may contain a space.
#
# EVERY VALUE IS DERIVED from the same expressions the installer and severance
# itself resolve, so a root cannot be renamed in one place and still reported
# from here. A hand-written list would reintroduce exactly that drift.
#
# NO state, cache or runtime root, and no USER config: an enclave's durable
# state is an account, its home and the system registry, all root's, so
# only the SHARED install declares a config root.
do_paths() {
  for _c in $(_cmds); do
    [ "$_sys" = 0 ] && _published "$_c" && continue
    printf 'bin\t%s\n' "$_bin/$_c"
  done
  printf 'payload\t%s\n' "$_pay"
  for _m in $(_man_pages); do printf 'man\t%s\n' "$_man/${_m#man/}"; done
  if [ "$_sys" = 1 ]; then
    printf 'config\t%s\n' "${SEVERANCE_ENCLAVES_DIR:-/etc/$PKG/enclaves}"
    return 0
  fi
}

_U="usage: setup.sh [install|uninstall|check|paths [--system]|deps|test"
_U="$_U|version|system-tools]
       setup.sh deps install [runtime|test|optional...]"
case "${1:-help}" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
  check)     do_check; exit "$RC" ;;
  paths)     do_paths ;;
  system-tools) for _st in $SYSTEM_TOOLS; do printf '%s\n' "$_st"; done ;;
  test)      exec sh "$_root/test/run" ;;
  version)   _v=$(git -C "$_root" describe --tags --always 2>/dev/null || true)
             echo "${_v:-$PKG (unversioned)}" ;;
  -h|--help|help) echo "$_U" ;;
  *) echo "setup.sh: unknown command '${1:-}'" >&2; echo "$_U" >&2; exit 2 ;;
esac
