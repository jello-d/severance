#!/bin/sh
# test/launch.t - libexec/severance-launch and `severance enclave apps|
# launch`: the login user's menu lists the enclave's OWN apps and starts
# one by id, with no prompt, and nothing of the caller's crosses.
#
# The enclave's apps are a scratch data dir (XDG_DATA_DIRS, XDG_DATA_HOME
# and HOME all pinned, so GLib never reads this box's entries). systemd-run
# is a stub that logs its argv and then runs what follows `--` itself, so
# the real `gio launch` applies the real Exec rules to the entry. NOT
# covered: the SO_PEERCRED refusal of a foreign uid (needs a second account;
# the share dir's owner is this uid here).
set -eu

. "$(dirname "$0")/harness_lib"
harness_init launch

R=$HERE/libexec/severance-launch
SEV=$HERE/bin/severance
SH=$T/share
APPS=$T/data/applications
L=$SH/acme/enclave/launch
mkdir -p "$SH/acme/enclave" "$APPS" "$T/home/.local/share" "$T/bin" \
  "$T/enclaves"
ME=$(id -un)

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

# --- the enclave's apps ------------------------------------------------------
# The app records how it was started: its argv, and whether the token came.
cat > "$T/app" <<EOF
#!/bin/sh
printf '%s|%s|%s\n' "\$#" "\$*" "\${XDG_ACTIVATION_TOKEN:-}" >> "$T/started"
EOF
chmod +x "$T/app"
entry() {   # <file> <Name> [extra line...]
  _f=$APPS/$1 _n=$2; shift 2
  { echo '[Desktop Entry]'; echo 'Type=Application'; echo "Name=$_n"
    echo "Exec=$T/app %U --flag"
    for _l in "$@"; do echo "$_l"; done; } > "$_f"
}
entry marker.desktop Marker Icon=marker-icon "GenericName=Mark Tool" \
  "Keywords=mark;tool;" "Categories=Utility;"
entry zeta.desktop Alpha
entry my-app.desktop "My App"
entry hidden.desktop Hidden NoDisplay=true
entry gone.desktop Gone Hidden=true
entry elsewhere.desktop Elsewhere OnlyShowIn=NoSuchDesktop;

# systemd-run: log, refuse when $T/fail exists, else run past `--` with
# the --setenv pairs applied.
cat > "$T/bin/systemd-run" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T/run.log"
[ -e "$T/fail" ] && { echo "Failed to start transient service" >&2; exit 1; }
set -- "\$@"
envs=
while [ "\$#" -gt 0 ] && [ "\$1" != -- ]; do
  case \$1 in --setenv=*) envs="\$envs \${1#--setenv=}" ;; esac
  shift
done
shift
# shellcheck disable=SC2086
exec env \$envs "\$@"
EOF
chmod +x "$T/bin/systemd-run"

serve() {   # start the enclave's end; sets SP
  # A restart: the old log's "ready" must not answer for the new one.
  rm -f "$T/serve.log"
  env -u XDG_ACTIVATION_TOKEN HOME="$T/home" \
    XDG_DATA_HOME="$T/home/.local/share" XDG_DATA_DIRS="$T/data" \
    XDG_CURRENT_DESKTOP=test SEVERANCE_SHARE_ROOT="$SH" \
    PATH="$T/bin:$PATH" "$R" serve acme > "$T/serve.log" 2>&1 &
  SP=$!; PIDS="$PIDS $SP"
  waitfor 'grep -qs ^ready "$T/serve.log"' "the launch service"
}
own() {   # <mode> [args]: the login user's end; sets rc and out
  rc=0
  out=$(env SEVERANCE_SHARE_ROOT="$SH" timeout 30 "$R" "$@" 2>&1) || rc=$?
}
started() {   # <what> <want lines, or empty>
  # Nothing wanted: give a wrong start the time to show up anyway.
  if [ -n "$2" ]; then waitfor '[ -s "$T/started" ]' "$1: the app"
  else sleep 0.5; fi
  _got=$(cat "$T/started" 2>/dev/null || :)
  [ "$_got" = "$2" ] || fail "$1: the app started as '$_got', want '$2'"
  rm -f "$T/started"
}

# --- usage, and nothing serving ----------------------------------------------
rc=0; "$R" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "no arguments exited $rc, want 2"
rc=0; "$R" list Bad_Name > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "a bad enclave name exited $rc, want 2"
for bad in ../marker.desktop /x/marker.desktop marker sub/x.desktop; do
  own ask acme "$bad"
  [ "$rc" = 2 ] || fail "the id '$bad' exited $rc, want 2"
done
own list acme
[ "$rc" = 1 ] && case $out in *"not running"*) ;; *) false ;; esac ||
  fail "no service: exit $rc: $out"
: > "$L"
rc=0; env SEVERANCE_SHARE_ROOT="$SH" timeout 10 "$R" serve acme \
  > /dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] && [ -f "$L" ] || fail "a plain file at the socket: exit $rc"
rm -f "$L"
python3 -I -c 'import socket,sys
socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$L"   # stale: replaced

serve
[ "$(stat -c %a "$L")" = 660 ] || fail "the socket is not 0660"

# --- the menu ----------------------------------------------------------------
own list acme
[ "$rc" = 0 ] || fail "list: exit $rc: $out"
_tab=$(printf '\t')
_e="${_tab}${_tab}${_tab}"   # no generic name, keywords or categories
want="zeta.desktop${_tab}Alpha${_tab}$_e
marker.desktop${_tab}Marker${_tab}marker-icon${_tab}Mark Tool${_tab}mark;tool\
${_tab}Utility;
my-app.desktop${_tab}My App${_tab}$_e"
[ "$out" = "$want" ] || fail "the menu is
$out
want (by name; no NoDisplay, Hidden or another desktop's entry)
$want"

# --- a launch ----------------------------------------------------------------
rc=0
out=$(env SEVERANCE_SHARE_ROOT="$SH" XDG_ACTIVATION_TOKEN=tok1 \
  "$R" ask acme marker.desktop 2>&1) || rc=$?
[ "$rc" = 0 ] || fail "launch: exit $rc: $out"
started "a launch" "1|--flag|tok1"
_log=$(cat "$T/run.log"); rm -f "$T/run.log"
printf '%s\n' "$_log" | grep -Eq \
  -- "--unit=app-severance-marker@[0-9a-f]{8}\.service " ||
  fail "the unit is not app-severance-marker@<random>: $_log"
for w in "--slice=app.slice" "--property=ExitType=cgroup" \
  "--setenv=XDG_ACTIVATION_TOKEN=tok1" \
  "-- gio launch $APPS/marker.desktop"; do
  case $_log in *"$w"*) ;; *) fail "systemd-run was not given '$w': $_log";;
  esac
done
own ask acme my-app.desktop
[ "$rc" = 0 ] || fail "launch my-app: exit $rc: $out"
started "my-app" "1|--flag|"
case $(cat "$T/run.log") in *'app-severance-my\x2dapp@'*) ;;
  *) fail "a - in the id was not escaped: $(cat "$T/run.log")" ;; esac
case $(cat "$T/run.log") in *XDG_ACTIVATION_TOKEN*)
  fail "no token, yet one was set: $(cat "$T/run.log")" ;; esac
rm -f "$T/run.log"

# --- what is refused ---------------------------------------------------------
for id in hidden.desktop gone.desktop elsewhere.desktop nosuch.desktop; do
  own ask acme "$id"
  [ "$rc" = 1 ] && case $out in *"no app $id"*) ;; *) false ;; esac ||
    fail "$id: exit $rc: $out"
done
raw() {   # <line>: straight to the socket; prints the reply
  python3 -I -c 'import socket,sys
s = socket.socket(socket.AF_UNIX); s.settimeout(20); s.connect(sys.argv[1])
s.sendall(sys.argv[2].encode() + b"\n"); print(s.recv(65536).decode())' \
    "$L" "$1"
}
refused() {   # <what> <line> <reason>
  case $(raw "$2") in *"$3"*) ;; *) fail "$1 was not refused ($3)" ;; esac
}
refused "non-JSON" 'not json' "not one JSON request line"
refused "an unknown op" '{"op": "run", "cmd": "sh"}' "unknown request"
_p="{\"op\": \"launch\", \"id\": \"$APPS/marker.desktop\"}"
refused "a path as id" "$_p" \
  "not an application id"
refused "a climbing id" '{"op": "launch", "id": "../marker.desktop"}' \
  "not an application id"
refused "a number as id" '{"op": "launch", "id": 7}' "not an application id"
refused "a malformed token" \
  '{"op": "launch", "id": "marker.desktop", "token": "a b"}' "malformed"
[ ! -e "$T/run.log" ] || fail "a refusal reached systemd-run: \
$(cat "$T/run.log")"
started "the refusals" ""
# Anything else a request carries is ignored: the app gets its own argv.
_x='"uris": ["/etc/passwd"], "args": ["--evil"], "exec": "sh"'
case $(raw "{\"op\": \"launch\", \"id\": \"marker.desktop\", $_x}") in
  *'"ok": true'*) ;; *) fail "a request with extra fields was not run" ;; esac
started "extra fields" "1|--flag|"
rm -f "$T/run.log"
: > "$T/fail"
own ask acme marker.desktop
[ "$rc" = 1 ] && case $out in *"systemd-run exited 1"*) ;; *) false ;; esac ||
  fail "a failed systemd-run: exit $rc: $out"
rm -f "$T/fail" "$T/run.log"

# --- the burst limit ---------------------------------------------------------
kill "$SP"; ended "$SP" "the launch service"
[ "$rc" = 0 ] || fail "SIGTERM: the service exited $rc, want 0"
[ ! -e "$L" ] || fail "the socket outlived the service"
serve
for i in 1 2 3 4 5; do
  own ask acme zeta.desktop
  [ "$rc" = 0 ] || fail "launch $i of 5: exit $rc: $out"
done
own ask acme zeta.desktop
[ "$rc" = 1 ] && case $out in *"more than 5 launches"*) ;; *) false ;; esac ||
  fail "a 6th launch in the window: exit $rc: $out"
[ "$(grep -c . "$T/run.log")" = 5 ] ||
  fail "the burst ran systemd-run $(grep -c . "$T/run.log") times, want 5"
rm -f "$T/run.log" "$T/started"

# --- the CLI -----------------------------------------------------------------
echo "owner=$ME" > "$T/enclaves/acme"
sev() {   # sets rc and out
  rc=0
  out=$(env SEVERANCE_ENCLAVES_DIR="$T/enclaves" SEVERANCE_SHARE_ROOT="$SH" \
    timeout 30 sh "$SEV" enclave "$@" 2>&1) || rc=$?
}
sev apps acme
[ "$rc" = 0 ] && [ "$out" = "$want" ] || fail "enclave apps: exit $rc: $out"
sev apps
[ "$rc" = 2 ] || fail "enclave apps with no name exited $rc, want 2"
sev apps nosuch
[ "$rc" = 1 ] || fail "enclave apps of no enclave exited $rc, want 1"
sev launch acme
[ "$rc" = 2 ] || fail "enclave launch with no id exited $rc, want 2"
kill "$SP"; ended "$SP" "the launch service"
serve
sev launch acme marker.desktop
[ "$rc" = 0 ] || fail "enclave launch: exit $rc: $out"
started "enclave launch" "1|--flag|"
kill "$SP"; ended "$SP" "the launch service"

pass "the enclave's own menu by name; a launch by id only, as \
app-severance-<id>@<random> with the token; hidden, foreign and unknown \
entries, paths and extra fields refused or ignored; the burst limit; the \
CLI; stop"
