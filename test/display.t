#!/bin/sh
# test/display.t - libexec/severance-display, an enclave's RESTRICTED
# display: the enclave's end (`serve`) binds the socket in its OWN runtime
# dir and hands the listening fd over a lease; the owner's end registers it
# through wp_security_context_v1; `client` (and `severance enclave
# display-client`) hands the owner a client connection on it.
#
# The lease protocol, its refusals and its cleanup need no compositor and
# always run. The live half runs a PRIVATE headless wayfire (own ini, own
# runtime dir, no output, nothing shared with a session) with the
# security-context plugin and a deliberately tiny allowlist: through the
# enclave's socket a client must see EXACTLY that list; a plain client sees
# everything. Skipped, saying so, where there is no wayfire with that plugin
# or no wayland-info.
#
# NOT COVERED: the peer-uid checks on both ends. Both ends here run as one
# uid; a second uid needs root (a user namespace maps back to the same one).
set -eu

. "$(dirname "$0")/harness_lib"
harness_init display

H=$HERE/libexec/severance-display
SH=$T/share
ERT=$T/ert                       # the enclave's runtime dir
S=$ERT/wayland-0                 # its display socket
HO=$SH/acme/enclave/display      # the handoff
mkdir -p "$SH/acme/enclave" && mkdir -m 0700 "$ERT"

PIDS=
# Every background process is started with `&` on the command itself, so
# $! is that process; all are killed by pid. The scratch dir is BAKED into
# the trap when it is armed, never expanded at fire time. `|| :` because
# some have exited by then, and in dash a failing command in an EXIT trap
# becomes the script's exit status.
_C="'$T'"
# shellcheck disable=SC2064
trap 'kill $PIDS 2>/dev/null || :; rm -rf '"$_C" EXIT INT TERM

waitfor() {   # <test> <what>
  _i=0
  until eval "$1"; do
    _i=$((_i + 1)); [ "$_i" -lt 100 ] || fail "timed out waiting for $2"
    sleep 0.1
  done
}
ended() {   # <pid> <what>: wait, bounded, for a child to exit; sets rc
  waitfor '[ ! -e /proc/'"$1"' ] ||
    [ "$(cut -d" " -f3 /proc/'"$1"'/stat 2>/dev/null)" = Z ]' "$2"
  rc=0; wait "$1" || rc=$?
}
# systemctl, stubbed: the lease's session bracket is recorded, never sent
# to this box's manager. It fails while $T/sysfail exists.
cat > "$T/systemctl" <<'SHEOF'
#!/bin/sh
echo "$*" >> "${0%/*}/systemctl.log"
[ ! -e "${0%/*}/sysfail" ]
SHEOF
chmod +x "$T/systemctl"
serve() {   # start the enclave's end; sets SP
  # A restart: the old log's "ready" must not answer for the new one.
  rm -f "$T/serve.log"
  env SEVERANCE_SHARE_ROOT="$SH" XDG_RUNTIME_DIR="$ERT" \
    SEVERANCE_SYSTEMCTL="$T/systemctl" "$H" serve acme \
    > "$T/serve.log" 2>&1 &
  SP=$!; PIDS="$PIDS $SP"
  waitfor 'grep -qs ^ready "$T/serve.log"' "the enclave's end"
}
# A lease taken by hand: `lease.py <handoff> <word>` prints the reply, then
# what it was handed, and (for a lease) holds it until stdin closes.
cat > "$T/lease.py" <<'PYEOF'
import array, os, socket, stat, sys
c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
c.connect(sys.argv[1])
c.sendall(sys.argv[2].encode() + b"\n")
fds = array.array("i")
msg, anc, _, _ = c.recvmsg(64, socket.CMSG_SPACE(4 * fds.itemsize))
for _, _, data in anc:
    fds.frombytes(data)
print(msg.decode().strip(), flush=True)
for fd in fds:
    s = socket.socket(fileno=fd)
    print("fd listening=%d" % s.getsockopt(socket.SOL_SOCKET,
                                           socket.SO_ACCEPTCONN), flush=True)
if sys.argv[2] == "lease" and fds:
    sys.stdin.read()
PYEOF
# _bg=1 execs it, so a background call's $! is python, not a dash wrapper
lease() { ${_bg:+exec} python3 -I "$T/lease.py" "$HO" "$@"; }

# --- refusals before anything runs -------------------------------------------
rc=0; "$H" serve Bad_Name > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "serve with a bad enclave name exited $rc, want 2"
rc=0; "$H" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "no arguments exited $rc, want 2"
rc=0; out=$(env SEVERANCE_SHARE_ROOT="$T/none" XDG_RUNTIME_DIR="$ERT" \
  "$H" serve acme 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "serve with no share dir exited $rc"
case $out in *"is the enclave provisioned"*) ;; *) fail "reason: $out" ;; esac
rc=0; out=$(env SEVERANCE_SHARE_ROOT="$T/none" "$H" acme 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "the owner's end with no share dir exited $rc"
case $out in *"is missing or not writable"*) ;; *) fail "reason: $out" ;; esac

# A regular file where the display socket goes is REFUSED, never removed.
: > "$S"
rc=0; timeout 10 env SEVERANCE_SHARE_ROOT="$SH" XDG_RUNTIME_DIR="$ERT" \
  "$H" serve acme > /dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] && [ -f "$S" ] ||
  fail "a plain file at the display socket path: exit $rc"
rm -f "$S"

# The client, with no enclave end to ask.
rc=0; out=$(env SEVERANCE_SHARE_ROOT="$SH" "$H" client acme true 2>&1) ||
  rc=$?
[ "$rc" = 1 ] || fail "client with no enclave end exited $rc"
case $out in *"display service is not running"*) ;;
  *) fail "client with no enclave end: $out" ;; esac

# --- the lease protocol, no compositor ----------------------------------------
# The retired runtime link is replaced at start: an app must fail at once.
ln -s "$SH/acme/wayland-0" "$S"
serve
[ ! -e "$S" ] && [ ! -L "$S" ] || fail "the old runtime link survived serve"
[ "$(stat -c '%F %a' "$HO")" = "socket 660" ] ||
  fail "the handoff is $(stat -c '%F %a' "$HO")"

rc=0; out=$(env SEVERANCE_SHARE_ROOT="$SH" "$H" client acme true 2>&1) ||
  rc=$?
[ "$rc" = 1 ] || fail "client with no lease held exited $rc"
case $out in *"is not open"*) ;; *) fail "client with no lease: $out" ;; esac

mkfifo "$T/hold"
( _bg=1; lease lease ) < "$T/hold" > "$T/lease1.log" 2>&1 &
L1=$!; PIDS="$PIDS $L1"
exec 7> "$T/hold"
waitfor 'grep -qs "^fd" "$T/lease1.log"' "the first lease"
[ "$(head -1 "$T/lease1.log")" = ok ] || fail "lease: $(cat "$T/lease1.log")"
grep -qx 'fd listening=1' "$T/lease1.log" ||
  fail "the lease fd is not listening: $(cat "$T/lease1.log")"
[ "$(stat -c '%F %u %a' "$S")" = "socket $(id -u) 600" ] ||
  fail "the display socket is $(stat -c '%F %u %a' "$S")"
[ "$(lease lease)" = busy ] || fail "a second lease was not refused"
out=$(lease client)
[ "$out" = "ok
fd listening=0" ] || fail "client while leased: $out"
# The lease started the enclave's graphical session, and nothing else.
GS="--user --no-block start severance-graphical@acme.target"
[ "$(cat "$T/systemctl.log")" = "$GS" ] ||
  fail "the lease's systemctl calls: $(cat "$T/systemctl.log")"

# The lease dropped: the socket goes, so the enclave's apps fail at once.
exec 7>&-
ended "$L1" "the lease holder"
waitfor '[ ! -e "$S" ]' "the display socket to go with the lease"
grep -q 'lease ended' "$T/serve.log" || fail "the drop was not said"
# ... and its end stopped it.
waitfor '[ "$(sed -n 2p "$T/systemctl.log")" = \
  "--user --no-block stop severance-graphical@acme.target" ]' \
  "the graphical session to be stopped"

# A systemctl that fails is said, and the display is granted all the same.
: > "$T/sysfail"
lease lease < /dev/null > "$T/lease2.log" 2>&1 || :
[ "$(head -1 "$T/lease2.log")" = ok ] ||
  fail "a lease with systemctl failing: $(cat "$T/lease2.log")"
waitfor 'grep -qs "could not stop severance-graphical@acme.target" \
  "$T/serve.log"' "the failed stop to be said"
grep -q "could not start severance-graphical@acme.target (systemctl exited" \
  "$T/serve.log" || fail "a failed start was not said: $(cat "$T/serve.log")"
rm -f "$T/sysfail"

# A stop removes the handoff (and any display socket).
kill "$SP"
ended "$SP" "the enclave's end to stop"
[ "$rc" = 0 ] || fail "a stopped enclave end exited $rc"
[ ! -e "$HO" ] || fail "the handoff outlived its server"

# --- live, against a private headless wayfire ---------------------------------
WF=${WAYFIRE:-/opt/wayfire/bin/wayfire}
_plug=$(find "${WF%/bin/wayfire}" -name 'libsecurity-context-v1.so' \
  2>/dev/null | head -1)
if [ ! -x "$WF" ] || [ -z "$_plug" ] ||
   ! command -v wayland-info >/dev/null 2>&1; then
  pass "lease protocol and refusals; no compositor checks: no wayfire \
with security-context, or no wayland-info, here"
  exit 0
fi

RUN=$T/run; mkdir -m 0700 "$RUN"
ALLOW="wl_compositor wl_output wl_seat wl_shm xdg_wm_base"
printf '%s\n' '[core]' 'plugins = security-context-v1' 'xwayland = false' \
  '' '[security-context-v1]' \
  "allowed_protocols = $(printf '%s' "$ALLOW" | sed 's/ /, /g')" \
  > "$T/wf.ini"
env -u WAYLAND_DISPLAY -u DISPLAY -u WAYFIRE_SOCKET XDG_RUNTIME_DIR="$RUN" \
  WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 \
  WLR_RENDERER=pixman "$WF" -c "$T/wf.ini" > "$T/wf.log" 2>&1 &
PIDS="$PIDS $!"

WLD= i=0
while [ -z "$WLD" ] && [ "$i" -lt 100 ]; do
  for s in "$RUN"/wayland-*; do [ -S "$s" ] && WLD=${s##*/}; done
  i=$((i + 1)); sleep 0.1
done
[ -n "$WLD" ] || fail "the private wayfire made no socket: $(tail -3 \
  "$T/wf.log")"

owner() {   # start the owner's end; sets OP
  # A restart: the old log's "ready" must not answer for the new one.
  rm -f "$T/owner.log"
  env WAYLAND_DISPLAY="$WLD" XDG_RUNTIME_DIR="$RUN" \
    SEVERANCE_SHARE_ROOT="$SH" "$H" acme > "$T/owner.log" 2>&1 &
  OP=$!; PIDS="$PIDS $OP"
}
names() {   # wayland-info's output on stdin -> sorted interface names
  sed -n "s/.*interface: '\([^']*\)'.*/\1/p" | sort | tr '\n' ' '
}
want=$(printf '%s\n' $ALLOW | sort | tr '\n' ' ')

# The owner's end started FIRST waits for the enclave's, without exiting.
owner
waitfor 'grep -qs "waiting for enclave acme" "$T/owner.log"' "the owner to wait"
serve
waitfor 'grep -qs ^ready "$T/owner.log"' "the owner's end to register"
[ "$(stat -c '%F %u' "$S")" = "socket $(id -u)" ] ||
  fail "the display socket is $(stat -c '%F %u' "$S")"

got=$(env WAYLAND_DISPLAY="$S" XDG_RUNTIME_DIR="$RUN" wayland-info \
  2>/dev/null | names)
[ "$got" = "$want" ] ||
  fail "an enclave client sees '$got', want exactly '$want'"
plain=$(env WAYLAND_DISPLAY="$WLD" XDG_RUNTIME_DIR="$RUN" wayland-info \
  2>/dev/null | names)
case $plain in *wp_security_context_manager_v1*) ;;
  *) fail "the plain client is restricted too: $plain" ;; esac

# The probe the owner runs, by the helper and by the published verb: the
# same restricted view, with no path to the socket at all.
got=$(env -u WAYLAND_DISPLAY SEVERANCE_SHARE_ROOT="$SH" \
  "$H" client acme wayland-info 2>/dev/null | names)
[ "$got" = "$want" ] || fail "client sees '$got', want exactly '$want'"
mkdir "$T/reg"; printf 'owner=%s\n' "$(id -un)" > "$T/reg/acme"
got=$(env -u WAYLAND_DISPLAY SEVERANCE_SHARE_ROOT="$SH" \
  SEVERANCE_ENCLAVES_DIR="$T/reg" "$HERE/bin/severance" enclave \
  display-client acme wayland-info 2>/dev/null | names)
[ "$got" = "$want" ] || fail "display-client sees '$got', want '$want'"

# The owner stopped (systemd sends SIGTERM): the lease drops, the socket goes.
kill "$OP"
ended "$OP" "the owner's end to stop"
waitfor '[ ! -e "$S" ]' "the display socket to go with the owner"

# The enclave's end stopped: the owner's end exits 1 (so systemd restarts
# it), saying so, and the socket goes.
owner
waitfor 'grep -qs ^ready "$T/owner.log"' "the owner's end, again"
kill "$SP"
ended "$OP" "the owner's end to follow the enclave's"
[ "$rc" = 1 ] && grep -q "display service went away" "$T/owner.log" ||
  fail "the enclave's end went: exit $rc: $(cat "$T/owner.log")"
[ ! -e "$S" ] || fail "the display socket outlived both ends"

# A handoff that sends anything but a LISTENING stream socket is refused,
# never registered.
cat > "$T/fake.py" <<'PYEOF'
import array, socket, sys
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(sys.argv[1]); srv.listen(1)
print("ready", flush=True)
c, _ = srv.accept(); c.recv(16)
a, b = socket.socketpair()
c.sendmsg([b"ok\n"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                       array.array("i", [a.fileno()]))])
c.recv(1)
PYEOF
python3 -I "$T/fake.py" "$HO" > "$T/fake.log" 2>&1 &
PIDS="$PIDS $!"
waitfor 'grep -qs ready "$T/fake.log"' "the fake handoff"
owner
ended "$OP" "the owner's end to refuse a connected socket"
[ "$rc" = 1 ] && grep -q "not a listening unix stream" "$T/owner.log" ||
  fail "a connected socket as the lease: exit $rc: $(cat "$T/owner.log")"

pass "lease protocol and refusals; the enclave's own socket sees exactly \
the allowlist, by path and by display-client; each end follows the other"
