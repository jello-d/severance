# Breaking changes, and what each consumer must do

severance's command surface was reorganised around one rule:

> **`severance` is the boundary**: declare it, provision it, audit it, and
> answer questions about it. Config, admin, and query.
> **`work` is the one privileged action**: become the enclave and hand a
> human a session. It answers no questions.

Every non-human consumer now talks to `severance` and only `severance`. That
is the point: an integrator should not have to know about two commands to ask
one question.

All of the following are breaking. Nothing is silently aliased, because a stale
caller must be FIXED rather than quietly served by a shim that hides which
spelling is live.

> **If you are reading this because something broke:** every retired verb
> exits 1 (refuse) and says what replaced it. Never 2: a veto hook reads 2
> as "warn, then proceed", so a stale caller of a retired verb fails closed.
> The latest retirement, the whole group model, is entry 24. Entries 25
> and 26 give the enclave its own display and pulse sockets in its runtime
> dir; 27 adds `severance raise`, 28 `enclave apps` and `enclave
> launch`, 29 an enclave graphical session that follows the display.

## 1. `severance context` is retired

    context resolve   ->  severance current
    context guard     ->  severance guard

`severance context <anything>` now exits **1** and prints the mapping. Not the
conventional 2 for a usage error: 2 means "warn, then proceed" in a veto
contract, and a retired boundary verb must fail CLOSED. Exiting 2 turned a
stale hook into a silently disabled guard, which is the precise failure the
verb existed to prevent.

**The behaviour is not identical.** `context resolve` printed the literal word
`personal` outside an enclave; `severance current` prints **nothing**. That is
deliberate: `personal` was a consumer's word for its own default, invented here
because the old seam had no way to say "I looked, and there is no enclave".
Empty-with-exit-0 says it, and mapping it to whatever a consumer calls its
baseline is the consumer's business.

## 2. `work check` and `work current` are gone

Both moved to `severance current`. There is no predicate verb any more: the
predicate is a test on the value, so the two cannot disagree.

    work check "$PID"        ->  [ -n "$(severance current "$PID")" ]
    work current             ->  severance current

`severance current` prints the profile name or nothing. Exit 0 means it
answered (empty then means "not in an enclave"); exit 2 means it could not
answer, because the pid was malformed or named no live process. Do not collapse
those: `work check` returned 1 for both, which is exactly the conflation being
removed.

## 3. `work` takes a closed verb set

    work                          # unchanged: enter the sole/default enclave
    work <profile>                ->  work enter <profile>
    work <cmd> ...                ->  work run -- <cmd> ...
    work <profile> <cmd> ...      ->  work run <profile> -- <cmd> ...

An unrecognised first word is now a usage error (exit 2) instead of being
treated as a command. That is the fix for the real defect: an unclassifiable
word used to fall through to the sudo re-exec and HANG with no TTY.

## 4. Profile names are linted as DNS labels

`a-z`, `0-9` and hyphen; no leading or trailing hyphen; 63 characters max.
Underscore is now rejected. It is legal in a Unix group and illegal in a DNS
label, so a name like `my_work` used to provision cleanly and then be refused
downstream at use time. `severance init` refuses such a name up front and
writes nothing.

Nothing in the fleet is affected today: the only provisioned profile anywhere
is `manifest`, which is already a valid label.

## 5. `label` is retired, and so is `WORK_CONTEXT`

An enclave has exactly ONE name: the record's filename. `label` was a second,
prettier alias for it, and every read was presentation: the `work` prompt,
the entry banner, two `seal` progress lines, and the `WORK_CONTEXT` export.

Remove `label=` from every record. It is now an unknown key and records fail
loud, so **update records BEFORE deploying this severance**: the reverse order
is a hard parse failure. (An old severance reading a record without `label`
merely prints a duller prompt, so record-first is the safe direction.)

`WORK_CONTEXT` was exported by `work` and read by NOTHING, not in severance,
mux, valet-key, tackup, or any shell rc. It is deleted.

The prompt now uses the profile name. An enclave that wants a different one
sets `PS1` in its own `<work_dir>/.workrc`, which `work` sources last: a
display preference belongs with the enclave, not in the boundary's record.

`runner` now defaults to `<profile>-runner` rather than `<label>-runner`.
Identical wherever label equalled the profile name, which was everywhere.

## 6. `show --shell` is retired

It was advertised as a stable contract for external consumers and had none.
Every integrator reaches severance through `current` and `guard`, one word
and one exit code. A twelve-variable promise nobody used still pinned every
internal name in the reader as public API.

    eval "$(severance show --shell)"   ->  p=$(severance current)

`severance show` remains as a human report. `show --shell` exits 2 and names
the replacement rather than being silently reinterpreted as a profile name.

## 7. service_user / service_overlay / service_overlay_write are removed

The record's own comment already called them dormant ("the retired podman
model used service_user / service_overlay ... unused now"), no profile
anywhere set them, and both code paths were fully guarded on
`[ -n "$WC_SERVICE_USER" ]`, so they were inert. Removed along with
`grant_overlay_acl` and `seal_service_overlay` (~43 lines) and the matching
`check` audit. They are now unknown keys.

## 8. `severance install` configures nothing but itself

It used to write an `include.path` into the user's global git config and drop a
hook into valet-key's config dir. Both are gone. Nobody installing a
work/personal boundary expects it to edit their git config, and special-casing
git -- of all things -- was the tell that it was the wrong layer.

It also ships no adapter for anyone, and audits nobody's config. severance
briefly shipped `share/hooks/` and had `doctor` grade a consumer's hook file;
both are gone. A copy of severance's own verbs living here for a consumer's
benefit could only go stale, and did, leaving deployed copies calling a
retired verb with a guard silently a no-op. And only the tool that DECLARED a
seam can tell a hook that answered from one that merely failed, because it is
the tool that decided what a non-zero exit means there.

severance's CLI is the interface. A one-line hook calling it belongs with
whoever owns the box; checking that hook belongs to whoever declared the seam.

On a provisioned box the install change is a no-op: both were already deferred
to the host. A STANDALONE box wires the git include itself; `severance
install` prints the command.

## 9. `work` knows nothing about the box's shell framework

`bin/work` hardcoded `~/lib/load_helper_funcs` and called `env_load` /
`sh_history_start` by name: one provisioner's private dotfile convention baked
into the boundary, and not even a public tool. It also broke the standalone
case outright, because the interactive rc emitted that source line
UNCONDITIONALLY while the `run` path guarded it, an asymmetry that shows it
was an oversight rather than a decision.

A session's environment (PATH, toolchains, history) is the ENCLAVE's business
and belongs in `<work_dir>/.workrc`, which `work` already sourced last in both
paths. **Move that content there**, or a work session loses it.

## 10. Per-tool config dirs are a TABLE

`share/tools` (severance's defaults) plus `~/.config/severance/tools.d/*`
drop-ins, on the `/etc/profile` + `/etc/profile.d` model. The hardcoded
per-tool code in `seal.sh` and `bin/work` is gone.

`valet-key` is no longer a severance default, because severance has no reason to
know
a credential-slot pooler exists. An integrator that wants it adds a drop-in:

    # tool       env                   dir              seal
    valet-key    VALET_KEY_POOL_ROOT   valet-key-pool   no

Without that drop-in, `VALET_KEY_POOL_ROOT` is not set and valet-key falls back
to its own default pool root, outside the seal. Add it.

## 11. `work_group` and `claude_config` derive

`work_group` defaults to the profile name; `claude_config` defaults to
`<work_dir>/.config/claude`. `severance init` no longer scaffolds either.
Existing records that set them keep working; `severance validate` warns when
`work_group` differs from the profile name.

## 12. The libexec files lost their `.sh`

    ~/.local/libexec/severance/work-context.sh
      ->  ~/.local/libexec/severance/work-context_lib

and the same for every other file in `libexec/`. A filename says what the file
is to its LOADER, not which language it is in: these are sourced fragments,
never run, so they take a `_lib` classifier (`-` separates words in the name,
`_` separates the name from the classifier). `setup.sh` is unchanged, because
that
name is a cross-repo contract every integrator invokes.

Only ONE of these is a published path: **`work-context_lib`**, the reader an
integrator sources to get `wc_load` / `wc_profiles` / `WC_*`. The rest are
internal to `bin/severance` and `bin/work`, which move with them.

**If you source the reader,** find it rather than hardcode it, and accept both
names for one release. `bin/work` already searches a list; a consumer should do
the same:

    for f in "$HOME/.local/libexec/severance/work-context_lib" \
             "$HOME/.local/libexec/severance/work-context.sh"; do
      [ -r "$f" ] && { . "$f"; break; }
    done

The window matters because a consumer's checkout and this package's installed
copy move INDEPENDENTLY. tackup, for one, deploys its shim through a whole-dir
symlink into its own checkout, so the shim changes the instant that repo does,
while severance arrives through a pinned clone that only moves when a sweep
pulls it. A consumer one commit ahead of the installed reader is therefore the
normal state between sweeps, not a rare race. Drop the fallback once every box
has swept past this.

## 13. The install is a PAYLOAD, and `~/.local/libexec/severance` is gone

The install used to leave five symlinks under `~/.local` pointing at the source
tree. It now places a **copy**:

    ~/.local/share/severance/{bin,libexec,share,man}   the payload
    ~/.local/bin/severance   -> <payload>/bin/severance
    ~/.local/bin/work        -> <payload>/bin/work
    ~/.local/share/man/man1/severance.1 -> <payload>/man/man1/severance.1

    ~/.local/libexec/severance                         RETIRED, removed

**One published path moved**, and it is the one from entry 12:

    ~/.local/libexec/severance/work-context_lib
      ->  ~/.local/share/severance/libexec/work-context_lib

**If you source the reader, SEARCH for it.** The snippet in entry 12 names only
the retired root, so it now finds nothing. Put the payload first:

    for f in "$HOME/.local/share/severance/lib/work-context_lib" \
             "$HOME/.local/share/severance/libexec/work-context_lib" \
             "$HOME/.local/libexec/severance/work-context_lib" \
             "$HOME/.local/libexec/severance/work-context.sh"; do
      [ -r "$f" ] && { . "$f"; break; }
    done

The first entry is from entry 14 below; the rest are the retired spellings.

The two retired spellings stay in that list for one release, for the reason
entry 12 gives: a consumer's checkout and this package's installed copy move
independently, so a consumer one commit ahead of the installed payload is the
NORMAL state between sweeps. Here that window is the dangerous direction, not
the harmless one: a module that sources the reader and finds nothing dies, and a
consumer whose ZDR guard is a hook that cannot be executed does not refuse
anything. Drop the two fallbacks once every box has swept past this.

**Why it changed**, because it is not tidiness. severance arrives on a
provisioned box as a pinned clone under `~/.cache/tackup/pkgs/severance`, which
is re-cloned on every sweep and wiped on demand. Every one of those five links
pointed into it, so all five were dangling links waiting for a cache wipe: a
`work` that cannot acquire the group, a `severance guard` that cannot refuse,
and a reader six modules source. The fleet rule is
`shared-notes/_install-placement.md`: an installed artifact is a COPY at its
deployed location, and its links may point between installed locations but never
back into a source tree.

**`severance install` still works from a checkout** and is now a spelling of
`./setup.sh install`. Run from the installed payload it REFUSES, naming
setup.sh, because `bin/severance` self-locates: from the payload the verb's
"package root" is its own destination, and an installer that copies is not safe
to point at its own output. The installer is `setup.sh`, which always sits at
the root of a source tree. `./setup.sh paths` prints every root the package
owns; `./setup.sh check` fails while a retired `~/.local/libexec/severance`
survives.

## 14. `libexec/` became `lib/`, because these files are SOURCED

Every file in severance's implementation directory is sourced, never executed:
`bin/severance` dispatches each verb by sourcing the lib that implements it.
FHS reserves `libexec` for programs a package EXECUTES and never puts on PATH,
and `lib` for what it loads. severance had nothing in the first category, so
the directory is now `lib/` and `libexec/` is gone from the source tree and
from the payload.

**One published path moved**, the same one as entries 12 and 13:

    ~/.local/share/severance/libexec/work-context_lib
      ->  ~/.local/share/severance/lib/work-context_lib

**If you source the reader, SEARCH for it**, using the ladder in entry 13.
The reason is unchanged and worth restating because this is the third time this
path has moved: a consumer's checkout and this package's installed payload move
INDEPENDENTLY, so a consumer one commit ahead of the installed copy is the
normal state between sweeps. A module that sources the reader and finds nothing
dies, and a consumer whose ZDR guard cannot be executed refuses nothing, so the
window is the dangerous direction.

**`SEV_LIB` replaces `LIBEXEC`** as the variable naming that directory. It is
internal (set by `bin/severance`, asserted by `lib/common_lib`), so no consumer
sets it, but a lib sourced out of context now fails naming the right thing.

Nothing else moved: `bin/`, `share/` and `man/` are unchanged, and the payload
is still staged fresh on every install, so no stale `libexec/` survives a
reinstall.

---

# What a consumer needs

The fleet migration these notes describe is **complete**; what follows is the
resulting shape, not a to-do list. An earlier draft of this section prescribed
an intermediate one (a `context` file answering `resolve` and `guard`) and
kept prescribing it after nothing read that any more, which is exactly the
failure mode the notes above are about.

**The whole interface is two commands.**

    severance current [PID]   which enclave is this process in?
                              exit 0 answered (a name, or nothing when it is in
                              none); exit 2 could not answer
    severance guard           may this proceed here?
                              exit 0 ok; exit 1 refuse, message on stderr

Nothing else is a contract. `show` is a human report, and there is no
eval-able dump of internals.

**A session manager** that wants to name the context runs `severance current`
and takes the word. mux does exactly that as its `context-command`, with no
hook file: empty output or a non-zero exit means its baseline, which is what
"not in an enclave" and "could not tell" should both produce there.

**A credential router** that wants to select an account and refuse an
incoherent launch calls both verbs. valet-key does that through two hook
DIRECTORIES, a selector and a veto, where a hook's directory is the verb,
so its integration is one line in each, and neither package names the other.
Those files belong to whoever configures the box.

**Anything else** is the same shape: call the verb, read the exit status.
severance ships no adapter, hook or shim for any consumer, and audits none of
their config. If a consumer's seam has a shape severance's CLI does not fit,
the adapter for it lives with the consumer or the integrator, never here,
where it would be a copy of our own verbs going stale behind our back.

## 15. The default marker no longer chooses an enclave for `work`

Bare `work`, and `work run -- CMD` with no profile, now pick a target ONLY
when exactly one is configured: the enclaves you own plus any group-model
profiles. With two or more, `work` refuses, exit 1, and lists them, even when
`severance use <name>` has set a default.

Before, the default marker won. On a box with a new enclave beside an old
profile, bare `work` silently entered whichever one the marker named, which
is the wrong-enclave mistake `work` exists to make impossible.

**If you call `work` from a script**, name the target:
`work enter <name>` or `work run <name> -- CMD`. Inside a group-model
session, a nested bare `work` still means that session's own profile.

The marker itself is unchanged, and so is every other reader of it.

## 16. New contract: `severance enclave-of pid|uid`

An ADDITION, recorded because every contract is: which enclave ANOTHER
process, or an account, is in. For a consumer outside the enclave, such as a
window manager tool asking about a window's client. Runnable by anyone.

    severance enclave-of pid PID   exit 0 = the enclave's name on stdout
    severance enclave-of uid UID   exit 1 = in none (silent)
                                   exit 2 = could not answer (a bad
                                            argument, no such process, or an
                                            unreadable record that could be
                                            its account's)

The keyword is required: a pid and a uid are both plain numbers, and nothing
guesses which was meant. Both share their implementation with `current`, so
the answers cannot disagree. While the group model exists a pid is also asked
about it, which a uid cannot be; the return contract is the same either way.
(A uid-only form of this verb existed for an hour on 2026-11-02 and was never
consumed.)

**Key on the name, not the uid.** A forget and re-provision can hand the
same enclave a different uid, and a freed uid can later belong to someone
else, so a consumer that remembers a window or a process should store the
name this returns. Resolve when the thing appears, not later.

## 17. `severance current` takes no PID

`current` answers for THIS process only. Asking about another one is
`severance enclave-of pid <PID>` (entry 16), which says "in none" with exit
1 rather than `current`'s empty exit 0: "where am I" and "where is that" are
different questions with different callers, and each now has one shape.

    severance current "$PID"   ->   severance enclave-of pid "$PID"

The old spelling fails loud, exit 2, naming the replacement. Every consumer
found calls `current` bare, so none needed to change.

## 18. The share dir gains `enclave/tray-bus`; `portals.conf` is not ours

Two changes to what an enclave's share dir and home hold.

**A published path, added.** Each enclave's tray icons are reachable at

    /run/severance/<enclave>/enclave/tray-bus

a PRIVATE message bus carrying only the enclave's tray items, each under a
well-known name `org.kde.StatusNotifierItem-<pid>-<n>`. A tray host joins
it, owns `org.kde.StatusNotifierWatcher` there, and the items register with
it; calls to an item reach the app only for the StatusNotifierItem and
dbusmenu methods (and Properties reads of those interfaces), and nothing of
the enclave's own bus is reachable. It is served by the ENCLAVE, from the
user unit `severance-tray@<enclave>`, so a missing socket means that
session is not running and should read as an empty tray. (The first
version, earlier the same day, was a name-filtering proxy of the enclave's
bus; it could not carry an item served by a connection that owns no name,
which is how Chromium apps serve theirs, so it was replaced before use.)
`enclave/` is the account's, setgid to the owner's primary group (2710);
only that group connects. The share dir is `severance enclaves` field 5.

**A file, given up.** Provision no longer writes the enclave's
`.config/xdg-desktop-portal/portals.conf`. Which backend serves which portal
interface is a desktop choice, so it is the integrator's; severance still
writes the wlroots portal's chooser config, and `enclave check` now FAILS
when no portals config exists or one does not route ScreenCast to wlr. An
integrator that relied on severance's file must place its own.

## 19. `severance enclaves` publishes the enclave's sockets

An ADDITION: four columns appended to each line, after the share dir.

    6  display   <share>/wayland-0          the restricted Wayland socket
    7  audio     <share>/pulse              a pulse native socket
    8  video     <share>/pipewire-0         the PipeWire socket
    9  tray      <share>/enclave/tray-bus   the tray bus (entry 18)

Absolute paths, the same strings the enclave's own environment carries
(WAYLAND_DISPLAY, PULSE_SERVER without its `unix:`, PIPEWIRE_REMOTE). A
consumer that composed `<share>/<name>` itself should read the column
instead: those names were never a contract, and the day one moves, a
composed path fails with nothing to say why. A reader taking fields 1 to 5
by number is unaffected; one that required EXACTLY five fields must accept
more, since columns are only ever appended.

## 20. `work run` with no terminal asks through polkit

Before, `work run <enclave> -- CMD` with no terminal refused, saying "no
terminal to authenticate on". Now it asks through POLKIT: `pkexec --user
<account>` runs `libexec/work-launch` from the shared install, which starts
CMD as a transient unit in the enclave's running user manager and returns
once it has started. pkexec's default action is auth_admin, never kept, so
every launch is a human prompt (a fingerprint works where polkit's PAM
stack has it).

Exit status: the launch's (0 once started); **126** when the prompt was
dismissed, with no fallback, because the human said no; **1** with the
phrase **"no terminal to authenticate on"** when nobody could be asked (no
pkexec, no polkit agent, failed authentication, or no launcher installed).
That phrase is now a CONTRACT: a launcher may key a terminal fallback on
it, and changing it is a breaking change. `work enter` never uses polkit:
an interactive shell needs a terminal.

## 21. An enclave's WAYLAND_DISPLAY is relative: `wayland-0`

Inside an enclave, WAYLAND_DISPLAY was the socket's absolute path
(`/run/severance/<enclave>/wayland-0`). It is now `wayland-0`, resolved in
the account's own runtime dir, where the user unit
`severance-runtime@<enclave>` links `$XDG_RUNTIME_DIR/wayland-0` to that same
socket at every start of the enclave's manager.

An absolute value is valid, and libwayland has accepted one for years; the
change is for the tools that join `$XDG_RUNTIME_DIR` and `$WAYLAND_DISPLAY`
themselves and get an absolute value wrong (a session manager reported the
display dead for exactly that reason, measured inside an enclave).

**Nothing published moves.** The socket's absolute path is still column 6
of `severance enclaves`, and a consumer outside the enclave should keep
reading it there. `severance enclave check` verifies the link, as root.
(Entry 25 later moves the socket itself, and retires the link.)

## 22. The notification relay carries the click's activation token

An ADDITION to the relay (entry 18's sibling): when the login user's
notification daemon sends `ActivationToken(id, token)` for a click, the
relay now delivers it to the enclave app, BEFORE the matching
`ActionInvoked`, as the daemon sent them. An app that raises its window on
a click (the notification spec's way to do it on Wayland) now can, from
inside an enclave.

The token is the login user's, minted from the real click, and the
compositor only lets it activate a surface of the client that presents it,
so it grants an enclave nothing but raising its own window, once. It
crosses as untrusted data: printable ASCII, at most 256 characters,
otherwise dropped with a log line. Nothing about an existing consumer
changes; the enclave side simply advertises one more signal.

## 23. An enclave app's unit has a standard name; `work run --app-id`

A command `work run` starts WITHOUT a terminal (entry 20) ran in an
anonymous transient unit, `run-p<pid>-i<n>.service`, so nothing could tell
one enclave app from another or target one with a policy. It now runs in a
unit named by systemd's desktop-application convention
(systemd.io/DESKTOP_ENVIRONMENTS), in `app.slice`:

    app-severance-<ApplicationID>@<RANDOM>.service

`severance` is the launcher segment and is the same for every enclave: the
unit's account (`user@<uid>.service` above it) already says which enclave.
`<ApplicationID>` is the new `work run [enclave] --app-id <id> -- CMD`,
a desktop file id with or without its `.desktop`, else the basename of the
command's argv[0], as the convention says. It is `systemd-escape`d, so a
`-` in it is `\x2d` and cannot split the name; an id containing `/` is
refused. `<RANDOM>` is eight hex digits, a fresh one per launch.

What a consumer can rely on, and what severance deliberately does not do:
the NAME is the interface. Measured on systemd 259, all three of these
drop-in directories in a user-manager search path reach such a unit, so an
integrator targets every app, every enclave app, or one app by id, with no
help from severance:

    app-.service.d/                    every app that follows the convention
    app-severance-.service.d/          every enclave app
    app-severance-<id>@.service.d/     one app (the template's drop-in)

and the cgroup tree under `user@<uid>.service/app.slice/` is a
world-readable report of which enclave apps run and with what limits.
severance knows, applies and reports no such policy.

The `--slice=app.slice` is explicit because an `@` instance otherwise
lands in a slice systemd generates per template. With a terminal, `work
run` runs the command attached, in no unit, so the id is accepted and
unused. Callers that pass no id keep working, with the argv[0] name; a
caller that wraps its command (`sh -c ...`) should pass `--app-id`, or
every launch is named `sh`.

## 24. The group model is removed

Every enclave is an account now (entries 15 to 23), and no box runs a
group-model profile, so the model's last code goes. Its verbs exit **1**
saying so, never 2, for the reason entry 1 gives:

    severance list | show | use | init      the profile records
    severance seal | runner | check         the wall, its runner, its audit
    severance validate | doctor             the record lint, the report
    severance guard                         the ZDR refuse

`guard` is not restated by uid. It refused a process inside a work tree
without the enclave group; a personal process cannot enter an enclave home
at all, so the kernel already refuses what it would, and nothing calls it.
A hook that does must be removed, and fails closed until it is.

`severance forget` takes only an enclave. `current` and `enclave-of pid`
answer by uid alone: a process holding a retired enclave group is in no
enclave. `work` enters only registry enclaves; a profile name is "no such
enclave", and the session it gave (the group, `WORK_HOME`, the tools
table's variables, `.workrc`, a runner's `DOCKER_HOST`) is gone. An
enclave's environment is its own `environment.d`.

THE READER IS GONE, and it was a published path: an integrator that
sources `<payload>/lib/work-context_lib` for `wc_load` / `WC_*` must stop
BEFORE this lands, because the file no longer ships. What it answered has
no successor: the enclave's own account and home replace every `WC_*`
value, and `severance enclaves` is the registry.

`setup.sh paths` no longer declares a user config root (the profile
records and the generated git fragment), and `setup.sh check` no longer
runs `severance check`. Removed from the package:

    removed  lib/work-context_lib (the reader), and the seal, runner,
             check, validate, doctor, guard, profile and forget libs
    removed  share/tools
    removed  share/runner/docker-sock.service
    removed  share/enclave/CLAUDE.md

## 25. The display socket is the enclave's own; `enclave display-client`

The enclave's restricted display socket moves out of the share dir into
the account's OWN runtime dir, and the enclave binds it:

    was  <share>/wayland-0              bound by the login user, linked
                                        from $XDG_RUNTIME_DIR/wayland-0
    now  /run/user/<uid>/wayland-0      bound by the account

An AppArmor-confined app's stock policy admits only a display socket under
`/run/user/*/` that its own uid owns, so confined apps in an enclave could
not open the old one (measured: evince, "Failed to open display", the
kernel naming the share-dir socket). The new one is exactly what that
policy expects, so no policy of ours is needed.

**Column 6 of `severance enclaves` changes** to the new path, and is `-`
while the account does not exist. It is reachable by the ENCLAVE only, so
a consumer running as the enclave (WAYLAND_DISPLAY for a tool run as the
account) keeps working by reading it. A consumer running as the LOGIN
USER can no longer connect to it; to probe it, use the new verb:

    severance enclave display-client <name> <cmd> [arg...]

runs `<cmd>` in place with WAYLAND_SOCKET set to a client connection on
the enclave's display socket (libwayland clients such as `wayland-info`
accept it); exit 1 when the display is not open or its service is not
running. A consumer that tests column 6 with `-S` as the login user now
sees nothing there and must not read that as "no display": switch to the
verb.

Inside the enclave nothing changes: WAYLAND_DISPLAY is still `wayland-0`
(entry 21), now the socket itself rather than a link.

The user unit `severance-runtime@<enclave>` (the link) is RETIRED:
provision stops, disables and removes it, and `enclave check` fails while
it remains. Its replacement is `severance-display-enclave@<enclave>`, the
enclave's end of the display; `severance-display@<enclave>` keeps its
name and is the login user's end. `enclave check` now asserts the handoff
is served and that the display socket, when open, is the account's own
socket and not the old link.

## 26. An enclave's PULSE_SERVER is its own socket

Inside an enclave, PULSE_SERVER was the share dir's socket
(`unix:/run/severance/<enclave>/pulse`). It is now the account's OWN
`unix:/run/user/<uid>/pulse/native`, which the new user unit
`severance-pulse@<enclave>` binds and relays, bytes and passed fds alike,
to that same share-dir socket. An AppArmor-confined app's stock policy
admits only `owner @{run}/user/*/pulse/native`, so confined apps in an
enclave could not reach the old one.

**Column 7 of `severance enclaves` does NOT move:** it is still
`<share>/pulse`, the socket the OWNER's pipewire-pulse serves, which is
what an integrator renders into that daemon's `server.address`. What
changes is that column 7 is no longer the string the enclave's own
environment carries (entry 19 said it was): the enclave reaches it only
through the relay. A consumer that compared the two must stop.

Every enclave client now reaches pipewire-pulse from the relay's process,
so a pid the server reads off the socket is the relay's; the app's own
properties (its name) are unchanged, since pulse clients send them.
`enclave check` asserts the account's socket is there, as root.

## 27. `severance raise`, a new contract

An ADDITION, so nothing existing breaks; recorded because it is a new
machine interface an integrator wires:

    severance raise <pid>...

run AS an enclave account, raises the enclave's window belonging to the
nearest of the pids (a process chain, nearest first), spending the click's
`XDG_ACTIVATION_TOKEN`. Exit 0 raised; 1 refused or the raise service
unreachable (why on stderr); 2 usage, no token, or not in an enclave. It
names no enclave: it is the calling process's.

Wire it as the hook of whatever, inside the enclave, holds a click it
cannot raise a window for (a terminal multiplexer's focus hook), passing
that tool's process chain as arguments. severance reads no other tool's
variables: the adapting is the integrator's.

It needs the new user unit `severance-raise@<enclave>` (the login user's
end, which provision installs and enables) and a compositor serving the
token-gated `xdg-activation/activate-view` on its IPC (wayfire-mods), with
`WAYFIRE_SOCKET` in the session. Without that method a raise is refused,
never done ungated.

## 28. `severance enclave apps` and `enclave launch`, new contracts

ADDITIONS, recorded because an integrator's menu wires them:

    severance enclave apps <enclave>          the enclave's own menu
    severance enclave launch <enclave> <id>   start one, no prompt

`apps` prints one app per line, TAB-separated: desktop file id, name,
icon, generic name, keywords, categories (all but id and name may be
empty; keywords and categories `;`-separated, as in a desktop entry), so
a launcher can match them as it matches its own. Columns are only ever
appended. Exit 1 when the enclave's launch service is not
reachable. `launch` exits 0 started, 1 refused (an id not in that menu,
or more than 5 launches in 10 seconds) or unreachable, 2 usage; a set
XDG_ACTIVATION_TOKEN goes to the app.

A menu built from these needs no prompt, where one built from the login
user's own entries and `work run` needs one per launch: only an id
crosses and the enclave runs its own entry, with no arguments. Its list
is the ENCLAVE's (system apps and the account's own), not the login
user's. `work run` is unchanged and still the way to run anything else.

New user unit `severance-launch@<enclave>`, the enclave's end, installed
and enabled by provision; `enclave check` asserts its socket is served.

## 29. An enclave's graphical-session.target follows its display

ADDITION. In an enclave's (lingering) user manager, the stock
`graphical-session.target` is now active exactly while the login user's
session holds the display lease: severance-display-enclave@<enclave>
starts `severance-graphical@<enclave>.target` (which BindsTo it) when it
grants the lease and stops it when the lease ends. Before, nothing in the
enclave started it, so the stock portals (PartOf= and After= it) died
with the display at logout and a re-activation before the next login
failed with no display.

A unit in the enclave that needs the display: `PartOf=`, `After=` and
`WantedBy=graphical-session.target`. Such a unit starts after the display
socket exists and stops at logout. Never start
`severance-graphical@<enclave>.target` by hand: it is the lease's.

New user unit file, installed by provision, never enabled; `enclave
check` asserts it is current.

The enclave's stock `xdg-desktop-portal` and `xdg-desktop-portal-gtk`
get a drop-in in the account's own `~/.config/systemd/user`, written by
provision: a D-Bus activation before the graphical session WAITS for it
(ExecStartPre, no start timeout) and completes at the next lease. It is
never refused, because dbus-daemon learns only of a start that could not
be queued: a queued start that fails holds every caller for the 120 s
activation timeout, a login inside it included. `enclave check` (as
root) asserts both drop-ins are current.
