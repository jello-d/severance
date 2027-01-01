# severance

A kernel-enforced work/personal boundary for a single machine. Some of your
work is confidential (treat it as zero-data-retention); the rest of what you do
on the box is not. severance keeps the two sides apart with the *kernel*, not
with a rule a tool is asked to honor.

Each confidential context is an **enclave**, and each enclave is its own
**account**: `<login-user>-<enclave>` (say `alice-acme`), in the system uid
range, with its own 0700 home. The uid is the wall, in both directions: a
personal process cannot read the enclave's home, and nothing the enclave runs
can read yours or leave its caches in it. You enter one with `work`, which is
always a human prompt.

The enclave's apps run on your desktop, through a directory of NARROWED
sockets made for that enclave alone: a restricted display, its own audio and
video, a tray relay and a notification relay. Nothing in your session's own
runtime directory is ever opened to it.

`docs/enclave-user.md` is the design, with the measurements behind each
decision.

## What it does

- **Provisions the account.** `severance enclave provision` creates the
  system account with its own group, the `video` and `render` groups
  (cameras and the GPU), subordinate id ranges, linger (so its user manager
  is always up), its `environment.d`, and the share dir. Idempotent; a
  second run changes nothing.
- **Runs the enclave's containers as the enclave.** Rootless dockerd as a
  root-owned SYSTEM unit, `severance-dockerd@<account>`, with its socket in
  the account's own runtime dir. Nothing personal owns its namespaces.
- **Narrowed desktop access**, one socket each:
  - `wayland-0` in the enclave's OWN runtime dir, a display socket the
    enclave binds and your session registers through
    `wp_security_context_manager_v1`, so the compositor offers the enclave
    only an allowlist of protocols: no screen capture, no clipboard
    reading, no synthetic input. It is the enclave's own socket where a
    desktop app expects one, so confined (AppArmor) apps reach it too.
    `severance enclave display-client` lets you probe it.
  - the rest in `/run/severance/<enclave>/`:
    - `pulse`, its audio, served by your pipewire-pulse. The enclave
      reaches it through its OWN `$XDG_RUNTIME_DIR/pulse/native`, a relay
      at the path confined (AppArmor) apps are allowed.
    - `pipewire-0`, its video, on the login user's one PipeWire, where a
      WirePlumber access script shipped here shows the enclave only the
      objects its own clients made. Screen sharing goes this way, through
      the enclave's own portal and a window-only chooser.
    - `enclave/tray-bus`, a private bus on which the enclave's tray items
      are relayed to your tray.
- **Relays notifications**, both ways: the enclave's notifications reach
  your notification daemon with the ENCLAVE's name as the app name, and a
  click comes back, with an activation token so the app can raise its own
  window.
- **Raises an enclave's own window on a click** for a process that holds
  the click's activation token but does not own the window (a tmux client
  inside a terminal): `severance raise <pid>...`, run in the enclave, asks
  your session to raise the enclave window of the nearest pid, through the
  compositor's token-gated activation. Only that enclave's windows, only
  with a fresh click.
- **Launches the enclave's own apps from your menu, with no prompt**:
  `severance enclave apps <enclave>` lists what is installed FOR the
  enclave (the system's apps and the account's own), and `severance
  enclave launch <enclave> <id>` starts one. Only an id crosses; the
  enclave decides what it runs and passes no arguments, so a process on
  your side can do no more than a click on the menu. Anything else still
  goes through `work run`, with its prompt.
- **`work`** enters an enclave as its account (`sudo -iu`, a real prompt),
  bringing the enclave's environment, or runs one command there. With no
  terminal it asks through polkit, one prompt per launch.
- **Answers questions** for any consumer: which enclave a process is in,
  what the enclaves are and where their sockets live.
- **Audits git remotes**, both ways, when an enclave declares a glob: a
  work repo in your tree, or a personal one in the enclave's.

## Install

    ./setup.sh check             # names any system dep missing here
    ./setup.sh deps install      # install the missing ones (sudo apt-get)
    ./setup.sh install           # place the payload, link bin + man
    # ensure ~/.local/bin is on PATH

    sudo sh setup.sh install --system    # the SHARED install, for enclaves

The system deps are DATA, in `share/deps`, and `./setup.sh deps` prints
them: one per line, `<scope> <kind> <arg> <pkg>`, the scope `runtime`,
`test` or `optional`, the probe (`cmd`, `file`, `py`, `gi`, `gst`) the
truth and `<pkg>` the Ubuntu package (`-` when apt has none, such as the
compositor plugin). `check` probes them and never installs: a missing
runtime dep fails naming its package, a missing test dep warns. `./setup.sh
deps install [runtime|test|optional...]` (default runtime) says what is
missing and runs `sudo apt-get install` for it; `install` runs it first on
a terminal, and off one names it and stops (a provisioner setting
`DEPS_INTEGRATOR` installs them itself, so there it only warns).

`setup.sh` is the installer. It **places a copy** of the package at
`~/.local/share/severance` (the *payload*) and links `~/.local/bin/severance`,
`~/.local/bin/work` and the man page into it. Nothing under `~/.local` points
back at the source tree, so a checkout can move, or a provisioner's clone be
wiped and re-cloned, without leaving a dangling `work`. See **Layout** for the
shape and why it is that shape.

The SHARED install is the same payload, root-owned at `/opt/severance`, and an
enclave needs it: root runs the enclave verbs, and the enclave accounts run
`severance` and the helpers, and none of them can read the login user's home.
The root-run verbs REFUSE to run from any copy that is not root-owned and
closed, because root running a file its user can edit is privilege escalation.
Placement is decided per command: `sh setup.sh system-tools` lists the shared
ones (`severance`); `work` is the login user's alone and stays in the user
install. An integrator publishes each shared command as ONE link in
`/usr/local/bin` and removes its `~/.local` copy, so it is on PATH exactly
once. `check --system` asserts the tree is root-owned and writable by no one
else.

`severance install` is a spelling of `./setup.sh install`, kept because a
standalone user types it. From an installed payload it refuses and says so:
there is no source tree there to install from.

`install` does **nothing else**: it configures no other tool. Which boxes get
which integration is the integrator's call, and wiring a consumer to
severance's CLI is that consumer's job.

`./setup.sh uninstall` removes the links and the payload, and reports what it
kept. `./setup.sh paths` prints every root the package owns, one
`KIND<TAB>PATH` per line.

## Use

As root, from the shared install:

    severance enclave add acme owner=alice    # declare it in the registry
    severance enclave provision acme          # make it real
    severance enclave check                   # audit; non-zero on drift
    severance forget acme                     # retire it (home kept)
    severance forget acme --purge             # ...and delete home and record

As the login user:

    work                                # enter the sole enclave
    work enter acme                     # ...naming it explicitly
    work run acme -- <cmd> ...          # run one command in it
    work run acme --app-id <id> -- ...  # ...naming the app's unit

From anywhere, as anyone:

    severance enclaves                  # the registry, with socket paths
    severance current                   # which enclave is this process in?
    severance enclave-of pid "$PID"     # ...another process
    severance enclave-of uid "$UID"     # ...an account

`forget` is verified, not announced: it stops the enclave's docker unit and
user manager, waits for the account's processes to exit, removes the account
and asks passwd whether it is gone. A freed uid is reissued to the next
account created, so a plain `forget` keeps the home renamed
`<home>.retired-<stamp>` and owned by root; `--purge` deletes it. Nothing here
runs `rm -rf` on a computed path.

## The enclave record

`/etc/severance/enclaves/<name>`, root-owned and world-readable, because
`current` must give the same answer whoever asks, and an enclave account
cannot read the login user's home. One `key=value` per line, parsed and never
sourced, and written by `severance enclave add`, which validates it with the
same reader every consumer uses:

    owner=alice                    # REQUIRED: the login user it belongs to
    git_remote_glob=*acme*         # optional: the repo audit
    docker=yes                     # optional, default yes

The account (`<owner>-<name>`), its home and its share dir DERIVE from the
name and owner, so they are not stored twice; the uid is read from passwd,
never recorded. Key on the NAME, which survives a re-provision; the uid
behind it may not.

The name is the enclave's **published identity**: an account name component,
a path component and the token `severance current` hands to consumers that use
it as a socket name or namespace. So it is linted as a **DNS label** (`a-z`,
`0-9`, hyphen; no leading or trailing hyphen; 63 max), the intersection every
one of those uses accepts.

## Two commands, one job each

**`severance`** is the boundary: declare it, provision it, audit it, and answer
questions about it. Every non-human consumer talks to this binary and only
this binary.

**`work`** is the one privileged action a human takes: become the enclave and
hand back a session, or run one command there. It answers no questions.
"Which enclave is this process in" is `severance current`, not `work
current`, so an integrator needs to know about one command rather than two.

### Machine interface

Stable contracts consumed by other tools. Their output shape and exit codes do
not change silently: a change to either is a **breaking** change, recorded in
`docs/breaking-changes.md`, and the retired spelling fails loud rather than
being quietly aliased: a retired verb exits 1 saying so. Everything else in
this README is a human report or a mutation, free to change its wording.

There is deliberately no version string to check. A consumer that needs to know
whether this severance supports a verb should RUN it: `severance current`
either answers or does not, which is what a version number could only
claim.

- `severance current`: the enclave THIS process is in, on stdout, or
  nothing, decided by the process's real uid. Exit **0** answered (empty
  output means "not in an enclave", which is not an error); **2** could not
  answer, including when a record that could be this account's does not
  parse, so a broken record cannot make a work process read as personal.
- `severance enclave-of pid <PID>` and `severance enclave-of uid <UID>`:
  the same question about ANOTHER process or an account, runnable by anyone
  from anywhere. One contract for both: exit **0** and the enclave's name;
  **1**, silent, when in none; **2** could not answer (a bad argument, no
  such process, or an unreadable enclave record). The `pid`/`uid` keyword is
  required, since both are plain numbers.
- `severance enclaves`: the enclave REGISTRY, one line per enclave,
  TAB-separated: name, account, uid (`-` until the account exists), home,
  share dir, then the enclave's sockets as absolute paths: display, audio,
  video, tray. A socket exists only while its side serves it. Columns are
  only ever APPENDED, so take fields by number. Exit **0** means the list
  is complete; **1** means a record could not be read (named on stderr)
  while the readable ones are still printed, so a consumer must not act on
  it as a complete list.
- **An enclave app's unit name**: a command `work run` starts with no
  terminal runs in `app-severance-<id>@<random>.service`, in `app.slice`
  of the enclave's user manager: systemd's desktop-application convention,
  with `<id>` from `--app-id` (else argv[0]'s basename), escaped. The name
  is the whole interface: a drop-in in `app-severance-.service.d/` reaches
  every enclave app and one in `app-severance-<id>@.service.d/` one app, and
  the cgroup tree shows what runs. severance applies no policy of its own.
- `severance raise <pid>...`, run AS an enclave account: raise the
  enclave's window belonging to the nearest of the pids (a process chain,
  nearest first), spending the click's `XDG_ACTIVATION_TOKEN`. Exit **0**
  raised; **1** refused or the raise service unreachable, why on stderr;
  **2** usage, no token, or not in an enclave. It names no enclave: it is
  the calling process's.
- `severance enclave apps <enclave>`, as the login user: the enclave's
  menu, one app per line, TAB-separated: desktop file id, name, icon,
  generic name, keywords, categories (all but id and name may be empty;
  the last two `;`-separated). Columns are only ever APPENDED. Exit
  **1** when the enclave's launch service is not reachable.
  `severance enclave launch <enclave> <id>`: start that app in the
  enclave, as `app-severance-<id>@<random>.service` like `work run`'s.
  Exit **0** started; **1** refused (not in the menu, or more than 5
  launches in 10 seconds) or unreachable, why on stderr; **2** usage. A
  set `XDG_ACTIVATION_TOKEN` is passed to the app, for its first window.
- **The relay marker**: every notification relayed out of an enclave has
  the ENCLAVE's name as its app name, the originating app's name at the
  front of the summary ("Slack: ..."), and the hint `x-severance-enclave`.
  So anything carrying an enclave's name came through the relay and is that
  enclave's work, whatever the app.

`current` is a value, not a predicate, so a caller does
`e=$(severance current)` and tests `[ -n "$e" ]`. There is deliberately no
separate predicate verb, so the two can never disagree.

Not being in an enclave is not an error, so it is empty output and exit 0. But
being *unable to tell* is: a mangled answer that silently printed nothing would
report a process which IS behind the boundary as personal, and a caller testing
only `[ -n "$e" ]` would believe it. A false negative on a ZDR wall is the one
direction this must never fail in, so an unanswerable question exits 2.

## Integrations

severance ships NO adapter, hook or shim for any consumer. Its CLI is the
interface: anything that needs to know which enclave a process is in calls
`severance current`, and a consumer with a hook directory drops in a one-line
executable that does. That file lives on the integrator's side because it
describes THEIR box, and severance does not place or audit it.

What a box needs from its integrator for the desktop half to work, each
because it changes something severance does not own:

- **The compositor** must support `wp_security_context_manager_v1` and give
  the `severance` sandbox engine its allowlist, and, for sharing a screen,
  a capture source that draws only the enclave's windows. Until it does,
  an enclave gets NO display: there is no fallback that opens the socket
  unrestricted. `severance-display` says so and exits 3.
- **PipeWire** must be started on the config
  `libexec/severance-pipewire-conf` renders, IMMEDIATELY before it starts,
  because PipeWire refuses to start at all when a socket's directory is
  missing. On any error the helper writes the stock config, so the login
  user keeps sound and enclaves lose only video.
- **WirePlumber** must load `share/wireplumber` (the access script and its
  fragment) in the login user's session. Without it a tagged client is
  granted nothing: it fails closed.
- **For `severance raise`**, the compositor must serve
  `xdg-activation/activate-view` on its IPC (wayfire-mods), which raises a
  view only with a live, unspent activation token, and the session must
  carry `WAYFIRE_SOCKET`. Without the method a raise is refused; there is
  no fallback to an ungated focus.
- **A polkit authentication agent** in the session, for `work run` with no
  terminal.
- **Which portal backend serves which interface** (`portals.conf`) is a
  desktop choice; `enclave check` asserts only that ScreenCast goes to wlr.

## Layout

    bin/severance       management + provisioning CLI (self-locating)
    bin/work            the enclave-entry command
    lib/                the implementation, all SOURCED
    libexec/            helpers it runs: work-session and work-launch
                        (entry), severance-display, -notify, -tray,
                        -share-chooser and -pipewire-conf (the desktop)
    share/units/        the system and user unit templates
    share/wireplumber/  the video access script and its fragment
    man/man1/           the man page
    setup.sh            the installer

Installed, those directories are **copied** into one payload tree, with links
into it:

    ~/.local/share/severance/{bin,lib,libexec,share,man}   the payload (a COPY)
    ~/.local/bin/severance              -> <payload>/bin/severance
    ~/.local/bin/work                   -> <payload>/bin/work
    ~/.local/share/man/man1/severance.1 -> <payload>/man/man1/severance.1

    /opt/severance/share/severance/...  the shared payload (root-owned)
    /usr/local/bin/severance            the one published link (integrator)

`bin/severance` finds its own `lib` and `share` by resolving its real path
and reading them as siblings. That is the one mechanism, and it is why every
directory must live inside the one payload: it resolves identically in a
checkout, in the payload, and in a relocated copy, with no path looked up by
name. The nested `<payload>/share` is the cosmetic cost of that invariant.

At runtime an enclave adds:

    /etc/severance/enclaves/<name>      the record
    /home/<account>                     its home, 0700
    /run/severance/<name>/              the share dir, <login>:<account> 0710
    /etc/systemd/system/severance-dockerd@.service   while any wants docker

There is deliberately **no** `~/.local/libexec/severance`. That root is retired;
`setup.sh install` removes it, and `setup.sh check` fails while one survives,
because it is where integrators were once told to source a reader from.

## Safety notes

- The wall is the kernel. `.ignore` files, permission lists, and git config
  are NOT the boundary; never rely on them for it.
- Entering an enclave is always a human prompt, sudo with a terminal and
  polkit without one, and never kept. There is deliberately no passwordless
  `work`.
- Root runs only the root-owned shared install; the root verbs refuse
  anything else.
- The display has no unrestricted fallback, and the video socket fails
  closed without its access script.

## Development

An 80-column limit is enforced by a tracked pre-commit hook. Enable it once
per clone:

    git config core.hooksPath .githooks

`test/run` runs everything and needs no privileges, inside a bubblewrap
JAIL (`test/jail`, vendored from agent-tools; the repo's walls are data in
`test/jail.conf`): no network, no host processes, an empty `$HOME` and
`/run`, a cleared environment, and the installed copy and live registry
masked. A test run on its own is jailed too. `TEST_HOST_REASON=<why>` is
the only way to run on the host. The runner is vendored too (agent-tools'
`lib/test/run`, data in `test/run.conf`): a test passes only when it exits
0 AND its last verdict line is `ok` or `skip`. One that exits without a
verdict (a syntax error, a `set -e` death) fails by name and is re-run
under `sh -x` to show the command that died, because "aborted before it
could assert anything" and "passed" must not look alike.

The enclave verbs are driven unprivileged through documented seams: a scratch
registry (`SEVERANCE_ENCLAVES_DIR`), `SEVERANCE_DRYRUN=1`, and scratch home
and share roots, so a test never creates an account. The desktop helpers are
proven against private instances: a private PipeWire with a stock WirePlumber
(`test/pipewire-access.t`), private buses for the notification and tray
relays, and the work launcher against the real user manager with a harmless
command (in the jail there is no user manager, so that part says it
skipped; it runs only with `TEST_HOST_REASON`).
