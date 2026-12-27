# 0109: One app, several hosts at once

Status: proposed (2026-12-02).

## Context

- The user: "Can the app connect to several hosts? I also want to think about spreading work across them."
- Both apps save several hosts (`HostStore`: a client-made UUID, a name, the SSH target, one `lastUsed`). `NextModel` holds one host: the link, the `V2Client`, the resume token, the Inbox, the terminals, Routines, loops, paused Tasks, Workspaces, the host report (ADR 0105) and Settings. Connecting to another host calls `forget()` and drops all of it. ADR 0071: "One host and one wire."
- `V2Client` (Swift and Kotlin) and `DemoChannel` keep only instance state. Several can run side by side.
- Every id on the wire is local to one host. Inbox ids are `i<n>` from a counter in `inbox.json`, terminal ids are herdr-core addresses (`t21`), and channel numbers count per connection. Workspace names are the user's. The apps key lists, selection, navigation and accessibility ids on these bare ids.
- `welcome` carries no host identity, and the daemon has none. On the Mac, "This Mac" is a flag, not a saved host, so the Mac app can reach one daemon both through its socket and through an SSH entry.
- On Android two windows can already reach two hosts (ADR 0029), and the Mac can open several windows. Neither gives one Needs you across hosts, and the iPhone has one window.
- A Workspace is host-local. `workspaces.toml` names absolute paths, each host has its own clone of a repo, and the Routines, Bots, connections (Keychain) and subscriptions live on that host.

## Decision

1. **A host says who it is.** `welcome` gains `host: {id, name}`.
   - `id`: 128 random bits, made at the daemon's first start and kept in `<daemon dir>/host-id`.
   - `name`: the computer name (`scutil --get ComputerName` on macOS, else `hostname`).
   - An app connects once per `id`. A saved host and "This Mac" that reach the same daemon are one host. An older daemon sends no `host`, and the app keys it by its saved entry.
2. **One connection per host per app process.** A `HostConnection` holds what `NextModel` holds per host today. `NextModel` becomes the merged view over the connected hosts. Windows share the connections. On Android this replaces ADR 0029's one connection per window.
3. **Every id is qualified by its host.** The apps key on `(host, id)` for lists, selection, navigation, loops, channels and accessibility ids. Requests still carry the bare id and go to that host's client. The wire does not change for this.
4. **Which hosts connect.** `HostStore` replaces `lastUsed` with a `connect` flag on each host. An existing `lastUsed` becomes `connect = true`. At start and on foreground the app connects every flagged host, in parallel. Settings › Hosts has a switch per host. Disconnect in the host menu clears the flag of that host.
5. **The host mark.** It shows only while two or more hosts are connected. With one host every screen stays as it is.
   - The mark is the host's name, cut to 8 characters. The host editor can change it.
   - Task rows show it after the place. Inbox rows show it after the origin. Workspace group headers show it.
6. **A Workspace is per host.** The same name or the same repo on two hosts makes two Workspaces and two groups, for example `muxa · mini` and `muxa · studio`. The app never merges them. Their connections, logins, branches and Bots differ, and the group shows where a Task runs. ADR 0110 pairs them by repo remote, only for moving work.
7. **Merged lists.**
   - Needs you and Recent take every host, in ADR 0106's order.
   - Workspace groups are sorted by Workspace name, then by host.
   - The tablets keep their state groups. Their rows carry the mark.
   - The Inbox keeps each host's order. The merged list interleaves the hosts in a device-local order. A move between two items of one host goes to that host too. A move across hosts stays on the device.
   - Bots and Routines are listed per host, with the mark.
8. **A host that is not connected.** Its rows stay, dimmed and read-only, with "as of" the last update. Its Workspace group and status line say Reconnecting or Offline. The other hosts keep working. Its rows go when its `connect` flag is cleared. While it is offline its Tasks are not in Needs you, since their state is not known.
9. **Status and resources per host.** ADR 0105's summary shows one line per connected host: a dot, the mark, then CPU, memory and free disk. A tap opens Settings › Host for that host. `host-watch` runs only for hosts whose line is on screen.
   - The Mac: lines at the foot of the Focus sidebar and in the strip at the foot of Home.
   - The iPad and the Android tablet: one card per host in the sidebar footer. The host menu reads "2 hosts · 1 reconnecting". The Android tablet has one row for all hosts since ADR 0140.
   - The phones: a Hosts card at the top of the Workspaces tab, and the chip in the Inbox title shows the hosts' state.
10. **Start Task picks a host.** The sheet gains a Host row above Workspace. The default is the host of the place it was opened from (a Workspace group, an item, a Task), else the host last used to start a Task. The Workspace list, the agent and its subscription come from that host. A host that is not connected cannot be picked.
11. **Settings are per host.** Settings › Hosts lists the hosts. Workspaces, Bots, Subscriptions, Usage and Host resources are under each host. Appearance, Terminal and Keys are the device's and stay global.

### The mock

The iPhone Workspaces tab with two hosts, `studio` reconnecting:

```
Workspaces                         (+)
┌────────────────────────────────────┐
│ ● mini    CPU 12% · Mem 92% · 41G  │
│ ● studio  Reconnecting…            │
└────────────────────────────────────┘
┌ Needs you ─────────────────────────┐
│ ● Fix resume after sleep           │
│   muxa · fix-resume branch [mini]  │
└────────────────────────────────────┘
┌ Recent ────────────────────────────┐
│ ● Host resources page        done  │
│   muxa · host-resources [mini]     │
└────────────────────────────────────┘
┌ muxa [mini] ─────────────── 3 Tasks┐
│ ● Fix resume after sleep needs you │
│ ● Host resources page        done  │
│ ● Claude in Chrome        working  │
│ + New Task                         │
└────────────────────────────────────┘
┌ muxa [studio] ───────────── 2 Tasks┐  dimmed, read-only
│ ● Android release build            │
│ ● Review PR #412                   │
│ Reconnecting… · as of 10:42        │
└────────────────────────────────────┘
```

The Mac Focus sidebar shows the mark on the Needs you and Recent rows and on each Workspace header, and one status line per host at its foot. The tablets keep their state groups, with the mark after each row's path. Start Task gets a Host row above Workspace.

## Consequences

- The user sees one Needs you across hosts on every device, the iPhone included, and starts a Task on the host they pick.
- In the foreground the app holds one SSH session and one `watch` stream per connected host. `watch` sends only on changes, so an idle host costs SSH keepalives. In the background nothing changes: the iOS app already drops its connections and resumes them with their tokens.
- `NextModel` on both platforms splits into a per-host connection and a merged view. Most views change from bare ids to `(host, id)`.
- The protocol adds `welcome.host`. `protocol/PROTOCOL-v2.md`, the Rust, Swift and Kotlin types and both demo servers change together. The demos can play a second host with its own content.
- Inbox order across hosts is the device's. The iPhone and the Mac may show the same items interleaved differently.

## Alternatives not taken

- **Several apps or windows, one host each:** works today on the Mac and Android, but gives no shared Needs you, and is not possible on the iPhone.
- **Merging Workspaces of the same name or repo into one group:** it hides where a Task runs, and two hosts' Workspaces differ in connections, logins and branches.
- **A host that relays the other hosts:** it needs host-to-host trust and a listener, which ADR 0019 rules out. The app already holds an SSH connection to each host.
- **Cross-host Inbox order kept on one host:** it needs a "home" host for the order and fails when that host is offline. It can come later if the device order is not enough.

## Not decided

1. Whether a host cap or a "connect only on Wi-Fi" switch is needed on the iPhone.
2. ~~Whether a Bot's page lists the Bots of every host or one host at a time.~~ Every host; see addendum 2.

## Addendum (2026-12-02): as built

S1a to S1e are built on the host, in MuxaKit, the iOS and Mac apps, and Android. Where the build differs from the decisions above, or settles them:

1. **Qualified ids are strings.** Each host gets a number for the app's run, in the order it first connects. The first host keeps bare ids (`t3`, `i5`); the others get `t3@1`. One host looks as it always did, so the UI tests' ids hold. Chat, Reader and channel numbers get app-wide numbers too.
2. **One host at a time for Settings, Routines, Bots, Usage and Host resources.** Addendum 2 replaces this for Bots and Routines. They show the "host in scope", with a Host picker on top while several hosts are shown. A Routine and a Bot carry no host on the wire, and a Bot lives on one host. This settles Not decided 2. Capture adds to the host in scope.
3. **Marks** show while two or more connections are kept, offline ones included. An offline host's dimmed rows keep their mark.
4. **Later** moves the item to the end of the device's order and sends `inbox-later` to its host. The merged Inbox has no separate Later section.
5. **The same host twice** (This Mac and an SSH entry to the same daemon): the second connection steps back once `welcome.host.id` matches. Settings › Hosts says so on its row.
6. **Layouts.** The phone groups Tasks by (Workspace, host), in name order, then the user's host order. The tablet keeps its state groups, with a mark on each row. The Mac's Focus sidebar shows one group per (Workspace, host).
7. **Try the Demo on Android** replaces the saved hosts for the session; their switches stay on. `-demo2` (iOS and Mac) and `--ez demo2 true` (Android) start two demo hosts, "Demo" and "Studio", whose ids collide on purpose.
8. **The host editor** has a Mark field (8 characters at most) and keeps the host's switch when it saves.

## Addendum 2 (2026-12-02): Bots across hosts

Status: accepted (2026-12-02). The user approved the mock below; it is built in every app.

The user: "BotのページもFocusのページみたいに全Host混ぜる表示の方がいい" (the Bot page should mix every host, as Focus does). This replaces addendum 1, item 2, for Bots and Routines. Settings, Usage and Host resources keep the host in scope and its picker.

1. **One list.** Bots lists the Bots of every shown host. It groups by (Workspace, host) in name order, then the user's host order, as Focus does. Group headers carry the mark, and two hosts' `pr-watch` in `app` are two rows.
2. **A Bot lives on one host.** Its page carries that host, not the scope. Its header shows the mark. Its chats, runs, Routines, Talk and settings come from that host and go to it.
3. **Routines without a Bot** are one section across hosts, each row with its mark. "Routines are off" lines show per host.
4. **New Bot** has a Host row, defaulting to the group's host or the host last used. Ask a Bot from an item and Talk use the item's or the Bot's host.
5. **A host that is not connected** keeps its Bots dimmed and read-only with "as of", as its Tasks do. Its Bots do not count in the dots.
6. **Opening a Bot's terminal** from Focus, Needs you or an item picks the Bot by (host, Workspace, name).
7. **The picker leaves Bots.** To list every host's Bots, the app reads `settings` and `routines` from each connected host when Bots opens, not only from the scope host.

The mock: the iPhone Bots tab, with `studio` reconnecting:

```
Bots                                (+)
┌ app [mini] ────────────────── 2 Bots┐
│ ● pr-watch     1 needs you      ›   │
│ ○ release      next 09:00       ›   │
└─────────────────────────────────────┘
┌ app [studio] ──────────────── 1 Bot ┐  dimmed, read-only
│ ○ pr-watch     as of 10:42      ›   │
└─────────────────────────────────────┘
┌ site [studio] ─────────────── 1 Bot ┐  dimmed, read-only
│ ○ copy-review  as of 10:42      ›   │
└─────────────────────────────────────┘
┌ Routines without a Bot ─────────── 2┐
│ ● nightly-backup [mini]    failed   │
│ ○ dependency-digest [studio] 08:00  │
└─────────────────────────────────────┘
```

The Mac's Bots sidebar has the same groups with the mark on each header and no Host picker. A Bot page header reads `pr-watch · app [mini]`. The iPad and the Android tablet show the phone's list in their sidebar.

As built:

1. **Keys carry the host.** A Bot pick is (host, Workspace, name). A Routine's id is `workspace/name`, qualified as Task ids are (`site/link-check@1`). Accessibility ids follow the same rule: `bot.app.pr-watch` on the first host, `bot.app.pr-watch@1` on the others.
2. **A Bot's page binds its editors to its host.** The shared settings editors (Routine, Soul, rename, remove) read and write the host the page passes down; Settings still passes the host in scope.
3. **Routines are off** lines show per host on the Mac, each with its mark. iOS and Android show no such lines yet, as before this addendum.
4. **The Mac's Focus foot** counts running and failed Routines across hosts.
5. **The two-host demo** gives Studio a `pr-watch` in `app`, named as Demo's on purpose, a `copy-review` in `site`, and `link-check`, a Routine without a Bot. Studio no longer reports Demo's `pr-watch` counts.
