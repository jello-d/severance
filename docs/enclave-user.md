# Enclave users: one account per enclave (DESIGN)

Status: BUILT AND LIVE, except where a section says otherwise. It replaced
the group model (sealed tree, transient group, separate runner account) with
one dedicated account per enclave, and the group model is now REMOVED
(breaking-changes 24). It was written for review before any code, because it
changed published contracts; each part was marked BUILT as it landed. Each
decision says why; each open question says what would settle it.

## Why the group model went

Under the group model a work session was the LOGIN user's uid plus the
enclave group. That makes the wall one-directional:

- personal processes cannot read the sealed tree, which is the part that
  works;
- the work session can read EVERYTHING the login user owns, because it is
  that uid;
- anything the work session writes outside the tree (caches, history, a
  package manager's store) lands in the personal home, readable by personal
  processes. The tools table and its env routing existed to plug that one tool
  at a time, and a per-tool list can never be complete;
- containers need a second identity anyway, because `newgidmap` refuses a
  caller whose real gid differs from its passwd gid, and because any
  container run as the login user lives in a user namespace that user owns:
  measured, an unrelated personal process can `strace` it and `nsenter` into
  it with full capabilities, while Yama refuses the same attach on a plain
  process. So each enclave already costs a group AND a runner account.

One account per enclave closes all of it structurally. The uid is the wall,
in both directions, and the account can run its own containers because
nothing personal owns its namespaces.

## The model

    enclave     a name, a DNS label (unchanged rule): `acme`
    account     <login-user>-<enclave>, e.g. `alice-acme`
                SYSTEM uid range (below UID_MIN), its own user-private group,
                a real login shell, home /home/<account> mode 0700
    registry    /etc/severance/enclaves/<enclave>, root-owned, world-readable
    share dir   /run/severance/<enclave>/, <login-user>:<account> 0710
    docker      a SYSTEM unit running rootless dockerd as the account
    session     the account LINGERS, so its user manager is always up

### Why a system uid

Measured on a current Ubuntu desktop: an account below UID_MIN runs a user
manager with its own session bus and stops cleanly; the user units that skip
system accounts (`ConditionUser=!@system`) are first-login setup, a file
indexer, `mpris-proxy` and a screensaver, none of which an enclave needs. It
is hidden from the greeter and account lists, which is wanted: an enclave is
not something anyone logs in to. And it is the ONLY handle a unit has for
"not a person": `ConditionUser=@system` matches on the range, and
`ConditionGroup=` accepts no such value. An integrator gating the audio stack
on `!@system` keeps every enclave from starting its own PipeWire (a lingering
regular-range account did exactly that, and won a race for the sound card).

Costs, all handled: `useradd --system` allocates no subordinate ids
(severance does, as today), and the account needs a real shell for `sudo -i`.
Not yet verified: an application that refuses to run under a system uid. The
end-to-end proof is where that gets settled.

### Why the registry moves to /etc

`severance current` must answer the same way whoever asks, and the enclave
account cannot read the login user's home. So the list of enclaves lives in
a root-owned, world-readable place both identities can read, which is also
what the install-placement rule requires of anything root acts on. Enclave
names are not secret. One record per enclave, `key=value`, parsed and never
sourced, as today:

    # /etc/severance/enclaves/acme
    owner=alice                    # REQUIRED: the login user it belongs to
    git_remote_glob=*acme*         # optional: the repo-consistency audit
    docker=yes                     # optional, default yes

The account name, home and share dir DERIVE from the name and the owner, so
they are not stored twice. uid is read from passwd, never recorded. `owner`
is a key, not "whoever runs this", because the account name has to come out
the same whether root, the owner or the enclave asks; it also lets a second
person on the box own enclaves of their own. BUILT: the reader and
`severance enclaves` (lib/enclave_lib, test/enclaves.t).

### Why docker stays a system unit

Measured: rootless dockerd runs as a system unit with `User=`, `Delegate=yes`
and `RuntimeDirectory=`, with no user manager, with cgroup limits working,
and with a container writing files that land owned by the account. One
TEMPLATE serves every enclave, `severance-dockerd@<account>.service`,
root-owned, so the enclave cannot edit its own daemon's definition, and root
audits see it. The socket lives in the unit's runtime dir, owned by the
account, so the account's own shell reaches it directly: no group socket, no
socat relay, no tmpfiles line, and no traverse ACL on the login user's home.

The enclave now HAS a user manager (it lingers, below), so a `--user` dockerd
would also work. The system unit is kept anyway: its definition is
root-owned, and teardown does not depend on a user manager having exited.

## The share dir: what crosses, and how

The enclave's apps run in the login user's desktop session. Nothing in the
session's runtime dir may be opened to them: its sockets are world-writable
and the 0700 directory is the only gate, so any grant there hands out every
socket by its well-known name, the audio graph's manager socket included.
Instead each enclave gets its own directory of narrowed sockets:

    /run/severance/<enclave>/          <login-user>:<account> 0710
        pulse         an audio socket for this enclave only
        pipewire-0    a PipeWire socket for this enclave only (video)
        relay         the notification relay's login-user end
        raise         the login user's end of `severance raise`
        enclave/                       <account>:<login-user's group> 2710
            tray-bus  the enclave's filtered tray bus (served BY the enclave)
            display   the display handoff (served BY the enclave)
            launch    the app launcher (served BY the enclave)

The display socket itself is NOT here: it is the enclave's own, below.

0710 with the ACCOUNT's own group lets the enclave traverse to a socket it
names and nothing else in. Created by tmpfiles lines at boot (root). Every
socket at the top level is created and served by the LOGIN user's side and
the enclave only connects; `enclave/` is the one place the ENCLAVE serves
the login user, so it is the account's, setgid to the login user's primary
group, and its sockets are made 0770 so only that group connects.

- DISPLAY: the ENCLAVE binds its display socket, `wayland-0` in its OWN
  runtime dir (0700, so nothing else reaches it), and the login user's
  session registers it through `wp_security_context_manager_v1`, as Flatpak
  does (sandbox engine `severance`, app id and instance id = the enclave).
  The socket is owned by the account and sits where every desktop app
  looks for one, so an AppArmor-confined app's stock policy ("owner
  @{run}/user/*/wayland-[0-9]*") admits it with no policy of ours; a
  socket the login user bound, reached through a link, was refused.
  THE HANDOFF: the enclave's end (severance-display-enclave@<enclave>, in
  its lingering manager) listens on `enclave/display` for the login user's
  uid only. The login user's end (severance-display@<enclave>) takes a
  LEASE: the enclave binds the socket and hands over its listening fd,
  which the login user's end checks is a listening unix stream socket from
  the account's uid before the compositor ever sees it. The socket lives
  while the lease connection is held; when it drops the enclave removes
  it, so with no compositor behind it an app fails at once rather than
  hangs. Either end going makes the other's lease drop: the login user's
  end exits 1 and is restarted, the enclave's removes the socket and waits
  for the next lease. THE LEASE IS THE ENCLAVE'S GRAPHICAL SESSION: the
  enclave's end starts severance-graphical@<enclave>.target when it grants
  one and stops it when it ends, and that target binds the stock
  graphical-session.target, so a unit PartOf= it (the stock portals) stops
  at logout rather than dying with the display, and a unit WantedBy= and
  After= it starts once the display exists (entry 29). The stock portals,
  activated over D-Bus before that, wait for it rather than fail. The same
  handoff gives the login user a CONNECTED client on the socket
  (`severance enclave display-client <enclave> <cmd>`, WAYLAND_SOCKET), so
  a probe sees exactly what the enclave's apps are offered without the
  login user ever reaching the path. The enclave's WAYLAND_DISPLAY is
  `wayland-0`, relative (entry 21). The
  compositor then offers clients on it only an ALLOWLIST of protocols: no
  capture of the real screen, no clipboard reading, no synthetic input; window
  capture of the enclave's OWN windows, and a screen of its own that draws
  only those windows, so screen sharing from an enclave browser shows that
  enclave and nothing else. The allowlist is the
  compositor's job; this package only creates the socket. BUILT:
  libexec/severance-display (standard-library Python, the wire protocol
  directly; `serve` is the enclave's end), run by the user-unit templates
  severance-display@<enclave> and severance-display-enclave@<enclave>,
  which provision renders for its own install, places root-owned and
  enables globally; an ExecCondition lets only the right session run each.
  Proven against a private headless wayfire: a client on the socket, by
  path and by display-client, sees exactly the allowlist. SCREEN SHARING:
  provision writes the wlroots portal's
  chooser config naming libexec/severance-share-chooser, an ORDINARY
  window (an enclave gets no overlays, so the usual pickers cannot run)
  that lists what the portal offers, screens first, then the enclave's own
  windows with their app icons, and declines when unanswered. A screen is
  offered only where the compositor gives the enclave a screen source of its
  own that draws nothing but the enclave's windows (wayfire-mods
  toplevel-capture); the real whole-screen capture never reaches it. It
  restarts a running
  wlroots portal when that config changes. WHICH backend serves which
  portal interface (portals.conf) is a desktop choice and the
  integrator's; `enclave check` asserts only that every portals config the
  enclave has routes ScreenCast to wlr. Frames travel over PipeWire: see
  VIDEO, below. UNTIL THE
  COMPOSITOR SUPPORTS THE ALLOWLIST, ENCLAVES GET NO DISPLAY AT ALL; there is
  no interim "open the socket" fallback.
- AUDIO: one pulse address for the enclave, with ordinary access. The
  socket existing is the gate. The enclave's apps do not name it: its
  PULSE_SERVER is its OWN `$XDG_RUNTIME_DIR/pulse/native`, which
  severance-pulse@<enclave> (libexec/severance-pulse, in its lingering
  manager) binds and relays, bytes and passed fds, to the share dir's
  `pulse`. That is the path an AppArmor-confined app's stock policy admits
  (`owner @{run}/user/*/pulse/native`); the share dir's is not. The owner's
  side still sees every enclave client arrive on `pulse`, so nothing about
  access changes. PipeWire's own socket needs no such relay: the stock
  audio abstraction admits no PipeWire socket at all, so a confined app
  uses pulse everywhere. Narrower audio (no capture of the login
  user's playback) is proven possible and deliberately deferred.
- VIDEO: the login user's ONE PipeWire also listens on `pipewire-0`,
  and every client connecting there carries the socket's property
  `pipewire.client.access = "severance-<enclave>"`. A WirePlumber script
  shipped here (share/wireplumber: the script and the fragment that loads
  it, both placed into the login user's WirePlumber by the integrator)
  gives such a client the core, itself, the factories and EVERYTHING made
  by clients of the SAME enclave, and nothing else: none of the login
  user's objects and none of another enclave's. With the script absent the
  stock rules know no such tag and grant nothing, so it fails closed.
  Visibility is the whole control for video: an enclave cannot read the
  login user's source even naming it by serial, and the login user's side
  cannot be linked to an enclave node either. The enclave's environment
  carries `PIPEWIRE_REMOTE`, so its portal publishes the screen-share
  stream there and its browser reads it there. Audio does NOT use this
  socket: playing sound needs the login user's sinks visible, and a
  visible sink exposes its monitor, so audio keeps the pulse socket.
  BUILT AND TESTED: test/pipewire-access.t runs a private PipeWire and a
  stock WirePlumber with the shipped files, two enclaves and an owner
  source. THE SOCKETS: libexec/severance-pipewire-conf renders the login
  user's whole `pipewire.conf` (PipeWire does not merge a drop-in into the
  native protocol module's arguments) and is meant to run IMMEDIATELY
  BEFORE PipeWire starts, with PipeWire then started on its output. It
  lists only enclaves whose share dir exists and belongs to the caller at
  that moment, because PipeWire refuses to start at all when a socket's
  directory is missing: a render made earlier would cost the login user
  ALL audio after a forget. On any error it writes the stock file and
  says why, so the login user keeps sound and enclaves lose only video.
  Wiring it into the login user's PipeWire unit is the integrator's.
- NOTIFICATIONS: see the relay, below.
- TRAY: an enclave app registers its StatusNotifier icon on the ENCLAVE's
  session bus, which the login user cannot reach, and a Chromium app
  serves it from a connection that owns NO name (measured: a chat client
  registers by its unique name), so no name filter can carry it. libexec/
  severance-tray, the user unit severance-tray@<enclave> in the enclave's
  manager, is a RELAY instead. It runs a PRIVATE tray bus (its own
  dbus-daemon) at `enclave/tray-bus`, which only the account and the login
  user may join; on the enclave's own bus it IS the StatusNotifierWatcher;
  and each registered item gets its own connection to the tray bus under a
  well-known name, registered with the login user's tray there. Calls for
  it are forwarded to the connection that REGISTERED it, but only the tray
  and menu methods and Properties reads of those two interfaces; anything
  else is refused, and the item's signals come back. Nothing else of the
  enclave is on the tray bus, so there is nothing to filter. BUILT AND
  TESTED: test/tray.t over private buses, with an item registered by its
  unique name: relayed, clicked, its menu read, its signal returned,
  calls outside the allowlist refused, gone when its app goes. Letting
  everything through, or not following the app's connection, fails it.
- Enclave to login user: notify (app name, summary, body, actions, a fixed
  subset of hints, expiry), close.
- Login user to enclave: action invoked, notification closed, and the
  click's XDG ACTIVATION TOKEN, ahead of the action. Without the return
  path, clicking a chat notification does nothing; without the token, the
  app hears the click and cannot raise its own window. The token is minted
  on the login user's side (the clicked surface and its input serial,
  which an enclave never has), and it can only activate a surface of the
  client that presents it, so an enclave can raise ITS OWN window and
  nobody else's, and only because the user clicked. It crosses as
  untrusted data: printable ASCII, at most 256, or dropped and said.
- ONE daemon on the login user's side keeps placement, do-not-disturb and
  history coherent.

THE MARKER CONTRACT: every relayed notification carries the ENCLAVE NAME as
its app name, with the originating app's name carried into the summary. A
notification daemon such as mako matches app names exactly, so this gives an
integrator one stable criterion: anything with an enclave's name came
through the relay and is that enclave's work, whatever the app. Published
like `current`.

BUILT: libexec/severance-notify (python3-gi), run as two user units:
`severance-notify-enclave@<enclave>` in the enclave's lingering manager
(its ExecCondition admits only the account whose SEVERANCE_ENCLAVE matches)
and `severance-notify-owner@<enclave>` in the owner's graphical session.
The marker as built: app name = the enclave, the app's own name moved into
the summary ("Slack: ..."), and a hint `x-severance-enclave` = the enclave.
What crosses is capped (summary 512, body 4096, eight actions) and the only
hint that passes is urgency. Proven over two private buses in
test/notify.t, a click included.

RAISE. A click on an enclave item can need a window raised by a process
that does not own it: mux switches a tmux client on the click, but the
window is the terminal's, and no terminal but kitty can be asked to raise
itself. An app that owns its window raises it with the relayed token
(above); for the rest there is `severance raise <pid>...`, run in the
enclave AFTER the app has done its own part (the switch), so the user sees
the new state come forward. The two never mix: the click reaches the app
through the app's own channel, untouched, and the only thing that comes
back out is this one fixed request. The owner's side
(`severance-raise@<enclave>`, libexec/severance-raise, in the graphical
session) serves `<share>/raise` to the account's uid only and names the
enclave by THAT socket, never by the request. It raises a view only if
the compositor reports it as the enclave's (security-context engine
`severance`, instance-id the enclave), mapped, and run by a pid the
account owns; the pid chain is the enclave's claim, so lying about it can
name only another of its own windows, and a pid with several windows is
refused. The raise itself is the compositor's token-gated
`xdg-activation/activate-view`, which spends the click's token, so a
compromised enclave cannot pull its window over the user's at will. No
fallback to an ungated focus. BUILT and tested against a fake compositor
(test/raise.t); the method is wayfire-mods'.

LAUNCH. The login user's menu starts an enclave's apps with NO prompt, and
that is safe only because nothing of the caller's choosing crosses. A
prompt there proves nothing anyway: anything running as the login user can
synthesise input and rewrite the menu's own entries, so no signal on that
side can tell a human's click from a program's. So the crossing is made
HARMLESS instead. The request is an application id and nothing else; the
enclave's own service (`severance-launch@<enclave>`, libexec/
severance-launch, in its lingering manager) serves `enclave/launch` to the
login user's uid only, resolves the id against ITS OWN entries (GLib's
desktop-entry rules: the system's data dirs and the account's own, shown
as a desktop would show them), and starts it with `gio launch`, which
drops the entry's file and URL field codes, as
`app-severance-<id>@<random>.service` in app.slice. An id not in that
menu is refused, so the menu (`severance enclave apps`) and what can be
launched never disagree, and an app installed only in the login user's
home is not offered, since the enclave could not run it. At most 5
launches in 10 seconds. The worst a hostile process on the login user's
side can do is open one of the enclave's own apps; `work run`, which takes
any command, keeps its prompt.

No URL relay: an enclave runs its own browser, so a link opened inside it
opens there, which is where work links belong. (An earlier draft had one,
for sign-in flows when the enclave had no browser.)

## Detection and entry

DETECTION is `severance current` for this process, and `severance
enclave-of pid|uid` for another one: read the pid's real uid from `/proc`,
map it through the registry to an enclave name, print the name. `/proc/<pid>/
status` is readable by anyone, so either identity gets the same answer.
`current` keeps its output and exit codes (one word or nothing; exit 2
when it cannot answer, including when the process's account would belong to
a record that does not parse, so a broken record cannot make a work process
read as personal). BUILT: `en_current`.

`guard` is RETIRED. It refused a process inside a work tree without the
enclave group; a personal process cannot enter an enclave home at all, so
the uid already refuses everything it would have, and a guard restated by
uid would only repeat the kernel. It exits 1, fail closed, for a stale
caller.

ENTRY is `work`, which stays even where it is one line, because there are
right and wrong ways to become the enclave and the machinery may grow:

- WITH A TTY: `sudo -iu <account>`. `-i` matters: on a stock Debian or
  Ubuntu PAM setup it runs the full session stack, including `pam_systemd`;
  plain `sudo -u` runs the non-interactive one. Still a human prompt.
- WITHOUT A TTY (a launcher, a bar): polkit, so every launch is still a human
  prompt. It needs an authentication agent in the session. The app is handed
  to the enclave's ALREADY RUNNING user manager, which is why the enclave
  lingers: neither `pkexec` nor `run0` reliably opens a session for the
  target on such a setup.
- The enclave's session environment (display and audio socket paths, its
  docker host) is written ONCE, into the enclave's own `environment.d`, by
  severance, because every value derives from the enclave name. CORRECTION:
  that file is read by the enclave's USER MANAGER, for what it starts; a
  `sudo -i` login shell is started by sudo, not by the manager, and does
  NOT see it. Measured: DOCKER_HOST is set in the manager and in a unit it
  starts, and absent in a `sudo -iu` shell. So `work` BRINGS THE ENVIRONMENT
  OVER when it enters. One more reason `work` exists rather than bare sudo.
  BUILT: `work [enter] <enclave>` runs `sudo -iu <account>` and `work run
  <enclave> ...` runs `sudo -H -u <account>` (argv verbatim: `sudo -i`
  hands the command to the login shell, which expands `$` in it), each
  starting libexec/work-session from the SHARED install (root-owned,
  refused otherwise). work-session runs every user environment generator
  as the user manager would (first directory wins, an empty file masks,
  name order, cumulative), undoes their one level of quoting and exports
  each value as data, never eval'd. Nothing personal is forwarded. With
  no terminal it asks through polkit instead (open question 1, BUILT).

## Provisioning and teardown

Privileged, idempotent, per enclave:

1. the account: `useradd --system`, user-private group, shell, home 0700,
   and the device groups `video` and `render` (cameras and the GPU);
2. subordinate uid and gid ranges, the next free 65536 block;
3. linger;
4. the registry record, the share dir's tmpfiles line, the docker unit
   instance, the `environment.d` file.

Teardown is the reverse, and VERIFIED, not announced: stop the docker
instance and the user manager, wait for the account's processes to exit, and
ask passwd whether the account is gone. A freed uid or gid is reissued to the
next account created, so nothing an enclave owned may survive it: a plain
`forget` keeps the home but renames it `<home>.retired-<stamp>` and gives it
to root; `--purge` lets `userdel -r` delete it and removes the record.
Nothing runs `rm -rf`; deleting a retired home is a deliberate human act.
BUILT: `enclave add`, `enclave provision`, `enclave check`, and enclave
`forget` (lib/provision_lib, test/provision.t), and the docker unit
(share/units/severance-dockerd@.service): provision copies the template from
the root-owned install into /etc/systemd/system when it differs and enables
one instance per `docker=yes` enclave, after linger; `DOCKER_HOST` goes into
the enclave's environment.d; `docker=no` turns an enabled instance off;
`forget` stops it before removing the account. The TEMPLATE exists exactly
while some enclave wants docker: purging the last one removes it, and
`enclave check` names a stray one.

severance owns the mechanism; an integrator decides which enclaves exist and
provisions the tools and config inside one (a second identity's own pins and
placed files). The installed `severance` must be runnable by root and by every
enclave account, so it is SHARED (decided, built): `setup.sh install
--system` places a root-owned copy at /opt/severance, an integrator publishes
it as one link in /usr/local/bin, and `setup.sh system-tools` names what is
shared. Placement is per command: `work` is the login user's alone and stays
in the user install. Enclave-side helpers run from /opt/severance too.

## Contracts

    severance current         this process; exits UNCHANGED; by uid
    severance enclave-of      NEW. pid|uid <N>: 0 name, 1 none, 2 unknown
    severance guard           RETIRED (exits 1); the uid refuses
    severance enclaves        NEW. One line per enclave, tab-separated:
                              name, account, uid, home, share dir,
                              then sockets: display, audio, video, tray.
                              uid is `-` until the account exists.
    relay marker              NEW. App name = enclave name (see above)
    share dir layout          NEW. The sockets' names, and enclave/tray-bus
    the WC_* reader           RETIRED at the contract step, below
    the group model's verbs   RETIRED at the contract step (exit 1)

Each change is a `docs/breaking-changes.md` entry.

## Transition: expand, prove, contract

1. EXPAND. Both models live side by side. Registry enclaves use the new
   model; existing profile records keep the group model. `current` answers
   for both (uid first, then group membership). `severance enclaves` lists
   registry enclaves only. `work` dispatches by model. DONE.
2. PROVE one enclave end to end: a browser and a chat client with display,
   sound, microphone, camera and window sharing of their own windows; the
   wall holding in BOTH directions; surviving a fresh login. UNDER WAY:
   an enclave is live and in use on one box, each piece proven as it
   landed, and the list has not been checked off as a whole.
3. RETIRE the group-model enclaves with `forget`, whose teardown is
   verified, and which removes the group only once the tree is gone.
   DONE: the group-model enclaves were retired; none was migrated.
4. CONTRACT. Remove the seal, the runner, the tools table's env routing, the
   group half of `current`, the profile records and the WC_* reader. DONE
   (breaking-changes 24).

## Open questions

1. DECIDED AND BUILT: LAUNCH WITHOUT A TTY. `work run` with no terminal
   asks through polkit: `pkexec --user <account>` runs
   libexec/work-launch, which checks it is the named enclave's account and
   that the asker owns it, then starts the command as a transient unit in
   the enclave's RUNNING user manager (so it has the enclave's environment)
   and returns once it has started. pkexec's default action is auth_admin,
   never kept, so EVERY launch is a human prompt. Dismissed: exit 126, no
   fallback. Nobody could be asked (no agent, failed authentication): the
   phrase "no terminal to authenticate on", which a launcher may key a
   terminal fallback on. A local polkit rule could loosen auth_admin; that
   is the box's administrator's to keep closed. The unit is named by systemd's
   desktop-application convention, `app-severance-<id>@<random>.service`
   in `app.slice`, with `<id>` from `work run --app-id` (else argv[0]), so
   an integrator can target an enclave app by name with a drop-in and read
   it in the cgroup tree; severance applies no policy (breaking-changes
   23).
2. DECIDED: registry records are written by a severance verb run as root,
   which the integrator's root-scope provisioning calls.
3. DECIDED AND BUILT: the shared install, above.
4. DECIDED: cameras and the GPU render node by group (`video`, `render`),
   always. Following the owner's active session would need a custom
   service and still leave the camera open with the screen locked;
   PipeWire camera access through the owner's session is the intended
   successor, once Electron and Chrome support it without a flag.
5. DECIDED AND BUILT: THE DISPLAY HELPER is standard-library Python
   speaking the Wayland wire protocol directly, so it needs no binding
   library: it is one protocol request plus keeping a file descriptor open.
6. BUILT: THE REPO AUDIT (`git_remote_glob`). This entry said "kept" for
   two days while nothing read the key; an integrator noticed. Now
   `severance enclave check` reports, never enforces, both directions: a
   repo whose origin matches the glob in the OWNER's `~/src`, and one whose
   origin does not in the ENCLAVE's `~/src`, except under
   `~/src/carveout`. The second is the direction no server refuses: the
   enclave's own credential reaches the owner's personal account. Each
   tree is walked AS the user whose tree it is (as root through runuser);
   unprivileged, the other side is reported unverifiable. A repo with no
   origin is not a finding; no glob declared turns the audit off, said as
   an OK line. test/repo-audit.t, over real repos.
