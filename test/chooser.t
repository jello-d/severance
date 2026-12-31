#!/bin/sh
# test/chooser.t - libexec/severance-share-chooser, the share picker an
# enclave's screen-share portal runs.
#
# The filter needs no display. The live half runs the chooser INSIDE an
# enclave's security context on a PRIVATE headless wayfire (as display.t
# does), with the allowlist measured on a real session on 2026-11-01, to
# prove GTK can open a window with only what an enclave is offered, and that
# an unanswered prompt declines cleanly. Skipped, saying so, without a
# wayfire carrying the plugin or without GTK 4.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init chooser

C=$HERE/libexec/severance-share-chooser

# --- the filter: screens first, then windows, nothing else -------------------
# A screen is offered only when the portal can capture it for this enclave
# (its own windows drawn alone), so it is listed as it comes.
out=$(printf '%s\n' 'Window: Meet - Google Chrome (google-chrome)' \
  'Monitor: DP-1 Dell U2720Q' 'Window: Slack (Slack)' \
  'garbage' | "$C" --candidates)
want=$(printf '%s\n' 'Monitor: DP-1 Dell U2720Q' \
  'Window: Meet - Google Chrome (google-chrome)' 'Window: Slack (Slack)')
[ "$out" = "$want" ] || fail "the candidates were: $out"

# --- what each row shows: name, title, icon ---------------------------------
# The app id comes in brackets from a patched portal and is looked up in a
# desktop entry by file name, then by StartupWMClass; an older portal sends
# none, and an unknown id keeps its own name. Scratch XDG dirs, so the
# answer cannot depend on what this box has installed.
mkdir -p "$T/xdg/applications"
printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=Acme Browser' \
  'Exec=true' 'Icon=acme-browser' > "$T/xdg/applications/acme-browser.desktop"
printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=Chatter' \
  'Exec=true' 'Icon=chatter' 'StartupWMClass=ChatterApp' \
  > "$T/xdg/applications/chatter.desktop"
TAB=$(printf '\t')
rows=$(printf '%s\n' 'Window: Meet - Acme (a1b2) [acme-browser]' \
  'Window: #eng (c3d4) [ChatterApp]' 'Window: Old style (e5f6)' \
  'Window: Odd (0a) [mystery]' 'Monitor: DP-1 Dell U2720Q' |
  env XDG_DATA_DIRS="$T/xdg" XDG_DATA_HOME="$T/none" "$C" --rows)
want=$(printf '%s\n' "Screen${TAB}Dell U2720Q (DP-1)${TAB}video-display" \
  "Acme Browser${TAB}Meet - Acme${TAB}acme-browser" \
  "Chatter${TAB}#eng${TAB}chatter" \
  "Window${TAB}Old style${TAB}application-x-executable" \
  "mystery${TAB}Odd${TAB}application-x-executable")
[ "$rows" = "$want" ] || fail "the rows were: $rows"

# The app id is a CONTRACT: an integrator's compositor rules key on it.
grep -q '^APP_ID = "severance-share-chooser"$' "$C" ||
  fail "the chooser's app id is no longer severance-share-chooser"
grep -q 'GLib.set_prgname(APP_ID)' "$C" ||
  fail "the chooser no longer names its window with APP_ID"

# --- live, inside an enclave's context ----------------------------------------
WF=${WAYFIRE:-/opt/wayfire/bin/wayfire}
_plug=$(find "${WF%/bin/wayfire}" -name 'libsecurity-context-v1.so' \
  2>/dev/null | head -1)
if [ ! -x "$WF" ] || [ -z "$_plug" ] || ! python3 -I -c \
   'import gi; gi.require_version("Gtk", "4.0")' 2>/dev/null; then
  pass "filter only: no wayfire with security-context, or no GTK 4, here"
  exit 0
fi

# The interfaces a context client was offered on a real session.
ALLOW="ext_idle_notifier_v1 org_kde_kwin_server_decoration_manager
wl_compositor wl_data_device_manager wl_output wl_seat wl_shm
wl_subcompositor wp_color_representation_manager_v1 wp_cursor_shape_manager_v1
wp_fractional_scale_manager_v1 wp_linux_drm_syncobj_manager_v1 wp_presentation
wp_single_pixel_buffer_manager_v1 wp_viewporter xdg_activation_v1 xdg_wm_base
zwp_idle_inhibit_manager_v1 zwp_linux_dmabuf_v1 zwp_pointer_constraints_v1
zwp_pointer_gestures_v1 zwp_primary_selection_device_manager_v1
zwp_relative_pointer_manager_v1 zwp_tablet_manager_v2 zxdg_decoration_manager_v1
zxdg_exporter_v2 zxdg_output_manager_v1"
RUN=$T/run; mkdir -m 0700 "$RUN"; mkdir -p "$T/share/acme/enclave"
ERT=$T/ert; mkdir -m 0700 "$ERT"   # the enclave's runtime dir
printf '%s\n' '[core]' 'plugins = security-context-v1' 'xwayland = false' \
  '' '[security-context-v1]' \
  "allowed_protocols = $(printf '%s' "$ALLOW" | tr '\n' ' ' |
    sed 's/ \{1,\}/, /g')" > "$T/wf.ini"
env -u WAYLAND_DISPLAY -u DISPLAY -u WAYFIRE_SOCKET XDG_RUNTIME_DIR="$RUN" \
  WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 \
  WLR_RENDERER=pixman "$WF" -c "$T/wf.ini" > "$T/wf.log" 2>&1 &
WFP=$!
_C="'$T'"
# shellcheck disable=SC2064
trap "kill $WFP 2>/dev/null || :; rm -rf $_C" EXIT INT TERM
WLD= i=0
while [ -z "$WLD" ] && [ "$i" -lt 100 ]; do
  for s in "$RUN"/wayland-*; do [ -S "$s" ] && WLD=${s##*/}; done
  i=$((i + 1)); sleep 0.1
done
[ -n "$WLD" ] || fail "the private wayfire made no socket"
# The display's two ends: the enclave's binds the socket, the owner's
# registers it.
env XDG_RUNTIME_DIR="$ERT" SEVERANCE_SHARE_ROOT="$T/share" \
  "$HERE/libexec/severance-display" serve acme > "$T/serve.log" 2>&1 &
SP=$!
env WAYLAND_DISPLAY="$WLD" XDG_RUNTIME_DIR="$RUN" \
  SEVERANCE_SHARE_ROOT="$T/share" "$HERE/libexec/severance-display" acme \
  > "$T/display.log" 2>&1 &
DP=$!
# WAYFIRE IS REAPED BEFORE ITS FILES GO: removed under it as it stops, it
# crashes and its backtrace outlives the test (7 of 8 runs, measured).
# Bounded, never `fail`: this runs in the trap.
reaped() {   # <pid>: wait up to 5s for a child to exit (a zombie has)
  _i=0
  while [ -e "/proc/$1" ] && [ "$_i" -lt 50 ] &&
    [ "$(cut -d' ' -f3 "/proc/$1/stat" 2>/dev/null)" != Z ]; do
    sleep 0.1; _i=$((_i + 1))
  done
}
# shellcheck disable=SC2064
trap "kill $DP $SP $WFP 2>/dev/null || :; reaped $WFP; rm -rf $_C" \
  EXIT INT TERM
i=0
until grep -q '^ready' "$T/display.log" 2>/dev/null; do
  i=$((i + 1)); [ "$i" -lt 50 ] || fail "no enclave socket"
  sleep 0.1
done

# Unanswered for 2 seconds: declines, which is an EMPTY stdout and exit 0.
# It must also have WAITED, i.e. actually put a window up and not crashed.
start=$(date +%s)
rc=0; out=$(printf 'Window: Meet (google-chrome)\n' | timeout 30 env \
  WAYLAND_DISPLAY="$ERT/wayland-0" XDG_RUNTIME_DIR="$RUN" \
  GSK_RENDERER=cairo SEVERANCE_ENCLAVE=acme SEVERANCE_CHOOSER_TIMEOUT=2 \
  "$C" 2>"$T/chooser.err") || rc=$?
took=$(( $(date +%s) - start ))
[ "$rc" = 0 ] || fail "the chooser exited $rc: $(tail -3 "$T/chooser.err")"
[ -z "$out" ] || fail "an unanswered prompt chose '$out'"
[ "$took" -ge 2 ] ||
  fail "the chooser returned in ${took}s, so no window waited: $(tail -3 \
    "$T/chooser.err")"

_msg="screens then windows; opens inside an enclave's context,"
pass "$_msg declines unanswered"
