#!/bin/sh
# test/pulse.t - libexec/severance-pulse, the enclave's OWN pulse socket at
# $XDG_RUNTIME_DIR/pulse/native, relayed (bytes and passed fds) to the
# share dir's socket the owner's pipewire-pulse serves.
#
# The relay itself is proved against a stub upstream: refusals, fds in both
# directions, EOF each way, a missing upstream failing fast, a stop. Then,
# where pipewire, pipewire-pulse, wireplumber and the pulse tools exist, a
# PRIVATE PipeWire (own runtime, config and bus under the scratch dir) plays
# and records through it. Skipped, saying so, otherwise.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init pulse

R=$HERE/libexec/severance-pulse
SH=$T/share
ERT=$T/ert                      # the enclave's runtime dir
P=$ERT/pulse/native
UP=$SH/acme/pulse
mkdir -p "$SH/acme" && mkdir -m 0700 "$ERT"

PIDS=
# Every background process is started with `&` on the command itself, so
# $! is that process; all are killed by pid. The scratch dir is BAKED into
# the trap when it is armed. `|| :` because some have exited by then.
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
relay() {   # start the relay; sets RP
  # A restart: the old log's "ready" must not answer for the new one.
  rm -f "$T/relay.log"
  env SEVERANCE_SHARE_ROOT="$SH" XDG_RUNTIME_DIR="$ERT" "$R" acme \
    > "$T/relay.log" 2>&1 &
  RP=$!; PIDS="$PIDS $RP"
  waitfor 'grep -qs ^ready "$T/relay.log"' "the relay"
}
mksock() { python3 -I -c 'import socket,sys
socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$1"; }

# --- refusals ----------------------------------------------------------------
rc=0; "$R" Bad_Name > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "a bad enclave name exited $rc, want 2"
rc=0; out=$(env -u XDG_RUNTIME_DIR "$R" acme 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "no XDG_RUNTIME_DIR exited $rc"
mkdir -m 0700 "$ERT/pulse"
: > "$P"
rc=0; timeout 10 env SEVERANCE_SHARE_ROOT="$SH" XDG_RUNTIME_DIR="$ERT" \
  "$R" acme > /dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] && [ -f "$P" ] || fail "a plain file at the socket: exit $rc"
rm -f "$P"
# A LIVE server already there is another pulse server: refused, untouched.
python3 -I -c 'import socket,sys,time
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1)
print("ready", flush=True); time.sleep(60)' "$P" > "$T/other.log" 2>&1 &
OTHER=$!; PIDS="$PIDS $OTHER"
waitfor 'grep -qs ready "$T/other.log"' "the other server"
rc=0; out=$(timeout 10 env SEVERANCE_SHARE_ROOT="$SH" XDG_RUNTIME_DIR="$ERT" \
  "$R" acme 2>&1) || rc=$?
[ "$rc" = 1 ] || fail "a live server at the socket: exit $rc"
case $out in *"another pulse server"*) ;; *) fail "reason: $out" ;; esac
[ -S "$P" ] || fail "the other server's socket was removed"
kill "$OTHER"; ended "$OTHER" "the other server"
rm -f "$P"
# A STALE socket (bound, nobody listening) is replaced.
mksock "$P"

# --- no upstream: an app fails at once, never hangs --------------------------
relay
[ "$(stat -c '%F %a' "$P")" = "socket 600" ] ||
  fail "the relay socket is $(stat -c '%F %a' "$P")"
out=$(timeout 5 python3 -I -c 'import socket,sys
c = socket.socket(socket.AF_UNIX); c.connect(sys.argv[1]); c.settimeout(3)
print("eof" if c.recv(1) == b"" else "data")' "$P" 2>&1) ||
  fail "a client with no upstream was not closed: $out"
[ "$out" = eof ] || fail "a client with no upstream got: $out"

# --- the stub upstream: bytes, and fds in BOTH directions --------------------
# Per connection: reads "ping" with an fd (a pipe's write end) and writes
# "from-upstream" into it; then sends "pong" with ITS pipe's write end and
# reads what the client wrote there; then echoes until EOF and closes.
cat > "$T/up.py" <<'PYEOF'
import array, os, socket, sys
srv = socket.socket(socket.AF_UNIX); srv.bind(sys.argv[1]); srv.listen(4)
print("ready", flush=True)
c, _ = srv.accept()
fds = array.array("i")
msg, anc, _, _ = c.recvmsg(4, socket.CMSG_SPACE(4 * fds.itemsize))
for _, _, d in anc:
    fds.frombytes(d)
assert msg == b"ping" and len(fds) == 1, (msg, list(fds))
os.write(fds[0], b"from-upstream"); os.close(fds[0])
r, w = os.pipe()
c.sendmsg([b"pong"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                       array.array("i", [w]))])
os.close(w)
print("got " + os.read(r, 64).decode(), flush=True)
while True:
    b = c.recv(4096)
    if not b:
        break
    c.sendall(b)
print("eof", flush=True)
c.close()
PYEOF
python3 -I "$T/up.py" "$UP" > "$T/up.log" 2>&1 &
PIDS="$PIDS $!"
waitfor 'grep -qs ready "$T/up.log"' "the stub upstream"
out=$(timeout 10 python3 -I -c 'import array, os, socket, sys
c = socket.socket(socket.AF_UNIX); c.connect(sys.argv[1])
r, w = os.pipe()
c.sendmsg([b"ping"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                       array.array("i", [w]))])
os.close(w)
print(os.read(r, 64).decode())
fds = array.array("i")
msg, anc, _, _ = c.recvmsg(4, socket.CMSG_SPACE(4 * fds.itemsize))
for _, _, d in anc:
    fds.frombytes(d)
print(msg.decode(), len(fds))
os.write(fds[0], b"from-client"); os.close(fds[0])
c.sendall(b"x" * 200000)
c.shutdown(socket.SHUT_WR)
n = 0
while True:
    b = c.recv(65536)
    if not b:
        break
    n += len(b)
print("echoed", n)' "$P" 2>&1) || fail "the relayed client failed: $out"
[ "$out" = "from-upstream
pong 1
echoed 200000" ] || fail "through the relay: $out"
waitfor 'grep -qs "^eof" "$T/up.log"' "EOF to reach the upstream"
grep -qx 'got from-client' "$T/up.log" ||
  fail "an fd sent back by the upstream did not reach the client: \
$(cat "$T/up.log")"

# More fds in one message than the relay takes (64): the connection is
# dropped, said, rather than a message delivered missing some of them.
python3 -I -c 'import socket,sys,time
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1)
print("ready", flush=True)
c, _ = s.accept(); time.sleep(30)' "$UP.2" > "$T/up2.log" 2>&1 &
PIDS="$PIDS $!"
waitfor 'grep -qs ready "$T/up2.log"' "the second stub upstream"
rm -f "$UP"; ln -s "$UP.2" "$UP"
out=$(timeout 10 python3 -I -c 'import array, os, socket, sys
c = socket.socket(socket.AF_UNIX); c.connect(sys.argv[1])
r, w = os.pipe()
c.sendmsg([b"x"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                    array.array("i", [w] * 70))])
c.settimeout(5)
print("eof" if c.recv(1) == b"" else "data")' "$P" 2>&1) ||
  fail "a message with 70 fds was not dropped: $out"
[ "$out" = eof ] || fail "a message with 70 fds: $out"
grep -q 'more than 64 fds' "$T/relay.log" ||
  fail "dropping a message with 70 fds was not said: $(cat "$T/relay.log")"
rm -f "$UP"

# A stop removes the socket.
kill "$RP"; ended "$RP" "the relay to stop"
[ "$rc" = 0 ] || fail "a stopped relay exited $rc"
[ ! -e "$P" ] || fail "the socket outlived the relay"

# --- live: a private PipeWire plays and records through the relay ------------
for c in pipewire pipewire-pulse wireplumber dbus-daemon pactl pacat \
  parecord; do
  command -v "$c" >/dev/null 2>&1 || {
    pass "relay, fds both ways, EOF, no-upstream, refusals, stop; no live \
pulse: no $c here"; exit 0; }
done
mkdir -m 0700 "$T/run"
mkdir -p "$T/config/pipewire/pipewire-pulse.conf.d" "$T/data" "$T/state" \
  "$T/config/wireplumber/wireplumber.conf.d"
printf 'pulse.properties = { server.address = [ "unix:native" "unix:%s" ] }\n' \
  "$UP" > "$T/config/pipewire/pipewire-pulse.conf.d/90-test.conf"
cat > "$T/config/wireplumber/wireplumber.conf.d/10-private.conf" <<'CONFEOF'
wireplumber.profiles = {
  main = {
    monitor.alsa = disabled
    monitor.alsa-midi = disabled
    monitor.bluez = disabled
    monitor.bluez-midi = disabled
    monitor.v4l2 = disabled
    monitor.libcamera = disabled
  }
}
CONFEOF
rm -f "$UP"
(
  export XDG_RUNTIME_DIR="$T/run" XDG_CONFIG_HOME="$T/config"
  export XDG_DATA_HOME="$T/data" XDG_STATE_HOME="$T/state"
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$T/bus" GIO_USE_VFS=local
  unset PIPEWIRE_REMOTE PULSE_SERVER PIPEWIRE_RUNTIME_DIR
  exec dbus-daemon --session --nofork --address="$DBUS_SESSION_BUS_ADDRESS"
) > /dev/null 2>&1 &
PIDS="$PIDS $!"
waitfor '[ -S "$T/bus" ]' "the private bus"
pw() {   # <daemon>: run it in the private session; _bg=1 execs it
  ${_bg:+exec} env -u PIPEWIRE_REMOTE -u PULSE_SERVER -u PIPEWIRE_RUNTIME_DIR \
    XDG_RUNTIME_DIR="$T/run" XDG_CONFIG_HOME="$T/config" \
    XDG_DATA_HOME="$T/data" XDG_STATE_HOME="$T/state" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$T/bus" GIO_USE_VFS=local "$1"
}
( _bg=1; pw pipewire ) > "$T/pw.log" 2>&1 &
PIDS="$PIDS $!"
waitfor '[ -S "$T/run/pipewire-0" ]' "the private PipeWire"
( _bg=1; pw wireplumber ) > "$T/wp.log" 2>&1 &
PIDS="$PIDS $!"
( _bg=1; pw pipewire-pulse ) > "$T/pp.log" 2>&1 &
PIDS="$PIDS $!"
waitfor '[ -S "$UP" ]' "pipewire-pulse to serve the share socket"
relay
pa() { env -u PIPEWIRE_REMOTE PULSE_SERVER="unix:$P" \
  XDG_RUNTIME_DIR="$T/run" timeout 15 "$@"; }
pa pactl load-module module-null-sink sink_name=sevtest > /dev/null ||
  fail "pactl through the relay failed"
head -c 384000 /dev/zero | pa pacat --raw --device=sevtest ||
  fail "playback through the relay failed"
n=$(pa parecord --raw --device=sevtest.monitor 2>/dev/null |
  head -c 96000 | wc -c)
[ "$n" = 96000 ] || fail "recording through the relay gave $n bytes"

pass "relay, fds both ways, EOF, no-upstream, refusals, stop; a private \
pipewire-pulse plays and records through it"
