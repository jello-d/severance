#!/bin/sh
# test/raise.t - libexec/severance-raise and `severance raise`: an enclave
# asks the login user's side to raise one of ITS OWN windows, by pid chain,
# spending the click's activation token.
#
# The compositor is a fake (python, wayfire's IPC framing): list-views from
# a JSON file, and xdg-activation/activate-view logging what it was asked
# and answering as $T/act says (ok, a method stock wayfire lacks, or a
# coded refusal). View pids are real processes started here, so the owner's
# /proc uid check sees them as the "enclave account" (this uid; the share
# dir's enclave/ is this test's, so the enclave uid is too). Another
# account's process is a fake /proc entry (SEVERANCE_PROC_ROOT) that links
# to a root-owned dir, because a test jail holds no such process. NOT
# covered: the SO_PEERCRED refusal of a foreign uid, which needs a second
# account. The real compositor method is
# wayfire-mods' and its live test there.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init raise

R=$HERE/libexec/severance-raise
SEV=$HERE/bin/severance
SH=$T/share
WF=$T/wf.sock
mkdir -p "$SH/acme/enclave" "$T/bin" "$T/enclaves"
ME=$(id -un)
MYUID=$(id -u)
[ "$MYUID" -gt 0 ] || fail "run as root: /usr would be the enclave's"
[ "$(stat -c %u /usr)" != "$MYUID" ] || fail "/usr is this test's own uid"

PIDS=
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

# --- the fake compositor ------------------------------------------------------
cat > "$T/fakewf" <<'PY'
import json, os, socket, struct, sys
path, views, act, log = sys.argv[1:5]
s = socket.socket(socket.AF_UNIX); s.bind(path); s.listen(4)
print("ready", flush=True)
def rd(c, n):
    b = b""
    while len(b) < n:
        k = c.recv(n - len(b))
        if not k:
            raise EOFError
        b += k
    return b
while True:
    c, _ = s.accept()
    try:
        while True:
            req = json.loads(rd(c, struct.unpack("=i", rd(c, 4))[0]))
            m = req["method"]
            if m == "window-rules/list-views":
                out = json.load(open(views))
            elif m == "xdg-activation/activate-view":
                with open(log, "a") as f:
                    f.write("%s %s\n" % (req["data"]["id"],
                                         req["data"]["token"]))
                mode = open(act).read().strip()
                if mode == "ok":
                    out = {"result": "ok"}
                elif mode == "nomethod":
                    out = {"error": "No such method found!"}
                else:
                    out = {"error": "token spent", "code": mode}
            else:
                out = {"error": "No such method found!"}
            body = json.dumps(out).encode()
            c.sendall(struct.pack("=i", len(body)) + body)
    except EOFError:
        c.close()
PY
python3 -I "$T/fakewf" "$WF" "$T/views.json" "$T/act" "$T/act.log" \
  > "$T/wf.log" 2>&1 &
PIDS="$PIDS $!"
waitfor 'grep -qs ready "$T/wf.log"' "the fake compositor"
echo ok > "$T/act"

sleep 300 & S1=$!; PIDS="$PIDS $S1"
sleep 300 & S2=$!; PIDS="$PIDS $S2"

views() {   # <python list expression over S1, S2>
  python3 -I -c 'import json, sys
S1, S2 = int(sys.argv[1]), int(sys.argv[2])
def v(i, pid, inst="acme", eng="severance", mapped=True):
    return {"id": i, "pid": pid, "mapped": mapped, "role": "toplevel",
            "security-context": {"sandbox-engine": eng, "instance-id": inst}}
json.dump(eval(sys.argv[3]), open(sys.argv[4], "w"))' \
    "$S1" "$S2" "$1" "$T/views.json"
}

ask() {   # <pid>...: as the enclave; sets rc and out
  rc=0
  out=$(env SEVERANCE_SHARE_ROOT="$SH" XDG_ACTIVATION_TOKEN="${TOK-tok1}" \
    timeout 20 "$R" ask acme "$@" 2>&1) || rc=$?
}
raised() {   # <what> <want "id token" or empty>
  _got=$(cat "$T/act.log" 2>/dev/null || :)
  [ "$_got" = "$2" ] || fail "$1: the compositor was asked '$_got', want '$2'"
  rm -f "$T/act.log"
}

# --- usage and the enclave's own refusals ------------------------------------
rc=0; "$R" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "no arguments exited $rc, want 2"
rc=0; "$R" ask Bad_Name 1 > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "a bad enclave name exited $rc, want 2"
ask
[ "$rc" = 2 ] || fail "no pids exited $rc, want 2"
ask 12x
[ "$rc" = 2 ] || fail "a bad pid exited $rc, want 2"
TOK= ask "$S1"
[ "$rc" = 2 ] && case $out in *XDG_ACTIVATION_TOKEN*) ;; *) false ;; esac ||
  fail "no token: exit $rc: $out"
TOK='a b' ask "$S1"
[ "$rc" = 2 ] || fail "a token with a space exited $rc, want 2"
ask "$S1"
[ "$rc" = 1 ] && case $out in *"not running"*) ;; *) false ;; esac ||
  fail "no service: exit $rc: $out"

# --- the owner's refusals to start --------------------------------------------
rc=0; env -u WAYFIRE_SOCKET SEVERANCE_SHARE_ROOT="$SH" "$R" owner acme \
  > /dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] || fail "no WAYFIRE_SOCKET exited $rc, want 3"
: > "$SH/acme/raise"
rc=0; env WAYFIRE_SOCKET="$WF" SEVERANCE_SHARE_ROOT="$SH" timeout 10 \
  "$R" owner acme > /dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] && [ -f "$SH/acme/raise" ] ||
  fail "a plain file at the socket: exit $rc"
rm -f "$SH/acme/raise"
# A stale socket (bound, nobody listening) is replaced.
python3 -I -c 'import socket,sys
socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$SH/acme/raise"

owner() {   # [WAYFIRE_SOCKET]: start the owner's end; sets OP
  # A restart: the old log's "ready" must not answer for the new one.
  rm -f "$T/owner.log"
  env WAYFIRE_SOCKET="${1:-$WF}" SEVERANCE_SHARE_ROOT="$SH" "$R" owner acme \
    > "$T/owner.log" 2>&1 &
  OP=$!; PIDS="$PIDS $OP"
  waitfor 'grep -qs ^ready "$T/owner.log"' "the owner's end"
}
owner
[ "$(stat -c %a "$SH/acme/raise")" = 666 ] ||
  fail "the socket is not 0666 (the share dir is the gate)"

# --- which view is raised -----------------------------------------------------
views '[v(7, S1)]'
ask "$S2" "$S1"
[ "$rc" = 0 ] || fail "a raise through the chain: exit $rc: $out"
raised "the chain's only window" "7 tok1"
views '[v(7, S1), v(8, S2)]'
ask "$S2" "$S1"
raised "nearest pid first" "8 tok1"
views '[v(7, S1), v(8, S2, inst="other")]'
ask "$S2" "$S1"
raised "another enclave's window is not a candidate" "7 tok1"
views '[v(7, S1), v(8, S2, eng="flatpak")]'
ask "$S2" "$S1"
raised "another sandbox engine's window is not a candidate" "7 tok1"
views '[v(7, S1), {"id": 8, "pid": S2, "mapped": True, "role": "toplevel"}]'
ask "$S2" "$S1"
raised "an unconfined (personal) window is not a candidate" "7 tok1"
views '[v(7, S1), v(8, S2, mapped=False)]'
ask "$S2" "$S1"
raised "an unmapped window is not a candidate" "7 tok1"
# Another account's pid: an owner reading a fake /proc, where 99999 is a
# root-owned dir and $S1 is the real process.
mkdir -p "$T/proc"; ln -s /usr "$T/proc/99999"; ln -s "/proc/$S1" "$T/proc/$S1"
kill "$OP"; ended "$OP" "the owner's end"
rm -f "$T/owner.log"
env WAYFIRE_SOCKET="$WF" SEVERANCE_SHARE_ROOT="$SH" \
  SEVERANCE_PROC_ROOT="$T/proc" "$R" owner acme > "$T/owner.log" 2>&1 &
OP=$!; PIDS="$PIDS $OP"
waitfor 'grep -qs ^ready "$T/owner.log"' "the owner's end, fake /proc"
views '[v(9, 99999)]'
ask 99999
[ "$rc" = 1 ] || fail "another account's pid: exit $rc"
raised "a pid not the enclave account's is not a candidate" ""
views "[v(9, 99999), v(7, S1)]"
ask 99999 "$S1"
raised "the fake /proc still finds the enclave's own pid" "7 tok1"
kill "$OP"; ended "$OP" "the owner's end"
owner
views '[v(7, S1), v(8, S1)]'
ask "$S1"
[ "$rc" = 1 ] && case $out in *"draws 2"*) ;; *) false ;; esac ||
  fail "one pid, two windows: exit $rc: $out"
raised "an ambiguous pid raises nothing" ""
views '[]'
ask "$S1"
[ "$rc" = 1 ] && case $out in *"no window of enclave acme"*) ;;
  *) false ;; esac ||
  fail "no window: exit $rc: $out"
raised "no window, no raise" ""

# --- the compositor's answers -------------------------------------------------
views '[v(7, S1)]'
echo nomethod > "$T/act"
ask "$S1"
[ "$rc" = 1 ] && case $out in *wayfire-mods*) ;; *) false ;; esac ||
  fail "no activation method: exit $rc: $out"
raised "the method was tried" "7 tok1"
echo bad-token > "$T/act"
ask "$S1"
[ "$rc" = 1 ] && case $out in *bad-token*) ;; *) false ;; esac ||
  fail "a refused token: exit $rc: $out"
raised "the refused raise was asked once" "7 tok1"
echo ok > "$T/act"

# --- requests the enclave's command would never send --------------------------
raw() {   # <line>: straight to the socket; prints the reply
  python3 -I -c 'import socket,sys
s = socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect(sys.argv[1])
s.sendall(sys.argv[2].encode() + b"\n"); print(s.recv(4096).decode())' \
    "$SH/acme/raise" "$1"
}
# Each would be raisable if accepted (S1 owns a window), so a refusal that
# went missing shows up as a raise.
views '[v(7, S1)]'
refused() {   # <what> <line> <reason>
  case $(raw "$2") in *"$3"*) ;; *) fail "$1 was not refused ($3)" ;; esac
}
refused "non-JSON" 'not json' "not one JSON request line"
refused "no pids" '{"pids": [], "token": "t"}' "1 to 64 pids"
refused "65 pids" "{\"pids\": [$S1, $(seq -s, 2 65)], \"token\": \"t\"}" \
  "1 to 64 pids"
refused "a malformed token" "{\"pids\": [$S1], \"token\": \"a b\"}" \
  "missing or malformed"
refused "a boolean pid" "{\"pids\": [true, $S1], \"token\": \"t\"}" \
  "positive integer"
raised "no malformed request reached the compositor" ""
# The enclave is the SOCKET's, whatever a request claims.
views '[v(7, S1), v(8, S2, inst="other")]'
raw "{\"pids\": [$S2, $S1], \"token\": \"t\", \"enclave\": \"other\"}" \
  > /dev/null
raised "a claimed enclave is ignored" "7 t"

# --- severance raise, the CLI -------------------------------------------------
# `id` and `getent` stubbed as in current.t: AS=990 stands this process as
# the account of enclave acme.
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
chmod +x "$T/bin/id" "$T/bin/getent"
echo "owner=$ME" > "$T/enclaves/acme"
sev() {   # sets rc and out
  rc=0
  out=$(env SEVERANCE_ENCLAVES_DIR="$T/enclaves" SEVERANCE_SHARE_ROOT="$SH" \
    PATH="$T/bin:$PATH" XDG_ACTIVATION_TOKEN=tok2 timeout 20 \
    sh "$SEV" raise "$@" 2>&1) || rc=$?
}
sev "$S1"
[ "$rc" = 2 ] && case $out in *"in no enclave"*) ;; *) false ;; esac ||
  fail "raise outside an enclave: exit $rc: $out"
raised "outside an enclave, nothing is asked" ""
AS=990 sev "$S2" "$S1"
[ "$rc" = 0 ] || fail "severance raise as the enclave: exit $rc: $out"
raised "severance raise" "7 tok2"

# --- the compositor gone, then a stop -----------------------------------------
kill "$OP"; ended "$OP" "the owner's end"
[ "$rc" = 0 ] || fail "SIGTERM: the owner's end exited $rc, want 0"
[ ! -e "$SH/acme/raise" ] || fail "the socket outlived the owner's end"
owner "$T/nowhere.sock"
ask "$S1"
[ "$rc" = 1 ] && case $out in *"cannot reach"*) ;; *) false ;; esac ||
  fail "no compositor: exit $rc: $out"
kill "$OP"; ended "$OP" "the owner's end"

pass "the chain picks the nearest of the enclave's own views; other \
enclaves, engines, unconfined, unmapped, foreign-uid and ambiguous views \
refused; coded and missing-method refusals; malformed requests; the CLI; \
stop"
