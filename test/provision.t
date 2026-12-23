#!/bin/sh
# test/provision.t - the privileged enclave verbs (lib/provision_lib), driven
# through the real CLI against a scratch registry. No root is needed or used:
# SEVERANCE_ENCLAVES_DIR is the seam that also lifts the root requirement,
# and `getent` / `id` are stubbed where a case needs an account to exist or
# the caller to look like root.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init provision

SEV=$HERE/bin/severance
ED=$T/enclaves
mkdir -p "$T/bin" "$T/tmp"

# passwd knows alice-acme (the account of a PROVISIONED enclave) only.
cat > "$T/bin/getent" <<'EOF'
#!/bin/sh
[ "$1" = passwd ] || exit 2
case $2 in
  alice-acme|990) echo 'alice-acme:x:990:990::/home/alice-acme:/bin/sh' ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$T/bin/getent"

# TMPDIR is pinned so a scratch dir left behind is visible.
add() {
  env SEVERANCE_ENCLAVES_DIR="$ED" TMPDIR="$T/tmp" PATH="$T/bin:$PATH" \
    sh "$SEV" enclave add "$@"
}

# --- declare, then re-declare unchanged -----------------------------------
out=$(add acme owner=alice 'git_remote_glob=*acme*') ||
  fail "a valid add failed: $out"
case $out in *"declared"*) ;; *) fail "first add did not say declared" ;; esac
[ "$(cat "$ED/acme")" = "$(printf 'owner=alice\ngit_remote_glob=*acme*')" ] ||
  fail "record content wrong: $(cat "$ED/acme")"
[ "$(stat -c %a "$ED/acme")" = 644 ] || fail "record is not 0644"
out=$(add acme owner=alice 'git_remote_glob=*acme*')
case $out in *"current"*) ;; *) fail "an identical add did not say current" ;;
esac

# --- every refusal leaves the record and the scratch dir alone ----------------
before=$(cat "$ED/acme")
refuse() {   # <want rc> <why> <args...>
  _w=$1 _y=$2; shift 2
  rc=0; add "$@" >/dev/null 2>&1 || rc=$?
  [ "$rc" = "$_w" ] || fail "$_y: exit $rc, want $_w"
  [ "$(cat "$ED/acme")" = "$before" ] || fail "$_y: the record changed"
  [ -z "$(ls -A "$T/tmp")" ] || fail "$_y: left $(ls -A "$T/tmp") in TMPDIR"
}
refuse 2 "an unknown key" acme owner=alice colour=red
refuse 2 "no owner" acme 'git_remote_glob=x'
refuse 2 "a bad name" Acme owner=alice
refuse 2 "not key=val" acme owner=alice stray
refuse 2 "no name at all"
# acme's account EXISTS (getent says so), so its owner cannot change.
refuse 1 "an owner change under a live account" acme owner=bob

# ...but an owner change for an enclave with no account yet is fine.
add beta owner=alice >/dev/null
add beta owner=bob >/dev/null || fail "owner change with no account refused"
grep -qx owner=bob "$ED/beta" || fail "beta's owner was not updated"

# --- the record lands in the REGISTRY under any POSIX shell -----------------
# The reader validates the new record by pointing at a scratch dir. Written
# as an assignment prefixed to a function call, that pointer may OUTLIVE the
# call, which would aim the write at the scratch dir and then delete it.
# POSIX leaves it unspecified. Measured: dash, bash (posix or not) and
# busybox drop it; ksh KEEPS it. So ksh is the shell that can see the bug.
if command -v ksh >/dev/null 2>&1; then
  env SEVERANCE_ENCLAVES_DIR="$ED" TMPDIR="$T/tmp" PATH="$T/bin:$PATH" \
    ksh "$SEV" enclave add gamma owner=alice >/dev/null ||
    fail "add under ksh failed"
  [ -f "$ED/gamma" ] || fail "under ksh the record never landed"
else
  echo "provision.t: note: no ksh, the prefix-assignment case is unrun" >&2
fi

# --- privilege ---------------------------------------------------------------
# With the real registry and no root: refused by name, before anything.
if [ "$(id -u)" != 0 ]; then
  rc=0; out=$(env -u SEVERANCE_ENCLAVES_DIR sh "$SEV" enclave add zz \
    owner=alice 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "a non-root add exited $rc"
  case $out in *"run it as root"*) ;; *) fail "no reason: $out" ;; esac
fi
# Looking like ROOT (a stub id) but running this user-owned checkout: refused,
# because root executing a file its user can change is escalation.
cat > "$T/bin/id" <<'EOF'
#!/bin/sh
[ "$1" = -u ] && { echo 0; exit 0; }
exec /usr/bin/id "$@"
EOF
chmod +x "$T/bin/id"
rc=0; out=$(env -u SEVERANCE_ENCLAVES_DIR PATH="$T/bin:$PATH" sh "$SEV" \
  enclave add zz owner=alice 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "root from a user-writable install exited $rc"
case $out in *"not root-owned"*) ;; *) fail "no reason: $out" ;; esac

# --- provision (dry-run): what it would do, and what it refuses -------------
# Every box path points into T. getent knows: the owner alice (shell ksh);
# alice-acme, a system account in its own group (provisioned); alice-reg, a
# REGULAR uid; alice-grp, a system uid whose group is not its own.
cat > "$T/bin/getent" <<'EOF2'
#!/bin/sh
case "$1 $2" in
  "passwd alice") echo 'alice:x:1000:1000::/home/alice:/bin/ksh' ;;
  "passwd alice-acme"|"passwd 990")
    echo 'alice-acme:x:990:990::/home/alice-acme:/bin/ksh' ;;
  "passwd alice-reg") echo 'alice-reg:x:1500:1500::/home/alice-reg:/bin/sh' ;;
  "passwd alice-grp") echo 'alice-grp:x:991:100::/home/alice-grp:/bin/sh' ;;
  "group 990") echo 'alice-acme:x:990:' ;;
  "group 1500") echo 'alice-reg:x:1500:' ;;
  "group 100") echo 'users:x:100:' ;;
  "group video") echo 'video:x:44:carol,alice-acme' ;;
  "group render") echo 'render:x:992:alice-acme' ;;
  *) exit 2 ;;
esac
EOF2
printf 'carol:100000:65536\nother:165536:65536\n' > "$T/subuid"
cp "$T/subuid" "$T/subgid"
mkdir -p "$T/linger" "$T/tmpfiles" "$T/units" "$T/userunits"
printf '#!/bin/sh\n' > "$T/dockerd-rootless.sh"
chmod +x "$T/dockerd-rootless.sh"
printf 'UID_MIN 1000\n' > "$T/login.defs"
# ONE systemctl stub for every case below, defined before the first call
# so nothing queries the real systemd: "inactive / not enabled" unless
# listed. user@990 is alice-acme's running manager; alice-off's docker is
# enabled (for the docker=no case).
cat > "$T/bin/systemctl" <<'EOF2'
#!/bin/sh
case "$1 $2 $3" in
  "is-active --quiet user@990.service") exit 0 ;;
  "is-enabled --quiet severance-dockerd@alice-off.service") exit 0 ;;
esac
# A RETIRED unit still enabled for acme, as a box from before 25 has it.
[ "$*" = "--global is-enabled --quiet severance-runtime@acme.service" ] &&
  exit 0
exit 3
EOF2
chmod +x "$T/bin/systemctl"
prov() {
  env SEVERANCE_ENCLAVES_DIR="$ED" SEVERANCE_DRYRUN=1 TMPDIR="$T/tmp" \
    ${SEV_DEVICE_GROUPS+SEV_DEVICE_GROUPS="$SEV_DEVICE_GROUPS"} \
    SUBUID="$T/subuid" SUBGID="$T/subgid" LINGER_DIR="$T/linger" \
    TMPFILES_DIR="$T/tmpfiles" LOGIN_DEFS="$T/login.defs" \
    SYSTEMD_UNIT_DIR="$T/units" SYSTEMD_USER_UNIT_DIR="$T/userunits" \
    DOCKERD_ROOTLESS="${DRL:-$T/dockerd-rootless.sh}" \
    PATH="$T/bin:$PATH" sh "$SEV" enclave provision "$@"
}
for e in newe reg grp; do printf 'owner=alice\n' > "$ED/$e"; done
printf 'owner=nobody-here\n' > "$ED/orphan"

out=$(prov newe) || fail "provision of a new enclave failed: $out"
want() {   # <fixed string> <why>
  printf '%s\n' "$out" | grep -qF -- "$1" || fail "$2; got: $out"
}
want "dry-run: useradd --system --user-group --create-home --home-dir \
/home/alice-newe --shell /bin/ksh --comment severance enclave newe alice-newe" \
  "the account is not created as a system account with its own group"
want "dry-run: usermod --add-subuids 231072-296607 alice-newe" \
  "the subuid block is not the next free one"
want "dry-run: usermod --add-subgids 231072-296607 alice-newe" \
  "the subgid block is not the next free one"
want "dry-run: loginctl enable-linger alice-newe" "linger is not enabled"
# Device groups: cameras and the GPU render node, by group (decided).
want "dry-run: usermod -aG video alice-newe" "not added to video (cameras)"
want "dry-run: usermod -aG render alice-newe" "not added to render (GPU)"
# A group this box lacks is NAMED, and provisioning carries on.
SEV_DEVICE_GROUPS="video nosuch"
rc=0; out=$(prov newe 2>&1) || rc=$?
unset SEV_DEVICE_GROUPS
[ "$rc" = 0 ] || fail "a missing device group failed provisioning: $out"
want "no 'nosuch' group on this box" "a missing device group was not named"
want "$T/tmpfiles/severance-newe.conf" "the share dir is not declared"
want "dry-run: runuser -u alice-newe" \
  "environment.d is not written AS THE ACCOUNT"
# The screen-share CHOOSER config, also written as the account. The portal
# ROUTING (portals.conf) is the integrator's and severance never writes it.
want "/home/alice-newe/.config/xdg-desktop-portal-wlr config" \
  "the wlroots portal's chooser config is not written"
printf '%s\n' "$out" | grep -q 'xdg-desktop-portal portals.conf' &&
  fail "provision wrote portals.conf, which is the integrator's"
# The stock portals wait for the graphical session: a drop-in for each,
# written as the account in its own systemd user dir.
for _pu in xdg-desktop-portal xdg-desktop-portal-gtk; do
  want "/home/alice-newe/.config/systemd/user/$_pu.service.d \
50-severance.conf" "the $_pu drop-in is not written as the account"
done
# The tray bus: the enclave's end, enabled like the relay.
want "$T/userunits/severance-tray@.service" "the tray unit is not installed"
want "dry-run: systemctl --global enable severance-tray@newe.service" \
  "the tray unit is not enabled"
# The display's enclave end (it binds WAYLAND_DISPLAY=wayland-0 in the
# account's runtime dir).
want "$T/userunits/severance-display-enclave@.service" \
  "the display's enclave-end unit is not installed"
want "dry-run: systemctl --global enable \
severance-display-enclave@newe.service" \
  "the display's enclave-end unit is not enabled"
# The pulse relay: the enclave's own pulse socket.
want "$T/userunits/severance-pulse@.service" \
  "the pulse relay unit is not installed"
want "dry-run: systemctl --global enable severance-pulse@newe.service" \
  "the pulse relay unit is not enabled"
printf '%s\n' "$out" | grep -q 'severance-runtime' &&
  fail "provision installed or enabled the retired runtime unit: $out"
# The enclave's graphical session: a target the display's enclave end
# starts on a lease, so installed but never enabled nor started here, and
# before the first unit whose session is acted on (that reloads it).
want "$T/userunits/severance-graphical@.target" \
  "the graphical session target is not installed"
printf '%s\n' "$out" | grep -q 'systemctl.*severance-graphical' &&
  fail "provision enabled or started the graphical session target: $out"
_gt=$(printf '%s\n' "$out" | grep -n 'userunits/severance-graphical@' |
  head -1 | cut -d: -f1)
_u1=$(printf '%s\n' "$out" | grep -n 'userunits/severance-display@' |
  head -1 | cut -d: -f1)
[ "$_gt" -lt "$_u1" ] ||
  fail "the target (line $_gt) is installed after the units (line $_u1)"
# ORDER: linger starts the user manager at once and a manager reads
# environment.d when it starts, so the file must exist before linger is on.
# The other order was measured live: a session with no enclave environment.
_ew=$(printf '%s\n' "$out" | grep -n 'dry-run: runuser -u alice-newe' |
  head -1 | cut -d: -f1)
_lg=$(printf '%s\n' "$out" | grep -n 'enable-linger alice-newe' | cut -d: -f1)
[ "$_ew" -lt "$_lg" ] ||
  fail "linger (line $_lg) is enabled before environment.d (line $_ew)"
# DOCKER: the template installed from the package's own share/, the
# instance named for the account, and only after linger and the subids.
# (the source is the package's share/, however its path is spelled)
want "share/units/severance-dockerd@.service \
$T/units/severance-dockerd@.service" "the docker unit template is not installed"
want "dry-run: systemctl daemon-reload" "systemd is not reloaded for the unit"
want "dry-run: systemctl enable --now severance-dockerd@alice-newe.service" \
  "the enclave's docker instance is not enabled"
_dk=$(printf '%s\n' "$out" | grep -n 'enable --now severance-dockerd' |
  cut -d: -f1)
[ "$_dk" -gt "$_lg" ] || fail "docker (line $_dk) starts before linger"
# DISPLAY: the user-unit template, rendered for THIS install, enabled
# globally per enclave.
want "$T/userunits/severance-display@.service" \
  "the display unit template is not installed"
want "dry-run: systemctl --global enable severance-display@newe.service" \
  "the enclave's display unit is not enabled"
# The relay: the owner's end and the enclave's end, both enabled; and
# the owner's raise and the enclave's launch service.
for u in severance-notify-owner severance-notify-enclave severance-raise \
  severance-launch; do
  want "$T/userunits/$u@.service" "the $u template is not installed"
  want "dry-run: systemctl --global enable $u@newe.service" \
    "the $u unit is not enabled"
done
# No rootless extras: refused by name rather than a unit that cannot start.
DRL=$T/none
rc=0; prov newe >/dev/null 2>"$T/err" || rc=$?
unset DRL
[ "$rc" = 1 ] && grep -q 'rootless-extras' "$T/err" ||
  fail "a box without rootless docker was not refused: $(cat "$T/err")"

# Already provisioned: nothing is created or allocated again.
grep -q '^alice-acme:' "$T/subuid" || {
  echo 'alice-acme:231072:65536' >> "$T/subuid"
  echo 'alice-acme:231072:65536' >> "$T/subgid"; }
# From before 25: the retired runtime unit's template is placed (and, by
# the stub, its acme instance enabled).
: > "$T/userunits/severance-runtime@.service"
: > "$T/linger/alice-acme"
# Its user manager is RUNNING (the stub says so), so a rewritten
# environment.d must be followed by a reload, or it waits for a reboot.
out=$(prov acme) || fail "provision of a provisioned enclave failed: $out"
want "dry-run: runuser -u alice-acme -- env XDG_RUNTIME_DIR=/run/user/990 \
systemctl --user stop severance-runtime@acme.service" \
  "the retired runtime unit is not stopped in the running session"
want "dry-run: systemctl --global disable severance-runtime@acme.service" \
  "the retired runtime unit is not disabled"
want "dry-run: rm -f $T/userunits/severance-runtime@.service" \
  "the retired runtime template is not removed"
want "dry-run: runuser -u alice-acme -- env XDG_RUNTIME_DIR=/run/user/990 \
systemctl --user daemon-reload" "a running session is not reloaded"
# ... and reloaded AGAIN after the portal drop-ins are written, which
# come after environment.d's reload.
_pw=$(printf '%s\n' "$out" | grep -n 'xdg-desktop-portal-gtk.service.d' |
  tail -1 | cut -d: -f1)
printf '%s\n' "$out" | sed "1,${_pw}d" | sed -n 1p | grep -q \
  'XDG_RUNTIME_DIR=/run/user/990 systemctl --user daemon-reload' ||
  fail "the session is not reloaded after the portal drop-ins: $out"
printf '%s\n' "$out" | grep -E 'dry-run: (useradd|usermod|loginctl)' &&
  fail "an already-provisioned enclave was provisioned again: $out"

# Accounts that are NOT ours are refused, never adopted.
nope() {   # <enclave> <stderr must say> <why>
  rc=0; prov "$1" >/dev/null 2>"$T/err" || rc=$?
  [ "$rc" = 1 ] || fail "$3: exit $rc"
  grep -q "$2" "$T/err" || fail "$3: $(cat "$T/err")"
}
nope reg "a REGULAR account" "a regular-range account of that name"
nope grp "not its own" "an account whose primary group is shared"
nope orphan "is not an account here" "an owner with no account"
# docker=no turns an ENABLED instance off: the record decides.
printf 'owner=alice\ndocker=no\n' > "$ED/off"
out=$(prov off 2>&1) || :
want "dry-run: systemctl disable --now severance-dockerd@alice-off.service" \
  "docker=no left an enabled docker instance running"
rm -f "$ED/newe" "$ED/reg" "$ED/grp" "$ED/orphan"

# --- the renders: who may reach the share dir, and what the session sees ------
# _pv_test_render renders the template named in UNIT_ARG (render() can
# only name a function, so the argument travels in the environment).
render() {   # <enclave> <function>
  env SEV_LIB="$HERE/lib" SEVERANCE_SELF="$SEV" SEVERANCE_ENCLAVES_DIR="$ED" \
    SEVERANCE_SHARE="$HERE/share" \
    PATH="$T/bin:$PATH" sh -c '. "$SEV_LIB/common_lib"
    . "$SEV_LIB/provision_lib"
    _pv_test_render() { _pv_render_unit "$UNIT_ARG"; }
    en_load "$1" && "$2"' _ "$1" "$2"
}
# EVERY user unit is session plumbing: session.slice, never an app's
# per-template slice nor background.slice. The list is provision's own.
_uus=$(env SEV_LIB="$HERE/lib" sh -c '. "$SEV_LIB/common_lib"
  . "$SEV_LIB/provision_lib"; echo $_PV_USER_UNITS')
[ -n "$_uus" ] || fail "no user units listed"
_nslice=0
for _uu in $_uus; do
  ur=$(UNIT_ARG=${_uu%%:*}; export UNIT_ARG; render acme _pv_test_render)
  [ "$(printf '%s\n' "$ur" | grep -c '^Slice=')" = 1 ] &&
    printf '%s\n' "$ur" | grep -qx 'Slice=session.slice' ||
    fail "${_uu%%:*} is not in session.slice: $(printf '%s\n' "$ur" |
      grep '^Slice=' || echo none)"
  _nslice=$((_nslice + 1))
done
[ "$_nslice" = 8 ] || fail "$_nslice user units checked for the slice, want 8"
# Two lines: the owner-served dir, and the enclave-served one inside it
# (setgid, group = the owner's primary gid, 1000 in the stub).
[ "$(render acme _pv_render_share)" = \
  "d /run/severance/acme 0710 alice alice-acme -
d /run/severance/acme/enclave 2710 alice-acme 1000 -" ] ||
  fail "share dir lines wrong: $(render acme _pv_render_share)"
[ "$(render acme _pv_render_parent)" = "d /run/severance 0755 root root -" ] ||
  fail "share parent line wrong"
du=$(render acme _pv_render_display)
printf '%s\n' "$du" | grep -qx \
  "ExecStart=$HERE/libexec/severance-display %i" ||
  fail "the display unit does not run THIS install's helper: $du"
printf '%s\n' "$du" | grep -qF "test -w /run/severance/%i" ||
  fail "the display unit is not limited to the enclave's owner"
printf '%s\n' "$du" | grep -q '@[A-Z_]*@' &&
  fail "an unrendered placeholder survived in the display unit"
for u in severance-notify-owner severance-notify-enclave; do
  ur=$(UNIT_ARG=$u@.service; export UNIT_ARG; render acme _pv_test_render)
  printf '%s\n' "$ur" | grep -q \
    "^ExecStart=$HERE/libexec/severance-notify " ||
    fail "$u does not run THIS install's relay: $ur"
done
ur=$(UNIT_ARG=severance-raise@.service; export UNIT_ARG
  render acme _pv_test_render)
printf '%s\n' "$ur" | grep -q \
  "^ExecStart=$HERE/libexec/severance-raise owner %i" ||
  fail "the raise unit does not run THIS install's owner end: $ur"
printf '%s\n' "$ur" | grep -qF "test -w /run/severance/%i" ||
  fail "the raise unit is not limited to the enclave's owner"
er=$(UNIT_ARG=severance-notify-enclave@.service; export UNIT_ARG
  render acme _pv_test_render)
printf '%s\n' "$er" | grep -qF 'test "$SEVERANCE_ENCLAVE" = "%i"' ||
  fail "the enclave's relay end is not limited to that enclave's account"
xd=$(render acme _pv_render_xdpw)
printf '%s\n' "$xd" | grep -qx "chooser_type=dmenu" ||
  fail "the portal chooser is not a dmenu chooser: $xd"
printf '%s\n' "$xd" | grep -qx \
  "chooser_cmd=$HERE/libexec/severance-share-chooser" ||
  fail "the portal does not run THIS install's chooser: $xd"
env_out=$(render acme _pv_render_env)
for l in SEVERANCE_ENCLAVE=acme WAYLAND_DISPLAY=wayland-0 \
         PULSE_SERVER=unix:/run/user/990/pulse/native \
         PIPEWIRE_REMOTE=/run/severance/acme/pipewire-0 \
  DOCKER_HOST=unix:///run/severance-docker-alice-acme/docker.sock; do
  printf '%s\n' "$env_out" | grep -qx "$l" || fail "environment lacks $l"
done
render off _pv_render_env | grep -q DOCKER_HOST &&
  fail "a docker=no enclave's environment names a DOCKER_HOST"

# No other environment.d file may set severance's names: an integrator's
# file of desktop hints is welcome, one that redefines a socket is not.
# runuser is stubbed to run the reader as us, the home is a scratch dir.
EH=$T/homes/alice-acme/.config/environment.d
mkdir -p "$EH"
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$T/bin/runuser"
chmod +x "$T/bin/runuser"
envck() {
  SEVERANCE_HOME_ROOT=$T/homes; export SEVERANCE_HOME_ROOT
  render acme _pv_check_env_others
  unset SEVERANCE_HOME_ROOT
}
printf 'GDK_BACKEND=wayland\nXCURSOR_SIZE=48\n' > "$EH/40-desktop.conf"
case $(envck) in *"[OK]"*"no other"*) ;;
  *) fail "a hints file with no severance names was refused: $(envck)" ;;
esac
printf 'MOZ_ENABLE_WAYLAND=1\nWAYLAND_DISPLAY=wayland-1\n' \
  > "$EH/60-late.conf"
case $(envck) in *"[FAIL]"*"60-late.conf:WAYLAND_DISPLAY"*) ;;
  *) fail "an override of WAYLAND_DISPLAY was not named: $(envck)" ;;
esac
rm -f "$EH/60-late.conf"

# The portals' drop-ins, checked against the render: missing fails each,
# current passes each. Read as the account (runuser is stubbed above).
portalck() {
  SEVERANCE_HOME_ROOT=$T/homes; export SEVERANCE_HOME_ROOT
  render acme _pv_check_portal_wait
  unset SEVERANCE_HOME_ROOT
}
_pc=$(portalck)
for _pu in xdg-desktop-portal xdg-desktop-portal-gtk; do
  case $_pc in *"[FAIL] $_pu.service drop-in missing"*) ;;
    *) fail "a missing $_pu drop-in passed: $_pc" ;; esac
  _pd=$T/homes/alice-acme/.config/systemd/user/$_pu.service.d
  mkdir -p "$_pd"
  render acme _pv_render_portal_wait > "$_pd/50-severance.conf"
done
_pc=$(portalck)
[ "$(printf '%s\n' "$_pc" | grep -c '\[OK\].*waits for the graphical')" = 2 ] ||
  fail "current portal drop-ins were not both passed: $_pc"
# What it says: wait, in ExecStartPre, for the graphical session, with
# no start timeout (a refused or failed start hangs D-Bus callers instead).
_pr=$(render acme _pv_render_portal_wait)
printf '%s\n' "$_pr" | grep -qx 'TimeoutStartSec=infinity' ||
  fail "the portal drop-in keeps a start timeout: $_pr"
printf '%s\n' "$_pr" | grep -q "^ExecStartPre=/bin/sh -c 'until systemctl \
--user is-active --quiet" || fail "the portal drop-in does not wait: $_pr"
_pw="  graphical-session.target; do sleep 1; done'"
printf '%s\n' "$_pr" | grep -qx "$_pw" ||
  fail "the portal drop-in waits for the wrong thing: $_pr"
printf '%s\n' "$_pr" | grep -qE 'Requisite|ExecCondition' &&
  fail "the portal drop-in refuses rather than waits: $_pr"
# Wired into check, as root.
_o=$PATH; PATH="$T/idbin:$PATH"
SEVERANCE_HOME_ROOT=$T/homes; export SEVERANCE_HOME_ROOT
_cs=$(render acme _pv_check_share 2>&1)
unset SEVERANCE_HOME_ROOT; PATH=$_o
case $_cs in *"xdg-desktop-portal-gtk.service waits for the graphical"*) ;;
  *) fail "check does not look at the portal drop-ins: $_cs" ;; esac
echo '# edited' >> "$_pd/50-severance.conf"
case $(portalck) in *"[FAIL] xdg-desktop-portal-gtk.service drop-in"*) ;;
  *) fail "an edited portal drop-in passed: $(portalck)" ;; esac

# The display, checked as ROOT (the runtime dir is the account's): the
# handoff must be the account's socket; the display socket may be absent (no
# lease) or the account's socket, and a symlink is the retired runtime link.
# A stub id says root; a stub stat reports this test's own files as owned by
# uid 990, the account the getent stub names, which no file here can be.
RU=$T/ru SR=$T/sr
mkdir -p "$RU/990" "$SR/acme/enclave" "$T/idbin"
cat > "$T/idbin/id" <<'EOF2'
#!/bin/sh
[ "$1" = -u ] && { echo 0; exit 0; }
exec /usr/bin/id "$@"
EOF2
cat > "$T/idbin/stat" <<EOF2
#!/bin/sh
_s=\$(/usr/bin/stat "\$@") || exit
printf '%s\n' "\$_s" | sed "s/ $(id -u)\\\$/ \${STAT_AS:-990}/"
EOF2
chmod +x "$T/idbin/id" "$T/idbin/stat"
mksock() { python3 -I -c 'import socket,sys
socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$1"; }
displayck() {
  SEVERANCE_RUN_USER_ROOT=$RU SEVERANCE_SHARE_ROOT=$SR
  export SEVERANCE_RUN_USER_ROOT SEVERANCE_SHARE_ROOT
  _o=$PATH; PATH="$T/idbin:$PATH"
  render acme _pv_check_display
  PATH=$_o; unset SEVERANCE_RUN_USER_ROOT SEVERANCE_SHARE_ROOT
}
case $(displayck) in *"[FAIL]"*"display handoff is 'missing'"*) ;;
  *) fail "a missing handoff was not failed: $(displayck)" ;; esac
mksock "$SR/acme/enclave/display"
case $(displayck) in *"[OK]"*"display handoff served"*) ;;
  *) fail "a served handoff was not accepted: $(displayck)" ;; esac
# A handoff some other uid serves is not the enclave's.
export STAT_AS=1234
case $(displayck) in *"[FAIL]"*"display handoff is 'socket 1234'"*) ;;
  *) fail "a handoff served by another uid passed: $(displayck)" ;; esac
unset STAT_AS
case $(displayck) in *"[OK]"*"display socket closed"*) ;;
  *) fail "no lease was not said as closed: $(displayck)" ;; esac
mksock "$RU/990/wayland-0"
case $(displayck) in *"[OK]"*"display socket open, the account's own"*) ;;
  *) fail "the account's display socket was not accepted: $(displayck)" ;;
esac
rm -f "$RU/990/wayland-0"
ln -s /run/severance/acme/wayland-0 "$RU/990/wayland-0"
case $(displayck) in *"[FAIL]"*"retired runtime link"*) ;;
  *) fail "the retired runtime link was not failed: $(displayck)" ;; esac

# The launch handoff: served, and by the account.
launchck() {
  SEVERANCE_SHARE_ROOT=$SR; export SEVERANCE_SHARE_ROOT
  _o=$PATH; PATH="$T/idbin:$PATH"
  render acme _pv_check_launch
  PATH=$_o; unset SEVERANCE_SHARE_ROOT
}
case $(launchck) in *"[FAIL]"*"launch handoff is 'missing'"*) ;;
  *) fail "a missing launch handoff was not failed: $(launchck)" ;; esac
mksock "$SR/acme/enclave/launch"
case $(launchck) in *"[OK]"*"launch service served"*) ;;
  *) fail "a served launch handoff was not accepted: $(launchck)" ;; esac
export STAT_AS=1234
case $(launchck) in *"[FAIL]"*"launch handoff is 'socket 1234'"*) ;;
  *) fail "a launch handoff served by another uid passed: $(launchck)" ;;
esac
unset STAT_AS

# THE CODE IS PART OF THE RENDER: its last line is the hash of the program
# the unit runs, so new code is a changed unit.
_sum=$(sha256sum < "$HERE/libexec/severance-tray"); _sum=${_sum%% *}
_r=$(UNIT_ARG=severance-tray@.service render acme _pv_test_render)
[ "$(printf '%s\n' "$_r" | tail -1)" = \
  "# code: libexec/severance-tray sha256 $_sum" ] ||
  fail "the tray unit's render does not end with its code's hash: $_r"
# A CURRENT unit is only started in the running session (a no-op when it
# runs); a CHANGED one is restarted, so new code runs now, not at a reboot.
for _u in severance-notify-enclave severance-tray severance-display-enclave
do
  UNIT_ARG=$_u@.service render acme _pv_test_render \
    > "$T/userunits/$_u@.service"
done
echo '# stale' >> "$T/userunits/severance-tray@.service"
out=$(prov acme) || fail "provision with placed units failed: $out"
_ss="dry-run: runuser -u alice-acme -- env XDG_RUNTIME_DIR=/run/user/990 \
systemctl --user"
want "$_ss start severance-notify-enclave@acme.service" \
  "a current unit was not started"
want "$_ss restart severance-tray@acme.service" \
  "a unit whose file changed was not restarted"
printf '%s\n' "$out" | grep -q "restart severance-notify-enclave@acme" &&
  fail "a current unit was restarted: $out"
for _u in severance-notify-enclave severance-tray severance-display-enclave
do rm -f "$T/userunits/$_u@.service"; done

# The enclave's own pulse socket, as root: missing fails, the account's
# socket passes (the stub stat reports this test's files as uid 990).
pulseck() {
  SEVERANCE_RUN_USER_ROOT=$RU; export SEVERANCE_RUN_USER_ROOT
  _o=$PATH; PATH="$T/idbin:$PATH"
  render acme _pv_check_pulse
  PATH=$_o; unset SEVERANCE_RUN_USER_ROOT
}
case $(pulseck) in *"[FAIL]"*"pulse/native is 'missing'"*) ;;
  *) fail "a missing pulse socket was not failed: $(pulseck)" ;; esac
mkdir -p "$RU/990/pulse"; mksock "$RU/990/pulse/native"
case $(pulseck) in *"[OK]"*"pulse socket open, the account's own"*) ;;
  *) fail "the account's pulse socket was not accepted: $(pulseck)" ;; esac
export STAT_AS=1234
case $(pulseck) in *"[FAIL]"*"is 'socket 1234'"*) ;;
  *) fail "a pulse socket another uid owns passed: $(pulseck)" ;; esac
unset STAT_AS

# The retired runtime unit, placed above and enabled by the stub: check
# FAILS while it remains, which provision repairs.
SYSTEMD_USER_UNIT_DIR=$T/userunits; export SYSTEMD_USER_UNIT_DIR
_uc=$(render acme _pv_check_user_units)
case $_uc in *"[FAIL]"*"severance-graphical@.target missing or stale"*) ;;
  *) fail "check passes a missing graphical session target: $_uc" ;; esac
UNIT_ARG=severance-graphical@.target render acme _pv_test_render \
  > "$T/userunits/severance-graphical@.target"
case $(render acme _pv_check_user_units) in
  *"[OK]"*"severance-graphical@.target current"*) ;;
  *) fail "check fails a current graphical session target" ;; esac
rm -f "$T/userunits/severance-graphical@.target"
unset SYSTEMD_USER_UNIT_DIR
case $_uc in *"[FAIL]"*"severance-runtime@.service is retired but present"*)
  ;; *) fail "check passes a retired template still present: $_uc" ;; esac
case $_uc in *"[FAIL]"*"severance-runtime@acme.service is retired but"*) ;;
  *) fail "check passes a retired unit still enabled: $_uc" ;; esac
rm -f "$T/userunits/severance-runtime@.service"

# The portal ROUTING is the integrator's file; check asserts only that every
# portals config the enclave has sends ScreenCast to wlr, since which one
# the frontend reads depends on XDG_CURRENT_DESKTOP.
PD=$T/homes/alice-acme/.config/xdg-desktop-portal
mkdir -p "$PD"
routeck() {
  SEVERANCE_HOME_ROOT=$T/homes; export SEVERANCE_HOME_ROOT
  render acme _pv_check_portal_route
  unset SEVERANCE_HOME_ROOT
}
case $(routeck) in *"[FAIL]"*"no portals config"*) ;;
  *) fail "no portals config was not reported: $(routeck)" ;; esac
printf '%s\n' '[preferred]' default=gtk \
  org.freedesktop.impl.portal.ScreenCast=wlr > "$PD/portals.conf"
printf '[preferred]\norg.freedesktop.impl.portal.ScreenCast = wlr\n' \
  > "$PD/wayfire-portals.conf"
case $(routeck) in *"[OK]"*"portals.conf"*) ;;
  *) fail "two agreeing configs were refused: $(routeck)" ;; esac
printf '[preferred]\norg.freedesktop.impl.portal.ScreenCast=hyprland\n' \
  > "$PD/wayfire-portals.conf"
case $(routeck) in *"[FAIL]"*"wayfire-portals.conf"*) ;;
  *) fail "a config routing ScreenCast elsewhere was not named: $(routeck)" ;;
esac
rm -f "$T/bin/runuser"
rm -f "$ED/off"

# The TEMPLATE itself: who it runs as, and where its socket lives. %i, the
# RAW instance, because %I would turn the '-' in alice-acme into a '/'.
U=$HERE/share/units/severance-dockerd@.service
for l in 'User=%i' 'Group=%i' 'RuntimeDirectory=severance-docker-%i' \
         'RuntimeDirectoryMode=0700' 'Delegate=yes' \
         'Environment=XDG_RUNTIME_DIR=/run/severance-docker-%i'; do
  grep -qx "$l" "$U" || fail "the docker unit lacks '$l'"
done
grep -q 'native.cgroupdriver=cgroupfs' "$U" ||
  fail "the docker unit does not pin the cgroupfs driver"
grep -v '^#' "$U" | grep -q '%I' && fail "the docker unit uses %I"

# --- forget an enclave: retire keeps the data, purge does not ----------------
# The home root is moved into T (SEVERANCE_HOME_ROOT), so the KEEP path, the
# one that matters most, is exercised against a real directory.
HR=$T/home; mkdir -p "$HR/alice-acme"; : > "$HR/alice-acme/work-file"
fgt() {
  env SEVERANCE_ENCLAVES_DIR="$ED" SEVERANCE_HOME_ROOT="$HR" \
    SEVERANCE_SHARE_ROOT="$T/run" TMPDIR="$T/tmp" \
    SUBUID="$T/subuid" SUBGID="$T/subgid" LINGER_DIR="$T/linger" \
    TMPFILES_DIR="$T/tmpfiles" \
    SYSTEMD_UNIT_DIR="$T/units" LOGIN_DEFS="$T/login.defs" \
    SYSTEMD_USER_UNIT_DIR="$T/userunits" \
    PATH="$T/bin:$PATH" ${DRY+SEVERANCE_DRYRUN=1} ${GONE+GONE=$GONE} \
    sh "$SEV" forget "$@"
}
# A share dir with its sockets present, so the unshare step runs.
mkdir -p "$T/run/acme/enclave"
DRY=1; out=$(fgt acme) || fail "forget (dry) failed: $out"
# Every socket that lives there goes, the PipeWire one (the integrator's,
# in severance's dir) and the enclave-served tray bus included, then both
# directories: a leftover makes the rmdir fail and the dir outlive forget.
for f in pulse relay raise pipewire-0 pipewire-0.lock enclave/tray-bus \
  enclave/display enclave/launch; do
  printf '%s\n' "$out" | grep -q "^dry-run: rm -f .*$T/run/acme/$f" ||
    fail "forget does not remove $f from the share dir"
done
want "dry-run: rmdir $T/run/acme/enclave" "forget leaves the enclave/ dir"
want "dry-run: rmdir $T/run/acme" "forget leaves the share dir"
rmdir "$T/run/acme/enclave" "$T/run/acme"
want "dry-run: loginctl disable-linger alice-acme" "linger not turned off"
want "dry-run: mv $HR/alice-acme $HR/alice-acme.retired-" \
  "the home is not RETIRED (kept) by default"
want "dry-run: chown -R root:root $HR/alice-acme.retired-" \
  "the retired home is not taken away from the freed uid"
want "dry-run: userdel alice-acme" "the account is not removed"
for u in severance-display severance-notify-owner severance-notify-enclave \
  severance-tray severance-display-enclave severance-pulse severance-raise \
  severance-launch severance-runtime
do
  want "dry-run: systemctl --global disable $u@acme.service" \
    "forget leaves $u enabled"
done
_dd=$(printf '%s\n' "$out" |
  grep -n 'disable --now severance-dockerd@alice-acme' | cut -d: -f1)
_ud=$(printf '%s\n' "$out" | grep -n 'dry-run: userdel' | cut -d: -f1)
[ -n "$_dd" ] && [ "$_dd" -lt "$_ud" ] ||
  fail "forget does not stop the enclave's docker before userdel"
want "record kept" "the record should survive a plain forget"
printf '%s\n' "$out" | grep -q 'userdel -r' &&
  fail "a plain forget deleted the home (userdel -r)"
out=$(fgt acme --purge) || fail "forget --purge (dry) failed: $out"
want "dry-run: userdel -r alice-acme" "purge does not delete the home"
want "dry-run: rm -f $ED/acme" "purge does not remove the record"

# A name that is no enclave is refused by name; two names are a usage error.
rc=0; out=$(fgt nosuch 2>&1) || rc=$?
case "$rc $out" in "1 "*"no such enclave: nosuch"*) ;;
  *) fail "forget of an unknown name: rc=$rc '$out'" ;; esac
rc=0; fgt acme other >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "forget with two names: rc=$rc, want 2"

# THE REAL PATH, stubbed: the account is gone only when passwd says so.
unset DRY
for c in loginctl chown groupdel; do
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/$c"; done
printf '#!/bin/sh\nexit 1\n' > "$T/bin/pgrep"
printf '#!/bin/sh\n[ -n "$GONE" ] && : > "$GONE"\nexit 0\n' > "$T/bin/userdel"
chmod +x "$T/bin"/*
# getent answers "absent" for alice-acme once the GONE marker exists.
mv "$T/bin/getent" "$T/bin/getent.real"
cat > "$T/bin/getent" <<EOF2
#!/bin/sh
[ -e "$T/gone" ] && [ "\$2" = alice-acme ] && exit 2
exec "$T/bin/getent.real" "\$@"
EOF2
chmod +x "$T/bin/getent"
rc=0; out=$(fgt acme 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "forget exited $rc with the account still there"
case $out in *"FAILED to remove account alice-acme"*) ;;
  *) fail "a surviving account was not named: $out" ;; esac
# ...and NOTHING MOVED: the home is still where the account says it is, so
# the forget can be re-run. (It used to be retired before userdel.)
[ -f "$HR/alice-acme/work-file" ] ||
  fail "a failed forget had already moved the home away"
ls "$HR" | grep -q 'retired' && fail "a failed forget retired the home"
GONE=$T/gone
rc=0; out=$(fgt acme 2>&1) || rc=$?
unset GONE
[ "$rc" = 0 ] || fail "forget failed after userdel worked: $out"
case $out in *"removed account alice-acme"*) ;; *) fail "$out" ;; esac
ls "$HR" | grep -q '^alice-acme\.retired-' ||
  fail "the retired home is not there: $(ls "$HR")"
[ -f "$HR"/alice-acme.retired-*/work-file ] ||
  fail "the retired home lost its contents"
[ -f "$ED/acme" ] || fail "a plain forget removed the record"

# --- the docker template exists exactly while some enclave wants it ---------
# Left behind once by a run that predated docker teardown, and noticed only
# because it was in the way. Now purging the LAST docker enclave removes it,
# and check names a stray one.
rm -f "$ED/beta" "$ED/gamma"
cp "$HERE/share/units/severance-dockerd@.service" "$T/units/"
for u in severance-display severance-notify-owner severance-notify-enclave
do : > "$T/userunits/$u@.service"; done
: > "$T/userunits/severance-graphical@.target"
printf 'owner=alice\n' > "$ED/delta"         # docker defaults to yes
DRY=1; out=$(fgt acme --purge 2>&1) || fail "purge (dry) failed: $out"
printf '%s\n' "$out" | grep -q "rm -f $T/units/severance-dockerd@" &&
  fail "the template was removed while delta still wants docker"
rm -f "$ED/delta"
out=$(fgt acme --purge 2>&1) || fail "purge (dry) failed: $out"
want "dry-run: rm -f $T/units/severance-dockerd@.service" \
  "purging the last docker enclave left the template"
for u in severance-display severance-notify-owner severance-notify-enclave
do
  want "dry-run: rm -f $T/userunits/$u@.service" \
    "purging the last enclave left the $u template"
done
want "dry-run: rm -f $T/userunits/severance-graphical@.target" \
  "purging the last enclave left the graphical session target"
unset DRY
# Only a docker=no enclave left (the dry purge removed nothing for real).
rm -f "$ED/acme"
printf 'owner=alice\ndocker=no\n' > "$ED/quiet"
out=$(env SEVERANCE_ENCLAVES_DIR="$ED" SYSTEMD_UNIT_DIR="$T/units" \
  SYSTEMD_USER_UNIT_DIR="$T/userunits" \
  PATH="$T/bin:$PATH" NO_COLOR=1 sh "$SEV" enclave check 2>&1) || :
want "present, but no enclave wants docker" "check missed a stray template"
# Each way a named enclave cannot be loaded gets its own verdict: a missing
# record once read "record does not parse".
printf 'owner=alice\nnonsense=1\n' > "$ED/broken"
out=$(env SEVERANCE_ENCLAVES_DIR="$ED" SYSTEMD_UNIT_DIR="$T/units" \
  SYSTEMD_USER_UNIT_DIR="$T/userunits" PATH="$T/bin:$PATH" NO_COLOR=1 \
  sh "$SEV" enclave check nosuch broken Bad_Name 2>&1) || :
want "[FAIL] nosuch: no such enclave (no record)" "a missing record"
want "[FAIL] broken: record does not parse" "a broken record"
want "[FAIL] Bad_Name: not an enclave name" "a malformed name"
printf '%s\n' "$out" | grep -q 'nosuch: record does not parse' &&
  fail "a missing record still reads as unparseable"
rm -f "$ED/broken"

pass "add, provision, renders, forget, docker template lifecycle, privilege"
