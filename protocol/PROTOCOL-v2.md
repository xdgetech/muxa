# muxa protocol v2

Status: draft (2026-11-21), built in slices B1–B3 (resume: B3) of `docs/plan.md`. ADR 0067. Since F5 (ADR 0071) it is muxa's only protocol.

## Transport

- A client on another device runs `muxa-bridge connect` over SSH exec. The bridge relays stdin and stdout to the server's socket and adds nothing.
- A device key whose `authorized_keys` line forces `command="…/muxa-bridge"` still reaches v2: sshd runs `muxa-bridge` with the client's command in `SSH_ORIGINAL_COMMAND`, and when its last word is `connect` the bridge relays as `muxa-bridge connect` does. The key can run nothing else.
- A client on the host connects to the server's Unix socket directly: `server.sock` in the daemon's directory (`$XDG_STATE_HOME/muxa`, else `~/.local/state/muxa`), beside v1's `daemon.sock`.
- The socket is mode 0600 in a 0700 directory; the server checks the peer's uid.

## Frames

Every byte in both directions is a frame:

```
[channel u32 LE][kind u8][len u32 LE][payload: len bytes]
```

A payload is at most 16 MiB. An unknown kind or an oversized frame ends the connection.

| Kind | Name | Payload |
|---|---|---|
| 0 | DATA | channel 0: one JSON control message. Terminal channel: see below |
| 1 | CREDIT | u32 LE: output bytes the client consumed |
| 2 | CLOSE | the channel is over. From the server: a JSON exit `{"reason","exit_code","signal"}` |
| 3 | RESIZE | client → server: u16 LE cols, u16 LE rows |
| 4 | ACK | server → client: u64 LE, the input sequence number just applied |

## Terminal channels

The server opens one channel per attach. Channel numbers are the server's.

- **Output** (server → client DATA): `[offset u64 LE][bytes]`. `offset` is the position of the first byte in the stream since its last paint. A paint starts at offset 0.
- **Paint:** before a paint, the server sends the control message `paint` with the channel. The client then resets its terminal emulator. A paint follows an attach, and a resume the server's buffer cannot cover.
- **Input** (client → server DATA): `[seq u64 LE][bytes]`. `seq` starts at 1 per channel and grows by 1. The server applies each `seq` once and answers ACK. A repeated `seq` (after a resume) is acknowledged again, not applied again.
- **Credit:** each channel starts with 256 KiB of output credit. The client sends CREDIT for the output bytes (not headers) it has consumed. With no credit left, the server stops reading the terminal for this client, and the backend's own flow control slows the program.
- **Resize** (client → server RESIZE): the terminal takes this size while this client is its last active viewer. The program redraws itself; no paint is sent.
- **Close:** the client sends CLOSE to detach. The server sends CLOSE with the exit when the program ends or the terminal goes away.

## Control messages (channel 0)

JSON objects with `type`. A request has an `id` (u64, chosen by the client). The server answers `{"type":"reply","id",...}` or `{"type":"error","id","code","message"}`. Messages without `id` are notifications.

### Handshake

The client's first frame is `hello`. The server answers `welcome`, or `error` and closes.

```json
{"type":"hello","version":2,"client":"muxa-ios 1.3","resume":null}
{"type":"welcome","version":2,"server":"muxa 0.1.0","backend":"herdr-core 0.1.21","token":"…","resumed":[],
 "host":{"id":"3f9c…","name":"studio"}}
```

`token` identifies the client's session for a resume.

`backend` is `null` when the host has no herdr-core (ADR 0111). The server then answers `host-check` and the Settings requests; every request that needs terminals gets `error` with code `backend`. The next connection tries herdr-core again.

When `muxa-bridge connect` cannot reach the daemon, it writes `{"type":"error","id":null,"code":"daemon","message"}` instead of `welcome`, then exits with 1.

`host` says which host this is (ADR 0109). `id` is 32 hex digits, made at the daemon's first start and kept in `<daemon dir>/host-id`. `name` is the computer's name. A client connects once per `id`: two saved entries that reach the same daemon are one host. A server without an identity leaves `host` out.

### Resume

A client that lost its connection sends `hello` with `resume`: its token and, per open channel, where it stopped.

```json
{"type":"hello","version":2,"client":"muxa-ios 1.3","resume":{"token":"…","channels":[
  {"channel":1,"terminal":"t7","offset":20480,"input_seq":12,"cols":120,"rows":40,"history":0}]}}
{"type":"welcome",…,"token":"…","resumed":[{"channel":1,"input_seq":13}]}
```

- `offset` is the next output offset the client expects. `input_seq` is the last input it got an ACK for.
- When a client goes away, the server keeps its attachments for 10 minutes. Each keeps reading its terminal into a buffer of the last 256 KiB, in memory only.
- `resumed` lists the channels that go on, with the same numbers. A channel not listed is over (its terminal is gone, or the request was not valid). The server never gives a named channel number to a new attach.
- If the buffer still holds `offset`, output continues from `offset` with no paint. Otherwise the server attaches the terminal again at `cols`×`rows` and sends a paint.
- `resumed[].input_seq` is the last input the server applied. The client resends its unacknowledged input after it; the server acknowledges a repeated `seq` without applying it again. `null` means the server cannot tell (its state for the channel is gone, for example after a restart). The client then drops its unacknowledged input instead of sending it again, and the server applies only `seq` above the client's `input_seq`.
- Credit starts again at 256 KiB on each resumed channel.
- `token` in `welcome` is the same when the server found the session, and a new one otherwise.
- If a connection with the same token is still open (the client changed networks before the server noticed), the server closes it and takes over its attachments.
- A program that ended while the client was away: the client gets the output it missed, then CLOSE with the exit.

### Requests

| Request | Reply |
|---|---|
| `{"type":"terminals"}` | `{"terminals":[Terminal...]}`: the live terminals |
| `{"type":"attach","terminal","cols","rows","history"}` | `{"channel"}`. A `paint` notification and the first output follow |
| `{"type":"detach","channel"}` | `{}`. Same as CLOSE on the channel |
| `{"type":"start-task","workspace","title","goal"?,"places"?,"connections"?,"mcp"?,"plan"?,"loop"?,"bot"?,"chrome"?,"agent"?,"thread"?,"project"?}` | `{"terminal":Terminal,"existing"}`: the Task's agent terminal. `agent`: see The agent of a Task. `thread` and `project`: see Threads and Projects. `loop` (LoopSpec) also starts its Task Loop. `bot` talks to a Bot; see Talking to a Bot. `chrome`: see Claude in Chrome |
| `{"type":"task-shell","terminal"}` | `{"terminal":Terminal,"existing":false}`: a new shell in the working place of the Task whose live agent is `terminal`. See Task shells |
| `{"type":"close-terminal","terminal"}` | `{}`. Ends a Task's shell and removes its terminal; any other terminal is `bad-request` |
| `{"type":"upload","terminal","name","data"}` | `{"path"}`: a file from the device into the Task's working place, at `path` relative to it. See Uploads |
| `{"type":"close-task","terminal","worktree"?}` | `{"inbox":Inbox}`. Closes the Task of the agent `terminal` as `inbox-approve` does, without an item, and marks the Task's open items Done. See Task actions |
| `{"type":"pause-task","terminal"}` | `{"paused":Paused}`. Stops the Task of the agent `terminal` and keeps it. See Paused Tasks |
| `{"type":"resume-task","terminal"}` | `{"terminal":Terminal,"existing"}`: the agent that runs the paused Task `terminal` again. See Paused Tasks |
| `{"type":"restart-task","terminal","chrome"}` | `{"terminal":Terminal,"existing"}`: the Task's agent again, with Claude in Chrome on or off. See Claude in Chrome |
| `{"type":"threads"}` | `{"threads":[Thread...]}`: every Thread without its log, the newest first. See Threads |
| `{"type":"thread","thread"}` | `{"thread":Thread,"log":[Entry...],"outputs"?:[Outputs...]}` |
| `{"type":"thread-output","thread","terminal","path"}` | `{"content":ReaderContent}`: a file that `outputs` names. See Threads |
| `{"type":"thread-done","thread","done","worktree"?}` | `{}`. Closes the Thread's open Tasks and marks it done, or opens it again. See Threads |
| `{"type":"thread-project","thread","project"}` | `{}`. Moves the Thread to a Project of its Workspace; `null` takes it out. See Projects |
| `{"type":"plan-approve","thread","revision"}` | `{}`: the Thread's plan starts, or goes on when it asks. `conflict` when it is not the plan with this `revision`, or it does not wait for the user. See Plans |
| `{"type":"plan-stop","thread"}` | `{}`: the plan ends. Its running Tasks stay |
| `{"type":"task-message","terminal","text"}` | `{"terminal":Terminal}`: the Task's agent, which got the message. See Threads |
| `{"type":"workspace-message","workspace","text","images"?,"thread"?,"project"?}` | `{"terminal":Terminal}`: the agent of the Workspace Bot, which got the message. See Workspace Bot |
| `{"type":"message-image","name","data"}` | `{"image"}`: the host keeps an image or another file for a message to a Workspace Bot, under this name. See Images for the Bot |
| `{"type":"workspace-read","workspace","thread"?,"project"?}` | `{}`: the user saw the Bot's answer to what they wrote there. See Workspace Bot |
| `{"type":"workspace-bots"}` | `{"bots":[WorkspaceBot...],"images":true,"files":true}`: what each Workspace Bot did last. `images`: the host takes images for a Bot; a host before ADR 0134 leaves it out. `files`: it takes files of any type; a host before ADR 0136 leaves it out, and a client gives it only images |
| `{"type":"message-file","text","images"?}` | `{"filing":Filing}`: a message without a place. See Messages without a place |
| `{"type":"filings"}` | `{"filings":[Filing...]}`, the oldest first |
| `{"type":"filing-send","filing","workspace","project"?}` | `{"filing":Filing}`: the user picked the place |
| `{"type":"filing-drop","filing"}` | `{}`: forgets the message. One that was sent stays sent |
| `{"type":"stats","days"}` | `{"stats":{"days","tasks","unopened","by_bot","threads","interventions"}}`. See Threads |
| `{"type":"paused-tasks"}` | `{"paused":[Paused...]}`: the paused Tasks, oldest first |
| `{"type":"opened","terminal"}` | `{}`. The user opened this Task on this device. See Task order |
| `{"type":"watch"}` | `{}`. `changed`, `removed`, `resync`, `inbox`, `loops` and `paused` notifications follow |
| `{"type":"inbox"}` | `{"inbox":Inbox}` |
| `{"type":"parse-capture","text","today"}` | `{"capture":{"kind","title","workspace","due"}}`. `today` is the device's date, `YYYY-MM-DD` |
| `{"type":"inbox-add","kind","title","note"?,"workspace"?,"due"?}` | `{"inbox":Inbox}`. The item goes on top |
| `{"type":"inbox-move","item","index"}` | `{"inbox":Inbox}`. An index past the end means last |
| `{"type":"inbox-later","item"}` | `{"inbox":Inbox}`. The open item goes last (ADR 0096). Apps before ADR 0096 also send `until`; it is ignored |
| `{"type":"inbox-done","item"}`, `inbox-reopen`, `inbox-delete` | `{"inbox":Inbox}` |
| `{"type":"inbox-delete-older","days"}` | `{"inbox":Inbox}`. Deletes every open and done item made more than `days` × 24 h ago, as `inbox-delete` does; `days` is 1 to 3650 (ADR 0095). Protected items stay (ADR 0118) |
| `{"type":"inbox-delete-category","days","category"}` | `{"inbox":Inbox}`. As `inbox-delete-older`, only for items whose `category` is `category`; `""` means items with none (ADR 0118) |
| `{"type":"inbox-protect","item"}`, `inbox-unprotect` | `{"inbox":Inbox}`. Sets or clears `protected` on an open or done item (ADR 0118) |
| `{"type":"routines"}` | `{"routines":[Routine...],"problems":[{"workspace","reason"}...],"off"?:[{"workspace","count"}...]}` |
| `{"type":"run-routine","workspace","name"}` | `{}`. The run reports through the Inbox; `conflict` while it already runs |
| `{"type":"task-review","terminal","note"?}` | `{"inbox":Inbox}`. One open Review item for the Task of this agent terminal; `bad-request` for a terminal that is not a Task's agent |
| `{"type":"reader-list","terminal","kind","html"?}` | `{"list":ReaderList}`: the files of the terminal's folder. See Reader |
| `{"type":"reader-open","terminal","kind","path","html"?,"scope"?}` | `{"reader","content":ReaderContent}`. `reader` and `reader-ended` notifications follow |
| `{"type":"reader-close","reader"}` | `{}`. `not-found` after `reader-ended` |
| `{"type":"reader-folder","terminal","folder"}` | `{"zip"}`: the listed files under `folder`, zipped, in base64. See Reader |
| `{"type":"chat-open","terminal"}` | `{"chat","update":ChatUpdate,"images"?}`: the conversation of a Task's agent. `chat` and `chat-ended` notifications follow |
| `{"type":"chat-image","chat","path"}` | `{"content":ReaderContent}`: an image that an entry of the open chat names. See Chat |
| `{"type":"chat-close","chat"}` | `{}`. `not-found` after `chat-ended` |
| `{"type":"loops"}` | `{"loops":[Loop...]}`: the Task Loops of the live Task agents |
| `{"type":"loop-start","terminal","loop":LoopSpec,"reset"?}` | `{"loop":Loop}`. Starts or restarts the loop of a Task's agent |
| `{"type":"loop-stop","terminal"}` | `{"loop":Loop}`. Stopped with reason `user` |
| `{"type":"workspaces"}` | `{"workspaces":[Workspace...]}`: what a Task may use. See Task actions |
| `{"type":"disk"}` | `{"rows":[DiskRow...]}`: the disk use of Task places and leftovers. See Disk |
| `{"type":"disk-clean","paths"?,"force"?,"dry_run"?}` | `{"dry_run","removed":[path...],"kept":[{"path","why"}...]}`. See Disk |
| `{"type":"disk-unused","worktrees"?,"simulators"?,"force"?,"dry_run"?}` | `{"dry_run","worktrees":[UnusedWorktree...],"simulators":[UnusedSimulator...],"simulators_off"?}`. See Disk |
| `{"type":"host"}` | `{"host":HostReport}`: the host's CPU, memory, disks and what uses them. See Host |
| `{"type":"host-watch"}`, `host-unwatch` | `{}`. `host` notifications start or stop. See Host |
| `{"type":"host-check"}` | `{"host_check":HostCheck}`: what the host still needs before its first Task. See Host check |
| `{"type":"inbox-approve","item","worktree"?}` | `{"inbox":Inbox}`. Closes the Task of a Review item; `worktree` is `remove` (the default) or `force`. See Task actions |
| `{"type":"inbox-request-changes","item","comment","images"?}` | `{"inbox":Inbox}`. Gives the comment to the agent of the Task that made the item, and resolves the item (ADR 0122) |
| `{"type":"inbox-retry","item"}` | `{"inbox":Inbox}`. Runs again what made a Failed item and resolves it |
| `{"type":"inbox-apply","item"}` | `{"inbox":Inbox}`. Applies the item's `settings_proposal` and marks it Done. See Talking to a Bot |
| `{"type":"inbox-suggestion","item","accept"}` | `{"inbox":Inbox}`. Accepts or dismisses the item's `suggestion`. See Capture assistant |
| `{"type":"settings"}` | `{"settings":Settings}`: the host's editable settings. See Settings |
| `{"type":"settings-update","revision","ops":[Op...]}` | `{"settings":Settings}`: the settings after the ops. See Settings |
| `{"type":"migrate-v1","dry_run"?}` | `{"tasks":[V1Task...],"added"}`: one Inbox item per open Task of protocol v1. See Migration from v1 |

`Terminal`: `{"id","name","live","status":{"state","app"}|null,"labels":{},"cols","rows","state_since_ms"?,"opened_ms"?}`. It never carries screen text. `status` is what the program last reported with OSC 7501 (`state` such as `working`, `blocked`, `done`); `null` when it reported nothing. The server never guesses one. `state_since_ms` is when `status` last changed, in Unix ms; absent with no `status`. `opened_ms` is when a client last sent `opened` for it, in Unix ms. See Task order.

`start-task` makes a Task's places and runs the Workspace's agent in the working place, in plan mode when `plan` is true (ADR 0068). Each place is one of:

- `{"kind":"folder"}`: a new folder `<root>/tasks/<slug>-<id>`;
- `{"kind":"branch","repo","branch","base"?}`: a worktree of the repo on the branch, made or found;
- `{"kind":"read","repo"}`: the repo's main checkout, never written;
- `{"kind":"existing","path"}`: a folder or git worktree that is there already (ADR 0076). Nothing is made. It is the working place and comes without a folder or a branch place.
- `{"kind":"checkout","repo"}`: the repo's own main checkout as the working place, as it is (ADR 0077). Like `existing`, it comes without a folder or a branch place, nothing is made, and the same busy check and `--continue` apply. On `muxa.places` it is a `checkout` place with the branch the checkout had. The agent gets `muxa.checkout` = the `repo` as the request gave it, and `muxa.repo`; a second `start-task` with the same Workspace and `repo` returns the running agent with `existing: true`. Approve never removes it.
- `{"kind":"all-read"}`: every repo of the Workspace (the scan of its root and the listed repos), each as a `read` place. A repo already named by another place is not added twice. With no folder or branch, the server adds the folder as usual.

One working place belongs to one Workspace. Two Workspaces with one repo get one worktree per branch. When a live or paused Task of another Workspace works in the place, `start-task` is `conflict` and names that Workspace. It is never handed the other Workspace's agent. A Task without `muxa.workspace`, from an older host, matches any Workspace.

A `repo` is absolute, or relative to the Workspace's root. The working place is the folder, else the first branch; with neither, the server adds a folder, so no `places` means one folder. A Task has at most one folder and one place per repo. The working place gets `.muxa/TASK.md` with the title, the goal and every place with its mode. A restarted Task keeps its own. A new agent starts working on its own: its first message, on its launch line, tells it to read `.muxa/TASK.md` and do the Task, to plan it in plan mode, or to continue it in an `existing` or `checkout` place and on a restart (ADR 0098). Only Claude Code and Codex get it, and a talk with a Bot gets none. Claude Code also gets the other places as additional directories, with edits denied in the read-only ones (`--settings .muxa/claude-settings.json`). Read only is a rule for the agent, not a boundary.

An `existing` path is absolute. With its symlinks resolved, it is a folder inside the Workspace's root, or a linked worktree of one of the Workspace's repos; else `bad-request`. A worktree on a branch is a `branch` place with that branch on `muxa.places`, so Approve closes it as below; any other path is a `folder` place. `.muxa/TASK.md` is written only when it is missing, and `.muxa/` goes into the repo's `info/exclude`. When muxa's agent already runs there (`muxa.dir` is the path), the reply has it with `existing: true`. When another `claude` or `codex` process works in the folder, the request is `conflict` and nothing is written. Claude Code gets `--continue` when its config dir holds a conversation for the folder.

If the Task's agent is still running in that working place, the reply has it with `existing: true` and nothing new starts. A folder is new each time, so a folder Task always starts a new agent. The agent terminal's `name` is a slug of the title (herdr-core takes 1-32 of `a-z 0-9 - _ .`; a title with none of them gives no name), and it has these labels:

- `muxa.kind` = `task`, `muxa.role` = `agent` and `muxa.dir`, the working place;
- `muxa.workspace`;
- `muxa.title`: the title as the user wrote it. Clients show it;
- `muxa.repo` (the main checkout) and `muxa.branch`, when the working place is a branch;
- `muxa.places`: a JSON list of `{"kind","path","branch"?}`, the working place first.
- `muxa.connections`: a JSON list of every connection the agent got, when it got any. Names only.
- `muxa.mcp`: a JSON list of every MCP server the agent got, when it got any. Names only.
- `muxa.bot`: the Bot a talk Task talks with (ADR 0083). A Routine run of a Bot's Routine and a team member (`muxa.kind` = `handoff`, ADR 0085) carry it too; a member also carries `muxa.lead`, the lead it works for (ADR 0086).
- `muxa.subscription`: the subscription, a named agent login, the agent runs on (ADR 0103). A login terminal (`muxa.kind` = `login`) carries it too. Task agents, restarts, Routine runs, team members and Capture assistant runs carry it when their Workspace, Bot or the assistant lists subscriptions. A restart keeps it. Clients may show it; they never send it.
- `muxa.chrome` = `on`: Claude Code runs with Claude in Chrome (ADR 0107). Absent: off.
- `muxa.agent`: `claude-code` or `codex`, the agent's program (ADR 0113). Task agents, Routine runs and team members carry it (ADR 0114). Absent for any other agent and from an older host. A restart keeps it.
- `muxa.fallback`: Unix seconds. The agent fell back because its primary logins were full until then (ADRs 0113–0115). A restart keeps it.

Every agent gets all of its Workspace's connections as environment variables (ADR 0075). Their secrets come from the host's Keychain and never cross the wire back. A missing or locked secret fails the start before any place is made.

Every agent gets all of its Workspace's MCP servers that are on (ADR 0075, ADR 0117). In a Workspace that lists any, on or off, Claude Code gets the ones that are on in `.muxa/mcp.json` with `--strict-mcp-config`, so no other configured server loads; a Workspace without any adds no MCP flags. The connections a server needs go into the agent's environment, never into the file. Codex gets them as `-c mcp_servers.<name>.*` options, with each connection's variable by name, and the login's own servers turned off (ADR 0114 §3). An SSE server cannot reach Codex. For an agent that is neither Claude Code nor Codex, in a Workspace with servers, `start-task` is `bad-request`, before any place is made.

A Workspace with `agent.fallback` (ADRs 0113 and 0115) starts a new Task on the other agent while every eligible primary login is at 95% or more and a fallback login has room. The agent gets `muxa.agent` and `muxa.fallback`. Routine runs, Bot talks and team members use the same rule, subject to the Bot policy (ADR 0114). Scheduled work that can fall back skips the wait for the primary reset. Claude in Chrome, adopted places and a picked agent bypass fallback. Codex handles `plan` through its first prompt. A restart keeps the Task’s agent and login.

#### The agent of a Task

ADR 0137. `agent` in `start-task` is `claude-code` or `codex`; another value is `bad-request`. The Task starts on it, else on the `agent` of its `thread`, else on the Workspace's agent with its fallback.

- A picked agent stays, also when all its logins are full.
- A new Thread keeps the `agent` of the `start-task` that made it. A later Task does not change it.
- An agent that cannot start is `bad-request` before any place is made, and the message says what to do: its program is not on the host, the Workspace has no login for it, or an MCP server does not work with it. `Workspace.agents` has the same reason in `why`.
- The agent that is not the Workspace's own runs `agent.fallback_command` when `agent.fallback` names it, else `claude` or `codex`.
- A talk with a Bot runs on its Workspace's agent; another `agent` is `bad-request`.
- An agent that already runs in the place is returned with `existing: true`, whatever `agent` says.
- A host before ADR 0137 takes only the Workspace's own agent here, and sends no `Workspace.agents`. A client then offers no pick.

`connections` and `mcp` in `start-task` are deprecated and ignored (ADR 0075). The server still accepts them, and an unknown name is not an error.

An unknown Workspace, connection or MCP server, a missing title, a wrong repo or branch, or a repo named twice is `bad-request`.

### Task shells

ADR 0079. A Task's shells are terminals beside its agent, in its working place, so every client shows them under the Task.

- `task-shell` runs the host user's login shell (`$SHELL -l`, else the system's default shell) with `muxa.kind` = `task`, `muxa.role` = `shell`, the agent's `muxa.dir`, and its `muxa.workspace` and `muxa.title`. Its `name` is the agent's name with `-sh`.
- A shell gets no connections or MCP servers. Secrets go only into an agent's environment (ADR 0069).
- A Task has at most 3 live shells; a fourth is `conflict`. A terminal that is not a live Task agent is `bad-request`.
- `close-terminal` ends a shell and removes its terminal. It refuses every other terminal, so muxa never ends what it did not start this way.
- Closing a Task (`inbox-approve`, `close-task`) ends its shells with its agent.
- Clients group a shell with the agent that has the same `muxa.dir`. They list it with the Task, never as a Task or among other terminals.

### Uploads

ADR 0081. A client copies an image or a log from its device into a Task's working place, so the Task's agent can read it.

- `terminal` is the Task's agent, also a paused one, or one of its shells; any other terminal is `bad-request`. `data` is the file's bytes in base64, at most 10 MB before encoding.
- `name` is a file name only: no `/` or `\`, not starting with `.`, no control character, at most 255 bytes. Anything else is `bad-request`.
- The host writes the file to `<working place>/.muxa/uploads/<name>`. It never replaces a file: a taken name becomes `name 2.ext`, `name 3.ext`. A `.muxa/uploads` that leads out of the working place (a symlink) is `bad-request`.
- `path` is relative to the working place, e.g. `.muxa/uploads/build.log`. The Upload button types it into the terminal, without Enter. A file in a message goes as a line after the text, in one `task-message` or `inbox-request-changes`: `Image: <path>` for a name that ends in `png`, `jpg`, `jpeg`, `gif` or `webp` in any case, `File: <path>` for another (ADR 0133, 0136).
- The file's bytes never reach a log, and a malformed `upload` message is refused without quoting its values.

### Notifications

| Notification | Meaning |
|---|---|
| `{"type":"paint","channel"}` | The next output on the channel starts a fresh screen at offset 0 |
| `{"type":"changed","terminal":Terminal}` | After `watch`: a terminal started, or its status, size or liveness changed. It carries the whole terminal as it is now |
| `{"type":"removed","terminal":"<id>"}` | After `watch`: the terminal is gone |
| `{"type":"resync"}` | After `watch`: changes were lost. The client sends `terminals` again |
| `{"type":"loops","loops":[Loop...]}` | After `watch`: a Task Loop changed. It carries every loop |
| `{"type":"threads","threads":[Thread...]}` | After `watch`: a Thread changed. It carries every Thread |
| `{"type":"workspace-bots","bots":[WorkspaceBot...]}` | After `watch`: a Workspace Bot acted, or one of its `talks` changed. It carries every Workspace Bot |
| `{"type":"filings","filings":[Filing...]}` | After `watch`: a message without a place changed. It carries every one |
| `{"type":"paused","paused":[Paused...]}` | After `watch`: a Task was paused, resumed or closed. It carries every paused Task |
| `{"type":"chat","chat","update":ChatUpdate}` | A followed conversation changed |
| `{"type":"chat-ended","chat","reason"}` | A followed conversation ended, e.g. the agent exited. The chat is closed |
| `{"type":"reader","reader","content":ReaderContent}` | An open Reader file changed. It carries the whole file as it is now |
| `{"type":"reader-ended","reader","reason"}` | An open Reader file is gone, no longer listed, or cannot be read. The reader is closed |
| `{"type":"host","host":HostReport}` | After `host-watch`: a new sample, every 10 s |

### Threads

ADR 0123. A Thread is the user's piece of work and holds one or more Tasks.

- `Thread`: `{"id","workspace"?,"project"?,"agent"?,"title","created","done"?,"tasks":[{"terminal","title","dir"?,"branch"?,"closed"?,"by_bot"?,"opened"?}],"plan"?:Plan}`. `agent`: the agent its Tasks start on (ADR 0137); absent when the user picked none. `by_bot`: the Workspace Bot started the Task. `opened`: the user opened it in Focus (`opened`); absent for a Task from before the host counted this. `created` is Unix seconds. `terminal` is the Task's agent; it changes when the agent starts again.
- `Entry`: `{"at","kind","text"?,"terminal"?}`, the oldest first. `kind` is `task` (a Task started; `text` is its goal), `review` (the note of its Review item), `reply` (the user's), `message` (the user's to the Workspace Bot), `bot-reply` (the Workspace Bot's to the Task), `plan` (proposed; `text` lists the steps), `plan-approved`, `plan-stopped`, `accepted` (a step), `failed` (a step), `asked` (the Bot's question), `approved` or `closed`. A client shows another kind as text. The host keeps the last 200 entries, each at most 8 KiB.
- `Outputs` (ADR 0132): `{"terminal","at","files"?:[path...],"links"?:[Link...]}`, what the last review of the Task `terminal` named. A newer review replaces it, also with nothing. It stays when the Task closes. Older hosts send no `outputs`.
- `thread-output` opens a `path` of those `files`; another path is `not-found`. The host answers with the copy it made when the review came (ADR 0138). Without one, it reads the Task's working place, or the repo's default branch when the worktree is gone. A file in none of them is `bad-request` ("no longer on the host"). It opens documents, images, and files that git tracks, within the Reader's sizes. The reply is one read: no `reader` events follow.
- `start-task` with `thread` puts the Task there and opens a done Thread again; an unknown one is `not-found`, and nothing starts. Without it, the Task gets a new Thread with its title. A talk with a Bot gets none.
- A Thread is done when its last open Task is approved or closed.
- `thread-done` with `done: true` closes every open Task, live or paused, as `close-task` does, then marks the Thread done (ADR 0131). An open plan stops first. The Tasks' and the plan's open items are Done.
  - With `worktree: "remove"`, or without `worktree`, the host checks every Task first. `would-lose-work` when one has work to lose (Task actions, step 1), an active Task Loop, or a live agent whose state is not `done` or `idle`. The message has one line for each such Task, and nothing changes. With `"force"` they all close.
  - When a Task does not close, the others still do and the Thread stays open. The error, not `would-lose-work`, names what closed and what is left. The same request closes the rest.
  - On a Thread that is done already it closes the Tasks that are still open. A host before ADR 0131 ignores `worktree` and closes nothing.
- `thread-done` with `done: false` only opens the Thread. Closed Tasks and removed worktrees do not come back.
- `task-message` (ADR 0132) gives `text` (at most 8 KiB) to the Task's agent, as `inbox-request-changes` does, but without an item. An ended or paused agent starts again with it, so the reply can name a new terminal. It is a `reply` in the Thread's log, and it answers the Task's open Review item. An agent at a menu is `conflict`, and nothing is sent. The Workspace Bot is `bad-request`; use `workspace-message`. A host before ADR 0132 answers `bad-request`.
- When the daemon starts, each live or paused Task without a Thread gets one.
- The host keeps the last 200 done Threads.
- `stats` counts the Tasks closed in the last `days` days (`tasks`), those never opened in Focus (`unopened`), those the Workspace Bot started (`by_bot`), the Threads done (`threads`), and the user's `message`, `reply`, `plan-approved`, `plan-stopped` and `approved` entries in them (`interventions`). It leaves out Tasks without `opened` and their Threads. Clients do not send it anywhere (ADR 0127).

### Projects

ADR 0126. A Project groups Threads of one Workspace and has its own memory in the Library.

- `Project`: `{"name","description"?,"repos":[...]}`, from `[[workspace.project]]`, on `Workspace` and `SettingsWorkspace` as `projects`. `name` is 1 to 64 bytes, without a slash or a dot in front, and unique without regard to case. `description` is at most 500 characters. `repos` are names as in `Workspace.repos`; a repo is in one Project at most.
- A new Thread gets the `project` of `start-task`, else the Project of the first place with a repo. An unknown one is `bad-request`, and nothing starts. A Task in an existing Thread gets the Thread's Project; `project` is then ignored.
- An agent in a Project writes its memory to `workspaces/<key>/projects/<name>/memory/` of the Library, and reads the Workspace's memory too. It gets nothing of another Project.
- A new Task in a Thread that has a log gets the Thread's goal and the user's `message` and `reply` entries in `.muxa/TASK.md`.
- `thread-project` changes what the Thread's Tasks get at their next start. Agents that run keep what they started with.
- A Thread keeps the name of a Project that was removed, and its Tasks then get the Workspace's memory. The memory stays in the Library.

### Workspace Bot

ADR 0124. Each Workspace has one built-in Bot: a talk with `muxa.bot` = `@workspace` that stays. No other Bot can have this name, and `start-task` with it is `bad-request`.

- `workspace-message` gives `text` (at most 8 KiB) to the Bot. It starts the Bot with the first message, and starts a paused or ended one again. A Bot at a menu is `conflict`, as in `inbox-request-changes`; nothing is sent. An unknown Workspace is `bad-request`. A `thread` that is not in the Workspace is `not-found`.
- `project` is the Project the user wrote in (ADR 0128): a new Thread of this message goes into it, and the host refuses another Project. It is ignored with a `thread`. One that does not exist is `bad-request`. A host before ADR 0128 ignores it.
- Before each message, the host writes `.muxa/turn.json` in the Bot's folder: `{"workspace","picked_thread","picked_project","projects":[{"name","description","repos","memory"}],"agents":[{"agent","why"?}],"agent_rule","threads":[{"thread","project","agent","title","goal","tasks":[{"task","title","state","agent"}]}]}`, the open Threads of the Workspace. `agent_rule` tells the Bot when to give an `agent` (ADR 0137). `memory` is the path of the Project's `MEMORY.md`, or `null`.
- When the Bot's agent reports `done` or `idle`, the host takes `.muxa/bot.json` and removes it: `memory` and `items` as in a talk, a `proposal` with only `project-add` and `project-update` ops, and up to 5 `actions` (more in Plans):
  - `{"op":"start-task","title","goal","place":Place,"thread"?,"project"?,"images"?,"agent"?}`: starts a Task, in a new Thread when `thread` is absent. `place` is a new `branch` or `read` of a repo of the Workspace, or `all-read`. `agent` is as in `start-task` above.
  - `{"op":"reply","task","text","images"?}`: gives `text` to an open Task of the Workspace, as the user's reply. Its open Review item is Done.
- The host refuses `start-task` and `reply` when no message came since the Bot's last actions. A message sent while the Bot works counts for its next actions. It also refuses a branch that exists, another Thread than the one the user picked, and a start while 3 Tasks the Bot started still work.
- The result of each action goes to `.muxa/CHECK.md` for the Bot, and to the clients as `WorkspaceBot`: `{"workspace","actions":[{"at","kind","title","thread"?,"project"?,"terminal"?,"error"?}],"talks"?:[BotTalk...]}`, the last 20 actions, the oldest first. `kind` is the `op` of the action, `terminal` the Task's agent, `error` why the host refused. A refused action has the `thread` it named, else the one the user picked; without a `thread` it has the `project` the user wrote in, when the host knows it. The host keeps them in memory; a restart forgets them.
- `BotTalk` (ADR 0141): `{"project"?,"thread"?,"state"}`, where the user's last messages from one place stand. With a `thread` there is no `project`; with neither, the user wrote in no Project. There is at most one for each place, and none when there is nothing to show. A client shows nothing for a `state` it does not know.
  - `queued`: the Bot works on an earlier message first.
  - `working`: the Bot works on the message.
  - `waiting`: the Bot asks the user something while it works on the message.
  - `unread`: the Bot answered, and the user has not seen it.
- `workspace-read` removes the place's `unread` talk on every device; another state stays. A client sends it when the answer is on screen, and only for a talk that is `unread`: a host before ADR 0141 sends no `talks` and does not know the request.
- The host follows the states the Bot's agent reports, and keeps talks in memory. After a restart it marks nothing until the next message. A turn it cannot match to a message marks nothing.
- A client sends the user's text with `workspace-message`, not as terminal input: typed text does not count as a message.

### Images for the Bot

ADR 0134, 0136. A message to a Workspace Bot can have images and other files, also before the Bot runs or its Workspace is known. The messages call them all images.

- `message-image` takes `name` and `data` as `upload` does. The host keeps the image and answers with `image`, a unique name such as `login-3f9a2c1b.png`. An image that no message used is removed after 7 days, at the next `message-image`.
- `images` of `workspace-message`, `message-file`, and `inbox-request-changes` on the item of a plan, are such names, at most 10. `text` may then be empty. One that the host does not have is `bad-request`, and nothing is sent.
- When the message goes to the Bot, the host copies the images to `.muxa/uploads/` in the Bot's place under the same names, and adds a line `Image: .muxa/uploads/<image>` or `File: .muxa/uploads/<image>` for each after the text, by the rule of Uploads. It then forgets its own copies.
- `images` of an action or a plan step are paths `.muxa/uploads/<name>` in the Bot's place, at most 10. The host refuses any other path, a symlink, and a file that is not there. It copies the files to the Task's `.muxa/uploads/` and adds the same lines to `goal` or `text`. A step's images are checked with the plan and copied when the step starts.
- The bytes never reach a log.

### Messages without a place

ADR 0128. The user writes a message and names no Workspace. The host finds the Workspace Bot that gets it.

- `Filing`: `{"id","at","state","text","images"?,"place"?,"terminal"?,"choices"?,"error"?}`. `at` is Unix seconds. `place` and each of `choices` are `{"workspace","project"?}`. `state` is `finding` (the host looks), `choose` (the user picks) or `sent`; a client shows another state as text.
- `message-file` takes `text` as `workspace-message` does. The host sends it at once when it has one Workspace, or when the text has `#name` with the name of one Workspace or Project. Case, spaces and `-` do not count in a name, and the tag leaves the text. A name of several places is `choose` with them. A host without a Workspace is `bad-request`. Images without a text are `choose` when there are several Workspaces.
- Else the state is `finding`, and one short run looks for the place: Claude Code in `<state dir>/filing/runs/<id>/`, `muxa.kind` = `filing`, with no Workspace, no connections and no MCP servers. It runs with the command and logins of the Capture assistant, also when that is off. It gets the message and the names of the Workspaces, their repos and their Projects, with the descriptions of the Projects. It does not get the images, only how many there are.
- When the run is sure of one place, the host sends the message there: `sent`, with `place` and `terminal`, the Bot's agent. Else the state is `choose`, with up to 3 `choices`, the likeliest first. No `choices` means any place. A run that fails or takes more than 90 seconds is `choose` with `error`.
- `filing-send` works in `finding` and `choose`. A Bot that does not take the message is `conflict`, and the message waits in `choose` with that place. A sent message is not sent again: the reply is where it went. `filing-drop` of a message that was not sent also removes its images.
- The host keeps the last 20 messages, over a restart too. The oldest sent one goes first. When 20 wait, a new one is `conflict`.
- A host before ADR 0128 answers `bad-request`. The client then asks for the Workspace and sends `workspace-message`.

### Plans

ADR 0125. The Workspace Bot can give a Thread a plan. The user approves it once, and the host starts its steps.

- `Plan`: `{"state","revision","summary"?,"steps":[Step...],"why"?,"report"?,"wakes","told"?}`. `state` is `proposed` (waits for the approval), `active`, `asking` (the Bot stopped; `why` is its question), `stopped` or `done` (every step is accepted). `revision` changes each time the plan needs the user. `report` is what the Bot says about the finished plan.
- `Step`: `{"id","title","goal","place":Place,"after"?:[id...],"images"?:[path...],"agent"?,"state","terminal"?,"changes","failures","report"?:{"note","links"?,"files"?},"accepted"?,"reply"?,"told"?}`. `state` is `waiting`, `working`, `review` (the Bot reviews), `failed`, `user` (the user reviews) or `accepted`. `agent` is the one the step starts on, else the Thread's or the Workspace's (ADR 0137); a client shows it before the approval. `terminal` is the step's Task, `accepted` why the Bot accepted it. A client shows another state as text.
- More `actions` of the Bot. They need no message from the user:
  - `{"op":"plan","title","summary"?,"thread"?,"project"?,"agent"?,"steps":[{"id","title","goal","place","after"?,"images"?,"agent"?}...]}`: at most 8 steps with the started ones, which stay when a plan is written again. Each branch is new. The plan's `agent` is for each step that names none, and for a new Thread; one that cannot start refuses the plan. A step without `base` starts from the branch of the step of its repo in `after`.
  - `{"op":"accept","thread","step","text"}` for a step in `review`.
  - `{"op":"change","thread","step","text"}` for a step in `review` or `failed`: `text` goes to its Task. The third one that the user did not ask for makes the step `user`, with a Review item.
  - `{"op":"ask","thread","text"}`: the plan becomes `asking`.
  - `{"op":"report","thread","text"}` for a `done` plan.
- The host starts a step when all steps in its `after` are accepted and fewer than 3 Tasks of the Bot work in the Workspace.
- The review and the first failure of a step make no Inbox item: they go to the Bot. The host writes `.muxa/turn.json` with each step's state, report and diff, and gives the Bot a line that starts with `muxa:`. It also wakes the Bot when the user replied to a step's Task, and when every step is accepted. A Bot that works is told after its turn.
- The plan becomes `asking` when a step fails twice, and after 20 wakes without a word from the user. `plan-approve` or a `workspace-message` with this `thread` lets it go on.
- Inbox items of a plan carry `thread` and no `terminal`: a Decide item for `proposed` and `asking`, and one Review item for `done`. The host marks an item Done when the plan went on.
  - `inbox-approve` on the Review item closes every open Task of the Thread. All are checked first, so nothing is closed when one is refused.
  - `inbox-request-changes` on either item sends the comment to the Workspace Bot, as `workspace-message` with this `thread` and the same `images`. On the item of a Task, `images` is `bad-request`.
- `inbox-approve` on the Review item of a step with state `user` accepts the step and keeps its Task.
- `plan-stop`, `thread-done` and closing a step's Task end the plan. Reviews and failures the Bot had not answered go to the Inbox, except those of closed Tasks.

### Claude in Chrome

ADR 0107. `start-task` with `chrome: true` runs Claude Code with `--chrome`, after the Workspace command and muxa's settings flags, before `--continue`, the plan flag and `--`. The agent gets `muxa.chrome` = `on`, and Resume, Retry and `restart-task` keep it. For any other agent, the Task's own or its Thread's too, `chrome: true` is `bad-request`, before any place is made; a talk with a Bot is always Claude Code. Without `chrome`, a new place is off, and an `existing` or `checkout` place takes the choice of a paused Task working there, else off. No other agent flag can be sent.

`restart-task` runs a Task's agent again with `chrome` set and keeps its conversation. It pauses the Task (`pause-task`), writes the choice into the record, and resumes it (`resume-task`), with their rules: items and an active loop move to the new agent, `--continue`, `conflict` while another `claude` or `codex` works there, no plan mode. `terminal` is a live agent or a paused id. When the start fails, the Task stays paused with its old choice.

A watch ends with the connection, and so do open Reader files. After a resume the client sends `watch` and `inbox` again, and opens its Reader files again.

### Paused Tasks

ADR 0104. A paused Task keeps its places and its open Inbox items, but no agent or shell runs.

`Paused`: `{"terminal":Terminal,"paused_at","loop"?}`. `terminal` is the agent as it was at pause, with `live: false`, `status: null` and its labels; its `id` stays the paused Task's id, and the open items keep pointing at it. `paused_at` is Unix seconds. `loop` is the LoopSpec of the Task Loop that was active (armed, checking or paused), absent when none was.

- `pause-task` takes a Task's agent (`muxa.kind` = `task`, `muxa.role` = `agent`), live or ended; another terminal is `bad-request`, one that is gone `not-found`. The host keeps the record in `<state dir>/paused.json` first. Then a live loop stops with reason `user`, the agent is killed and its terminal removed, and its shells end. A kill makes no Failed item. Then the host stops what the Task left running in its places (step 2 of `inbox-approve`). Places, branches and items stay.
- `resume-task` runs the Workspace's agent again in the same places, with the same labels and title, as `inbox-retry` does for an ended agent: the continue prompt (ADR 0098), none for a talk, and no plan mode. Claude Code also gets `--continue` when its config dir holds a conversation for the working place. Another `claude` or `codex` process there is `conflict`. A working place that is gone is `bad-request`, and the Task stays paused. A loop that was active is armed again with its attempts kept. An id that is not paused is `not-found`.
- Any agent of the same Workspace that starts in a paused Task's working place (`resume-task`, `start-task` with an `existing` place, `inbox-retry`) ends the pause: the record goes, and open items with the paused id move to the new agent.
- `close-task` with a paused id closes it as a live Task: the places are checked, what still runs there is stopped, and the places are removed (steps 1 to 3 of `inbox-approve`), the open items are Done, and the record goes. A removal that fails keeps the record, so Close can run again.
- A `paused` notification follows each change.

### Task order

ADR 0106. The apps order every Task list the same way: Needs you, then Recent (the Tasks opened in the last 8 hours, at most 5, the last opened first), then the rest, the newest `state_since_ms` first. The server only reports the times.

- An app sends `opened` when the user picks a Task. The terminal is live, ended or a paused Task's id; another is `not-found`.
- The server keeps the time in memory, for every connection. A restart forgets it.
- Each watching client then gets `changed` with the Terminal, or `paused` when the Task is paused.
- A paused Task's `terminal` carries `state_since_ms` = `paused_at` × 1000, and its `opened_ms`.

### Task Loop

ADR 0019, on herdr-core (plan F3). After each finished turn of a Task's agent (`done` or `idle` through OSC 7501), the host runs the loop's check in the working place. A pass makes one Review item in the Inbox and ends the loop. A fail types a fixed prompt, `The check failed. Its output is in .muxa/checks/<n>.log. Fix the cause, then end your turn.`, until `max_attempts` failed checks; the last one stops the loop and makes a Failed item. While the agent waits for the user (`blocked`, `waiting`), the loop is paused; it goes on when the agent works again. When a check fails while the agent's subscription (its `muxa.subscription` label) is at 95% or more of a window (ADR 0103 §9), the loop is paused with reason `limit-reset` and `resumes_at`, the window's reset; the host types the fail prompt then. A turn the user starts meanwhile arms the loop again. The loop never answers the agent's menus. It lives in the working place's `.muxa/loop.json`, so a restarted daemon goes on with it.

`LoopSpec`: `{"check"?,"max_attempts"?,"timeout"?}`.
- `check` is a shell command run in the working place. The Workspace's `[workspace.loop] checks` must allow it: one of the listed commands exactly, or any command of at most 4096 bytes with no control character for `"any"`. Without `check`, the Workspace's only listed command.
- `max_attempts` is 1 to 10, default 3. `timeout` is the seconds one check may run: 10 to 3600, default 600.
- A Workspace without `checks`, or a check it does not allow, is `bad-request`; `start-task` then starts nothing.

`Loop`: `{"terminal","check","max_attempts","timeout","state","attempts","armed_at","since","reason"?,"last_check"?,"resumes_at"?}`.
- `state`: `armed` (waits for the next finished turn), `checking`, `paused`, `passed` or `stopped`.
- `attempts`: the failed checks so far; `loop-start` keeps them unless `reset`.
- `reason`, when paused or stopped: `waiting`, `limit-reset` (the agent's subscription is at its limit), `limit`, `error` (the check could not run), `no-agent` (the agent ended), `not-sent` (the prompt was not typed) or `user`.
- `last_check`: `{"attempt","exit"?,"seconds","at"}`; `exit` is absent when the check timed out. Times are Unix seconds.
- `resumes_at`, while paused for `limit-reset`: when the host types the fail prompt.

The check's output is in `.muxa/CHECK.md` and `.muxa/checks/<n>.log`, which the Reader lists. Neither the check command's output nor the loop file reaches the server's log.

### Chat

Plan F4. The conversation of a Task's agent, read from the agent's own records through its adapter (`docs/agents.md`): Claude Code's session, or Codex's main conversation, whose working folder is the agent's `muxa.dir`. A compaction's summary is the agent's own context and is left out. Another terminal, or a folder where no Claude Code runs, is `bad-request`. The server reads each open chat about every 0.7 s. A chat ends with the connection; after a resume the client opens it again.

`ChatUpdate`: `{"reset"?,"entries":[ChatEntry...],"truncated"?,"prompt"?}`.
- With `reset`, `entries` replace everything the client has; `truncated` says older entries exist. Without it, each entry replaces the one with its `id`, or is added at the end. `chat-open`'s update always has `reset`. For an empty conversation the server sends one `notice` that says why (ADR 0149); a `reset` replaces it with the first entries.
- `ChatEntry`: `{"id","kind","text"?,"tool"?}`, as in protocol v1: `kind` is `user`, `assistant`, `tool` or `notice`; `tool` is `{"name","summary","result"?,"error"?,"images"?}`.
- `images` of a tool: the images its result held, in order, `{"path"?,"made"?}`. `made`: the agent generated it; else it only opened it. Without `path` the agent's record does not say which file it is. An entry never holds an image's bytes.
- `prompt`: what the agent waits on now, `{"entry","kind","question"?,"options":[{"label","input","cancel"?}]}`; `kind` is `permission`, `question` or `plan`. Every update carries the current one; absent means none is known. A client picks an option by sending its `input` as the terminal's input. The server offers only keys the adapter checked against that agent's menu; muxa never answers a menu by itself (ADR 0009). `options` is empty when the agent waits on a question whose keys no adapter checked (several questions, several answers, or Codex's `request_user_input`): `question` then holds every question and its choices as Markdown, and the client sends the user to the terminal to answer.

`chat-image` (ADR 0151) gives one image as `data`. `path` is a tool image's `path`, or the destination of a Markdown image in an entry's `text`, as written: relative to the agent's `muxa.dir`, absolute, or a `file:` URL, percent-encoded or not.
- The host reads only files inside the agent's `muxa.dir`, and images Codex generated in this conversation, after it resolves links. The file must be a PNG, JPEG, GIF, WebP or HEIC image of at most 11 MiB. Else it is `bad-request`, with a message for the user.
- `images: true` in `chat-open`'s reply says that the server knows `chat-image`. A server from before does not send it, and a client then does not ask.
- A client never fetches an image from a web address by itself.

Conversation text never reaches the server's log.

### Reader

The Reader shows the files of a terminal's folder, its `muxa.dir` label (plan F2): a Task's working place or a Routine run's folder. Another terminal has none: `bad-request`. A client names a file only by a path from `reader-list`; the server lists again on each read, so a file that leaves the list ends.

`kind` is one of:

- `docs`: the repo's Markdown files, or outside a repo every Markdown file in the folder, then `.muxa/TASK.md`, `.muxa/HANDOFF.md` and `.muxa/CHECK.md` when present. `html: true` adds HTML files (ADR 0065). In a repo, ignored files are listed too, with `ignored: true`, except under a dependency or build folder (`node_modules`, `target`, `vendor`…) or with `secret`, `credential`, `password`, `token` or `private` in the name (ADR 0099). Tracked and untracked files come first when the list is cut. Names that start with a dot are never listed, except those three.
- `changes`: the files that differ from HEAD (staged, unstaged and untracked), and in `branch` what the branch's commits changed since it left its base. Outside a repo: `bad-request`. `scope` in `reader-open` is `uncommitted` (the default) or `branch`.
- `images`: the repo's PNG, JPEG, GIF, WebP and HEIC files, ignored ones too, newest first; outside a repo, the folder's. At most 11 MiB each, so one fits in a frame.

`ReaderList`: `{"root"?,"entries":[ReaderEntry...],"truncated"?,"branch"?:{"base","commits","entries","truncated"?}}`. `root` is the repo's folder name.

`ReaderEntry`: `{"path","title"?,"mtime"?,"size"?,"status"?,"old_path"?,"added"?,"removed"?,"ignored"?}`. Documents have `title` for HTML and `ignored: true` when git ignores the file; images `size`; changes `status` (`modified`, `added`, `deleted`, `renamed`, `untracked`, `conflicted`), `old_path` for a rename and the line counts for a text file.

`ReaderContent`: `{"path","text"?,"data"?,"binary"?,"mtime"?}`. A document or a diff is `text`; a diff of a binary file is `binary: true`; an image is `data`, its bytes in base64. In a `thread-output` reply, a file that is not UTF-8, or starts with a byte order mark, has `data` too (ADR 0139): with `text` for show, or with `binary: true` when it has a NUL byte. Without `data`, the UTF-8 bytes of `text` are the file.

`reader-folder` (ADR 0101) zips the files that `docs` (with HTML) and `images` list under `folder`, subfolders included; an empty `folder` means every listed file. `folder` is only compared with listed paths, never opened. The zip has one top folder named after `folder` (the repo's or the folder's name for an empty one), and its entries are stored. More than 11 MB of files, more than 1000 files, or none: `bad-request`, with a message for the user. Nothing is cut.

The server reads each open file every 2 s and sends `reader` only when it changed. File content never reaches the server's log.

### Routines

`Routine`: `{"workspace","name","enabled","at"?,"timezone"?,"schedule"?,"next_due"?,"running_since"?,"last"?,"bot"?,"on"?,"waiting_until"?}`. `waiting_until` says a due run waits until then, because every subscription it may use is at its limit (ADR 0103 §9). `bot` names the Bot that owns it (ADR 0082). `on: "review"` runs it each time a Task of its Workspace asks for review (ADR 0084). `at` is `HH:MM` in `timezone`, the earliest time of the day; `schedule` the five cron fields (absent: every day). Minute and hour may be lists, ranges and steps (`*/30 9-18 * * 1-5`), with times at least 15 minutes apart (ADR 0082). A Routine without `at` runs only on `run-routine`. `off` lists the Workspaces whose `.muxa/routines.toml` has Routines while `[workspace.routines] enabled` is not true: none of them run or appear in `routines`. `count` is the number of `[[routine]]` tables. A client turns them on with the `routines-gate` op of `settings-update`. `last`: `{"at","ok","reason"?,"published"?}`, the newer of the last success and failure. Times are Unix seconds.

### Inbox

ADR 0066. `Inbox`: `{"revision","items":[Item...],"done":[Item...],"bots"?:[{"workspace","bot","done","deleted","day"?,"added"}]}`. `added` is how many items the Bot's runs added on `day`, the host's local date (ADR 0086, 0094); its talks' items and proposals do not count. Servers before ADR 0086 send neither. `items` are the open items in the user's order; `done` the last 100 done, newest first. Each change adds 1 to `revision`.

`Item`: `{"id","kind","title","note"?,"workspace"?,"due"?,"created","source","terminal"?,"routine"?,"place"?,"links"?,"files"?,"waiting"?,"proposal"?,"bot"?,"settings_proposal"?,"suggestion"?,"category"?,"protected"?,"thread"?}`. `thread` is on an item of a plan (Plans). `files` are up to 10 paths, relative to the Task's working place, to look at first (ADR 0120). `waiting` is `true` on the item of an agent that waits on the user now (ADR 0121). `settings_proposal` is on a Decide item of a talk with a Bot (ADR 0083); `suggestion` is the Capture assistant's (ADR 0084). ADR 0082: `links` are up to 10 `{"url","title"?}`, `http` or `https` pages the item is about; `proposal` is `{"action","target","content"}` on a Decide item, which Start Task takes as its goal, and muxa never performs by itself; `bot` names the Bot of `workspace` whose run made the item. `bots` counts, per Bot, its items that ended Done and those deleted while open. A Bot has no daily limit (ADR 0094): each item of its runs is its own item. Servers before ADR 0094 put the items past `daily_items` into one Read item titled `N more from <bot>`.
- `kind`: `review`, `reply`, `decide`, `read`, `todo`, `failed`.
- `due`: `YYYY-MM-DD`. `created`: Unix seconds.
- Every open item is in `items`; a client hides none. Servers before ADR 0096 sent `later_until` on an item Later hid. A server since then never sends it, and on start it moves such stored items to the end of `items`.
- `source`: `capture`, `task`, `routine`, `v1` or `host`.
- `terminal`: the Task agent terminal that made the item (Review, and Failed of an agent or a Task Loop). `routine`: `{"workspace","name"}`, the Routine that made it. Items made before these fields have neither.
- `category`: the label of the Routine in `routine`, from `[routine.output] category` (ADR 0118). The host keeps it equal to the Routine's current one. `protected`: Unix seconds; `inbox-delete-older` and `inbox-delete-category` skip the item, `inbox-delete` still deletes it. Servers before ADR 0118 send neither.
- `place`: `{"workspace","path"}`, where an older Task worked. A client offers Resume Task for it: `start-task` with that workspace, the title without `Resume: `, and `places: [{"kind":"existing","path"}]`, then `inbox-done`.

`parse-capture` reads a line by ADR 0066's rules: a first word `reply`, `read` or `decide` sets the kind (else `todo`); `#name` sets the Workspace only when one has that name; `due` takes `today`, `tomorrow`, a weekday (the next one, today included), `M/D` (the next one) or `YYYY-MM-DD`. The client shows the fields, lets the user change them, and sends `inbox-add`. A title is 1 to 300 characters; a note at most 4 KiB.

Items the server makes:
- **Review** (`source: task`): on `task-review`. An agent can send it for its own Task (`muxa-cli v2 review` uses `HC_TERMINAL_ID`). While one is open, another `task-review` for the Task makes none. The host also makes it from `.muxa/review.json`, which a Task's agent writes when its work is ready (ADR 0120): the summary is its `note`, the files to look at its `files`, the pages its `links`. A newer file replaces them on the open item. A Task Loop's Review item carries them too.
- **Failed** (`source: task`): a Task's agent ended with a non-zero code, on a signal it did not get from a kill, or was lost. Once per terminal. A clean exit or a kill makes none.
- **Decide** with `waiting` (`source: task`): a Task's agent reports `blocked` or `waiting` (ADR 0121). One per agent. The server removes it, without Done, when the agent reports another state, ends or is paused, and on start when it no longer waits. A talk with a Bot makes none.
- **Read** and **Decide** (`source: routine`): a Routine's briefing and proposal entries; **Failed** for a Routine's failure. Once each. Entries from before the server first ran are not copied.
- **Decide** (`source: host`): the place sweep kept a Task worktree that nothing holds, because removing it would lose work (ADR 0102). Once per worktree.

### Migration from v1

ADR 0076. `migrate-v1` reads the open Task records of protocol v1 (status `open` or `review`) in the daemon's state dir, `<state dir>/t-<id>.json`. Done and dropped records and Routine runs are skipped. It never changes or deletes a record, a worktree or a branch.

`V1Task`: `{"id","workspace","title","path","exists","status"}`. `path` is the record's folder or worktree, resolved when it is there; `exists` says it is. `status`:
- `new`: a dry run would add it;
- `added`: one To do item `Resume: <title>` with `source: v1`, `place` and a note that it came from the old muxa;
- `in-inbox`: an earlier run added it. Each item has the key `v1:<id>`, so no run adds one twice, also after it is done or deleted;
- `missing`: its place is gone; `no-workspace`: its Workspace is gone; `outside`: its place is no longer in its Workspace. None of these adds an item.

`added` counts the items this run added; with `dry_run` it is 0.

### Talking to a Bot

ADR 0083. `start-task` with `bot` starts a talk: a folder Task in `workspace` whose agent starts from the Bot's `soul.md` and `memory.md`, with the Bot's settings and its Routines in `.muxa/TASK.md`. `places` must be empty or one folder. `bot` names a Bot of the Workspace, or a valid name with no Bot yet: then the talk may propose adding it. The agent gets `muxa.bot`, the Workspace's connections and MCP servers like any Task, and Claude Code may not edit the Workspace's `.muxa/` folder; it is told to read `.muxa/TASK.md` before it answers. The talk is a Task: Chat, the Terminal and Close work as for any Task.

Each time the agent reports `done`, the host reads `.muxa/bot.json` in the Task's folder, when it changed:
- `memory`: the Bot's new memory, at most 16 KiB. It replaces `memory.md`, and the earlier one is kept, as after a run.
- `proposal`: `{"summary","ops":[Op...]}`, 1 to 20 settings ops. Only `bot-add` and `bot-update` of this Bot, and `routine-add`, `routine-update` and `routine-remove` of this Bot's Routines in this Workspace, are allowed; a Routine it adds is added turned off. `members` of a `bot-update` may name only Bots of the Workspace. Anything else refuses the whole proposal, and the reason goes to `.muxa/CHECK.md` for the agent.

An accepted proposal becomes one Decide item: `title` is `<bot> proposes: <summary>`, `note` lists the ops one per line, and `settings_proposal` is `{"revision","ops"}`, with the settings' revision when the item was made. `bot`, `workspace` and `terminal` are set. `inbox-apply` sends the ops as `settings-update` with that revision and marks the item Done. When the settings changed since, it is `conflict` and nothing changes; the user asks the Bot again. Dismiss is `inbox-done` or `inbox-delete`.


A talk's output may also carry `items` (ADR 0089): up to 20 Inbox items the user asked for, in the Routine output's item format, checked the same way. They become the Bot's items with the talk's `terminal` at once, keyed by the Workspace, the Bot and the item's `key`. One bad item refuses the whole output.

### Capture assistant

ADR 0084. When `[assistant] enabled = true` in `workspaces.toml`, each item added by `inbox-add` gets one short run of the assistant: Claude Code in `<state dir>/assistant/runs/<item>/`, with no Workspace, no connections and no MCP servers. It reads the item, the Workspace names, each Workspace's Bots with their descriptions, its own `soul.md` and `memory.md`, and its last 30 decisions. Its suggestion becomes the item's `suggestion`:

`{"kind"?,"workspace"?,"due"?,"note"?,"split"?:[title...],"task_goal"?,"bot"?}`. `kind` is `todo`, `read`, `decide` or `reply`; `workspace` an existing Workspace; `due` `YYYY-MM-DD`; `split` 2 to 5 titles; `task_goal` a goal for Start Task; `bot` a Bot of the suggested Workspace, or of the item's. A run that suggests nothing leaves the item as it is.

`inbox-suggestion` with `accept: true` applies `kind`, `workspace`, `due` and `note` (after the item's own note); with `split`, the parts become new items in its place and the item becomes Done. `task_goal` and `bot` change nothing on the server: the client offers Start Task with the goal, and Ask `<bot>`, a talk (`start-task` with `bot`) whose goal is the item. Accept or dismiss clears `suggestion`, and the assistant keeps the decision to learn from.

### A Bot's work

ADR 0086. Clients show each Bot on a page of its own. Every client groups the data it already has by these rules, and the demo servers answer them the same way. For a Bot `b` of Workspace `w`:

- **Items:** open Inbox items with `bot` = `b` and `workspace` = `w`.
- **Terminals:** live terminals with `muxa.workspace` = `w` and `muxa.bot` = `b` (its talks, runs, and its runs as a member), or `muxa.lead` = `b` (its members' runs).
- **Needs you:** its items, then its terminals whose `status.state` is `blocked` or `waiting`.
- **In progress:** its other terminals.
- **Planned:** its enabled Routines with a `next_due`, soonest first. A Routine with `on: "review"` shows as "On review".
- **Recent:** the items of `done` with `bot` = `b` and `workspace` = `w`. `done` keeps the last 100 of all items, so the list may be shorter than `BotCount.done`.
- **Status:** "needs you" when Needs you is not empty; else "running" when it has terminals; else "paused" when the Bot is turned off; else "idle".

Every client's own "needs you" list (the header pill, the next-waiting key) counts every live agent terminal (`muxa.role` = `agent`) whose state is `blocked` or `waiting`, of any `muxa.kind`. A Routine run or a team member waiting on a menu is the user's to answer in its terminal. `chat-open` serves Task agents only, so the approval card (ADR 0009) shows for Tasks.

A settings proposal of a talk is an item with `terminal` = the talk's agent. A client shows it beside that talk and applies it with `inbox-apply`, the same item as in the Inbox.

### Task actions

ADR 0072. The actions of a Review or Failed item, and the Workspaces a client offers when it starts a Task.

`Workspace`: `{"name","root","repos":[...],"agent"?,"loop","connections":[Use...],"mcp":[Use...],"branches"?:{repo: branch},"projects"?:[Project...],"agents"?:[{"agent","why"?}]}`. `branches` gives the branch each repo's own checkout is on, by its name in `repos`; a repo on a detached HEAD is missing.
- `repos`: the Workspace's repos as `start-task` takes them, relative to the root, or a listed repo's folder name.
- `agent`: the program name of the Workspace's agent, such as `claude` or `codex`. Never its arguments or environment.
- `agents`: the agents a Task can name (ADR 0137), `claude-code` and `codex`. `why` says why one cannot start and what to do; a client does not offer it, and shows the reason. Absent from an older host.
- `loop`: `null` when the Workspace runs no Task Loops, else `{"checks":"any"}` or `{"checks":["make test",...]}`.
- `connections`: names only. A connection's variable, account and secret never cross the wire.
- `mcp`: the `[[workspace.mcp]]` servers that are on (ADR 0117), by name only. Their command, URL and variables never cross the wire.

`Use` says who uses a connection or an MCP server (ADR 0069 §7, ADR 0075): `{"name","default","used_by":{"routines":[...],"tasks":[...]},"last_used"}`.
- `default` is always `true` since ADR 0075: every agent of the Workspace gets it. It stays so older clients keep decoding.
- `used_by.routines`: every Routine in the Workspace's `routines.toml`.
- `used_by.tasks`: the ids of every live Task agent terminal of the Workspace.
- `last_used`: Unix seconds when the daemon last started an agent with it (a Task, a restart or a Routine run), or `null`. The host keeps the times in `<state dir>/usage.json`, names only.
- A server before ADR 0069 §7 sends only `name` and `default`; clients read the rest as empty and `null`.

`inbox-approve` closes the Task of an open Review item that has `terminal` (ADR 0068 §7, ADR 0043):
1. With `worktree: "remove"`, the host checks each branch worktree on the agent's `muxa.places`. Uncommitted changes, a branch whose commits are not in the default base (`origin/HEAD`, else the main checkout's branch), the main checkout's branch or origin's copy of it, or a half-removed worktree whose files git can no longer check, is `would-lose-work`. Its message says which. Nothing changes.
2. A live Task Loop of the agent stops. The agent is killed and its terminal removed, and its shells end. Then every process with no terminal whose working directory is in the Task's folder or branch worktrees gets TERM, and KILL 5 s later (ADR 0108). A place that another live terminal or paused Task uses is skipped.
3. Each branch worktree goes with `git worktree remove`, its branch with `git branch -d`. With `force`: `git worktree remove --force` and `git branch -D`. A worktree that git lists but whose folder is gone is pruned; a half-removed one is deleted (with `force` only) and pruned. Read-only places and the folder stay. Only places on the label are touched, so worktrees muxa did not make never are. When a removal fails after the agent ended, the Task is kept as a paused Task, and the error says to close it again.
4. The item is Done.

A Review item with no `terminal`, or another kind, is `bad-request`. A terminal that is gone is `not-found`; the client offers Done instead.

`close-task` runs steps 1 to 3 for the agent `terminal`, live, ended or paused, then marks every open item with that `terminal` Done. A terminal that is not a Task's agent is `bad-request`; one that is gone is `not-found`.

`inbox-request-changes` gives `comment` to the agent of any open item with a `terminal`, and marks the item Done (ADR 0122). A live agent gets it typed as the user's input, then Enter; one that is `blocked` or `waiting` is `conflict`, because the text would answer its menu. An ended or paused agent starts again as `inbox-retry` and `resume-task` do, with the comment added at the end of `.muxa/TASK.md`; `bad-request` when its program takes no start message. A comment is 1 to 8192 bytes, of text, newlines and tabs; `\r\n` counts as a newline. One line is typed as it is; several lines go as one bracketed paste (`ESC [200~` … `ESC [201~`). An item without a `terminal` is `bad-request`. The comment never reaches the server's log.

`inbox-retry` marks an open Failed item Done after it runs again what made it:
- `routine`: the Routine runs now, as `run-routine`; `conflict` while it already runs.
- `terminal`, live agent: its Task Loop starts again with the same check and `reset` (a failed loop). No loop is `bad-request`.
- `terminal`, ended agent: the Workspace's agent starts again in the same working place, with the same places, labels and connections, but not in plan mode. Claude Code gets `--continue` when it kept a conversation there, and another `claude` or `codex` process there is `conflict` (ADR 0104). The ended terminal is removed. A working place that is gone is `bad-request`.
- Neither, or another kind: `bad-request`.

### Subscriptions

ADR 0103. `{"type":"subscriptions","id"}` answers `{"subscriptions":[SubscriptionUsage...]}`, one per `[[subscription]]` in file order. An older server answers `bad-request`.

`SubscriptionUsage`: `{"name","agent","plan"?,"windows":[UsageWindow...],"as_of"}`. `windows` and `as_of` (Unix seconds) are what the subscription's agents last reported; before the first report `windows` is empty and `as_of` is `null`. `UsageWindow`: `{"minutes","used_percent","resets_at"}`: the window's length (300 is 5 hours, 10080 a week), the part used, 0 to 100, and when it resets, in Unix seconds. A `resets_at` in the past means the window reset after the last report and its use is not known.

`{"type":"token-usage","id","day"?}` answers `{"token_usage":TokenUsage}`: the tokens agents used on one day, from their own transcripts (ADR 0103 §6). `day` is `YYYY-MM-DD` on the host's clock; without it, today. Another form is `bad-request`; an older server answers `bad-request` too. The host reads Claude Code's `message.usage` (each message once) and the growth of Codex's `token_count` totals, in every folder its adapters search.

`TokenUsage`: `{"day","workspaces":[WorkspaceTokens...],"tasks":[TaskTokens...]}`. `WorkspaceTokens`: `{"workspace","input","cached","output"}`. `TaskTokens`: `{"workspace","dir","title","input","cached","output"}`, one per working folder inside a Workspace other than its root: a Task's working place (its agent's `muxa.dir`) or a Routine's run folder; `title` is the folder's name. Both lists are sorted by `input` plus `output`, most first; `tasks` holds at most 50. `input` is input not read from a cache (cache writes count), `cached` is input read from a cache, `output` includes reasoning. A folder outside every Workspace is left out. Tokens only: no share of a plan limit.

`{"type":"login-start","id","subscription"}` opens the agent's own login for a subscription in a host terminal and answers `started` (`existing` when it was open already). The terminal has `muxa.kind` = `login` and `muxa.subscription`, runs `claude` (which asks to log in on a new folder, or takes `/login`) or `codex login` in the user's login shell, with the subscription's folder as `CLAUDE_CONFIG_DIR` or `CODEX_HOME`, and gets no connection. A client attaches it like any terminal; ended ones of the same subscription are removed at the next `login-start`. muxa never reads what is typed into it.

Where the host gets them: a Claude Code agent with a subscription reports through its status line, which muxa adds to its `--settings` and which still prints the login's own status line; it reports only while a session runs, after its first reply. A Codex subscription's newest session log is read every minute. muxa never reads a login's credential and never asks the vendor itself.

### Disk

ADR 0102. `disk` lists, with sizes in bytes (`du -sk`, links not followed):
- the places muxa recorded for Tasks (`task-worktree`, `task-folder`), with their folders on the build disk in `build_bytes`;
- every other worktree of the Workspaces' repos: `claude-worktree` under `<repo>/.claude/worktrees`, else `worktree`;
- folders under `<root>/tasks` with no record (`task-folder`), and folders on the build disk no record names (`build-folder`).

`DiskRow`: `{"path","kind","workspace"?,"branch"?,"bytes"?,"build_bytes"?,"held"?,"clean"?,"merged"?,"cleanable","why"?}`. `why` says why a row that nothing holds is not cleanable. `held` is `live` (a live terminal names the place in `muxa.places` or `muxa.dir`), `paused` (a paused Task does) or `ended` (only an open Inbox item, or an ended agent with one, does). A place inside a Task's own folder or worktree is held with it (ADR 0142). `cleanable` is true for an unheld row with nothing to lose: a worktree that is clean and merged, its submodules too (no change, no commit that no remote has), (one muxa did not make must also be unchanged for a day; a Task worktree must be older than 10 minutes), or a build folder. A Task folder is never cleanable: it holds the user's files.

`disk-clean` scans again and acts on that scan:
1. `dry_run` defaults to true: the reply says what it would remove, and nothing changes.
2. No `paths` means every cleanable row. A path that is not a row of the scan is `bad-request`, and nothing changes.
3. Without `force`, a named row that is not cleanable is kept, with why. `force` needs `paths`, and removes them with their branch.
4. A held row is always kept, and so is a worktree locked with `git worktree lock`.
5. A removed worktree is gone from its path and from git when the reply comes. Its files go in the background (ADR 0142).

`disk-unused` (ADR 0143) lists every worktree and iOS Simulator of the host and says which ones nothing uses:
1. `worktrees` and `simulators` pick what to look at; both default to false. `dry_run` defaults to true. With `false` the host lists, checks each row again, and removes those that still go.
2. `force` also takes worktrees with uncommitted changes or unmerged commits. A worktree in use always stays, and so does every branch.
3. `UnusedWorktree` is a `DiskRow` with `remove` and `losses`?. `remove` is true for a row that goes, or that went. `why` says why the others stay, or what failed.
4. `losses`: `{"files","deleted","commits"}`: changed and new files that no commit has, files only deleted, and commits that no remote has. It is absent when the host did not have to look.
5. `UnusedSimulator`: `{"udid","name","runtime","available","bytes","remove","why"}`. `runtime` is like `iOS 27.2`; `available` is false when that version is not installed. `simulators_off` says why the host cannot list them, for example without Xcode.
6. An older host answers `bad-request`, and nothing changes. A client must not try `disk-clean` instead.

### Host

ADR 0105. `HostReport`:

```json
{"sampled_ms":1795700000000,
 "cpu":{"percent":12.5,"cores":10},
 "load":[2.1,2.4,2.6],
 "memory":{"total":25769803776,"used":24696061952,"compressed":8160437862,"pressure":"warn"},
 "swap":{"used":4402341478,"total":5368709120},
 "disks":[{"name":"system","path":"/","free":44023414784,"total":494384795648},
          {"name":"build","path":"/Volumes/Atlas/muxa/build","free":1319413953331,"total":2000398934016}],
 "groups":[{"kind":"task","name":"Host resources","terminal":"t7","workspace":"xdge","cpu":0.3,"memory":429496729,"processes":6,"idle_since_ms":1795690000000},
           {"kind":"simulator","name":"Simulator","cpu":0.1,"memory":3328599654,"processes":240}],
 "alerts":["memory"]}
```

- Sizes are bytes. `cpu` is a percent of all cores together, for the host and for each group. A group's `memory` is what the OS charges to its processes: the footprint on macOS (Activity Monitor's Memory; it counts compressed memory and leaves out shared pages), resident memory on Linux. `pressure` is `normal`, `warn`, `critical` or `unknown`. `compressed` is absent where the OS keeps no compressed memory.
- `disks` lists the system disk (`system`), and the build disk (`build`, `[build] dir`) when that folder is on another disk.
- `groups`: the Tasks, talks, Routine runs and team members first, biggest first; then the rest, biggest first. Kinds:
  - `task`: a Task or talk. `terminal` is its agent. The group holds the process trees of the agent and its shells. `idle_since_ms` is when the agent last reported `done` or `idle`; it is absent while the agent works.
  - `routine`, `member`: a Routine run or a team member, with `terminal`.
  - `claude-outside`: Claude Code processes that no muxa terminal holds, with their children.
  - `simulator`, `docker`, `vm` (virtual machines).
  - `app`: one installed app, named by its bundle. Past 8 apps, the smaller ones count as `other`.
  - `other`: the rest.
- A group carries a name only, never a command line.
- `alerts` lists `cpu`, `memory` and `disk:<path>` for values past the host's limits. Apps color those values and keep no limits of their own.
- `host-watch` sends a `host` notification at once and then every 10 s. The watch ends with `host-unwatch` or the connection. The host takes a new sample at most every 5 s.

### Host check

ADR 0111. `muxa-bridge doctor --json` prints the same `HostCheck`. An older server answers `bad-request`.

```json
{"checks":[{"id":"hc","state":"ok","title":"Terminal engine 0.1.21","detail":"The version muxa was tested with."},
           {"id":"codex","state":"warn","title":"Codex is not installed","detail":"Optional. Install it to pick it for a Workspace.",
            "fix":{"text":"Install Codex.","command":"npm install -g @openai/codex"}}],
 "suggested_roots":[{"path":"~/Projects","repos":12}]}
```

- `state` is `ok`, `warn` or `fail`. A `fail` blocks Tasks; a `warn` does not.
- `id`: `daemon`, `hc`, `git`, `claude`, `codex`, `keychain` (macOS), `state-dir`, `workspaces`, `workspace-root:<name>` (only when it cannot be read), `build-disk` (when one is set), `secrets` (Linux, when a Workspace has connections), `remote-login`, `linger` (Linux). A client shows an id it does not know by its `title`.
- `detail` and `fix` may be absent. `fix.command` is for the user to copy and run on the host; the apps never run it.
- A login is found by the file or Keychain item the agent keeps it in. No secret, env value or file content is reported.
- `claude` and `codex` have three states. `ok`: installed, and a login exists. Not `ok` with a `fix.command`: not installed, and the command installs it. Not `ok` without one: installed, not logged in; a client opens `login-start` for it.
- `suggested_roots`: `~/Projects`, `~/src`, `~/code`, `~/dev`, `~/work` and `~/git` when they hold git repos directly and no Workspace uses them as its root. `repos` counts those repos.

### Settings

ADR 0074. A client reads and edits the host's `workspaces.toml`, each Workspace's `.muxa/routines.toml` and the Routines' instruction files. The files stay the source of truth, and a person can still edit them by hand. The daemon edits them in place, so comments and order stay, and reads them again on its next use.

`Settings`: `{"revision","read_only","problem","workspaces":[SettingsWorkspace...],"workers":[SettingsWorker...],"assistant"?,"subscriptions"?:[SubscriptionSpec...],"found_logins"?:[FoundLogin...],"build"?,"library"?}`.
- `assistant`: `{"enabled","worker"?,"soul_text","memory_text","subscriptions"?}`, the Capture assistant (ADR 0084): `[assistant]` in `workspaces.toml`, and `assistant/soul.md` and `memory.md` beside it. Absent from an older server. `subscriptions` (ADR 0103): the Claude subscriptions it runs on, in order; any of the host's. Absent or empty: the default login.
- `subscriptions`: `[[subscription]]` in `workspaces.toml` (ADR 0103), absent when there are none. `SubscriptionSpec`: `{"name","agent","home","plan"?}`. `name` follows a Bot's name rules. `agent` is `claude-code` or `codex`. `home` is the login's folder as written, `~/` included: the agent's `CLAUDE_CONFIG_DIR` or `CODEX_HOME`; `~/.claude` and `~/.codex` are the default logins and set no variable. `plan` is a label. muxa keeps the name and the folder; the login itself stays with the agent, and its credential never crosses the wire.
- `found_logins` (ADR 0103 §7): logins on the host that are no subscription yet, for onboarding. `FoundLogin`: `{"agent","home"?,"workspace"?}`: `~/.claude` or `~/.codex` when that folder exists and no subscription has it, or a Workspace whose env sets `CLAUDE_CONFIG_DIR` or `CODEX_HOME` and lists no subscriptions. An env value never crosses the wire, so such a login has `workspace` and no `home`; `subscription-adopt` makes it a subscription on the host.
- `build`: `{"dir","drop_after","dir_found","extra_paths"}`, the build disk (ADR 0102): `[build]` in `workspaces.toml`. `dir` is the folder as written, or `null` (off). `drop_after` is like `park_after`, or `null` (three days). `dir_found` is true when `dir` is a folder on the host now; it is false while the disk is not mounted. `extra_paths`: relative paths every Task worktree links too, beside the build folders muxa finds from each repo's build files, each only where the repo ignores it. `[workspace.build] dir` is not in the view; edit it by hand. Absent from an older server.
- `library` (ADR 0112): the host's Library of instructions, rules, skills and memory, which every login and both agents get. `{"path","exists","remote_sync","remote"?,"last_sync"?,"ahead","behind","problems"?,"instructions","skills"?:[LibrarySkill...],"workspaces"?:[LibraryWorkspace...]}`. `path` is `[library] path` as written, or `~/.config/muxa/library`. `exists`: the folder is there; without it the Library is off and the other fields are empty. `remote_sync`: `[library] remote_sync`; the daemon commits memory, pulls and pushes every 15 minutes. `remote` is the git remote without credentials; `last_sync` is Unix seconds; `ahead` and `behind` count commits against the upstream. `problems`: a stopped sync, Workspace skills in the old `.muxa/skills` folder, a login skill with a Library skill's name. `instructions`: the user's `INSTRUCTIONS.md`, `null` when it cannot be read. `LibrarySkill`: `{"name","description","workspace"?,"codex"}`; no `workspace` means the user's; `codex` is `linked` (in Codex's skill list) or `index` (its instructions name the file). `LibraryWorkspace`: `{"workspace","instructions","memory_files","memory_bytes","memory_lines"}`; agents read the first 200 lines of `MEMORY.md`. Absent from an older server.
- `revision`: a hash of the files' bytes, the Library's instruction files included. It changes when any of them changes, by hand too.
- `read_only`: the daemon runs with `--settings-read-only`; `settings-update` is refused.
- `problem`: why `workspaces.toml` cannot be used as it is now, or `null`. The view still shows what the file says.
- Paths and schedules are shown as written in the files, `~/` included.

`SettingsWorkspace`: `{"name","root","repos":[...],"found_repos":[...],"hidden_repos":[...],"park_after","agent":{"command","env":[{"key","set"}...],"fallback"?,"fallback_command"?},"loop","routines_enabled","direct_writes","claude_connectors","bot_rules"?,"connections":[SettingsConnection...],"mcp":[McpSpec...],"routines":[SettingsRoutine...],"projects"?:[Project...],"bots"?:[SettingsBot...],"subscriptions"?,"switch_subscriptions"?,"routines_problem","library"?,"shared_memory"?,"bots_on_codex"?}`. `library` (ADR 0112): its folder under the Library's `workspaces/` when not its name (`library = "<name>"`). `shared_memory`: absent or `true`, Claude's auto memory goes to the Library; `false` (`memory = false`) keeps each login's own. `agent.fallback` is the target agent, `codex` or `claude-code` (ADRs 0113 and 0115). When absent, fallback is off. `agent.fallback_command` defaults to the target’s executable, `codex` or `claude`. The target must differ from the configured primary agent and have a subscription in the Workspace’s list. Fallback requires MCP servers compatible with both agents. Codex gets the Workspace's MCP servers as `-c mcp_servers.*` options (ADR 0114 §3). `bots_on_codex` (ADR 0114, read only): `{"runs","why"?,"not_applied"?:[string...]}`. `runs`: the Workspace's Bots can use Codex as primary or fallback; `why` says why they stay on Claude; `not_applied` lists each Bot rule with no Codex form and the reason. `subscriptions` (ADR 0103): the names of the subscriptions its agents use, in order; each agent takes the first of its kind below 95%. `switch_subscriptions` (ADR 0103 §4): absent or `true`, a full login gives way to the next of its kind; `false` (`switch_subscriptions = false` in the `[[workspace]]` table), each agent takes the first of its kind, full or not, and its Bots' lists follow the same rule. The first of a kind is the one the user picked: a client switches by moving a name to the top of `subscriptions`. Absent: the agent's login comes from `agent.env` or is the default one. A Workspace with `subscriptions` may not also set `CLAUDE_CONFIG_DIR` or `CODEX_HOME` in its env. `repos` are the listed ones; `found_repos` are the repos the scan finds under the root (ADR 0031), hidden ones too, as named under it; `hidden_repos` are found repos the Workspace leaves out of its repo list, so `workspaces`, Start Task and `all-read` skip them. A listed repo is never hidden. `claude_connectors` (`claude_connectors = true` in the `[[workspace]]` table, ADR 0087): agents of a Workspace with MCP servers get them without `--strict-mcp-config`, so the user's claude.ai connectors load too. `bot_rules` (`[workspace.bots]` with `allow` and `deny` lists of Claude Code permission rules, ADR 0087) go only to the Workspace's Bots: their runs, talks and members, which run Claude Code, or Codex under `bots_on_codex`; absent when both lists are empty. A Workspace whose `[workspace.bots]` has no `allow` gets the default read rules (ADR 0090), and `bot_rules.allow` shows them. A `workspace-update` whose `allow` equals the defaults leaves the key out of the file, and an empty `allow` is written as `allow = []`, which allows nothing. muxa also allows a Bot, beyond these rules: edits in its own run folder, reads in the Workspace, and each Workspace MCP server (ADR 0088).
- `park_after`: `"30m"`, `"12h"`, `"2d"`, or `null` (ADR 0034). `agent.command`: `null` means the daemon's `--task-command`.
- `agent.env` lists the keys of `[workspace.agent] env` with `"set": true`. A value never crosses the wire from the server.
- `loop`: `null` (no Task Loops), else `{"checks":"any"}` or `{"checks":["make test",...]}`.
- `routines_enabled` and `direct_writes`: `[workspace.routines]`.
- `routines`: the Routines of `<root>/.muxa/routines.toml`, also while `routines_enabled` is false. `routines_problem`: why that file cannot be used, or `null`.

`SettingsConnection`: `{"name","env","account","access","secret"}`. `account` is a label or `null`; `access` is `"read"`, `"write"` or `null`. `secret` is `"set"`, `"missing"`, `"locked"` (the host's Keychain is locked) or `"unavailable"` (the host has no macOS Keychain). The secret itself never crosses the wire from the server.

`ConnectionSpec`, in ops: `{"name","env","account"?,"access"?}`. Every agent of the Workspace gets every connection and MCP server (ADR 0075), so neither has `default`, and a Routine names none. A `default` sent by an older client is ignored.

`McpSpec`: `{"name","command"?,"args"?,"url"?,"type"?,"env":{},"headers":{},"connections":[...],"enabled"?}`, as `[[workspace.mcp]]`: either `command` with `args`, or `url` with `type` `"http"` (default) or `"sse"`. Nothing here is a secret. `enabled` (ADR 0117): `false` keeps the server but gives it to no agent; `settings` sends it only when `false`. In `mcp-add`, absent is on; in `mcp-update`, absent keeps the server's state, so an older client's edit never turns it back on. A Workspace whose servers are all off is still strict. A server that is off does not count for fallback's SSE check. A running agent keeps its servers until it next starts or restarts.

`SettingsRoutine`: a `RoutineSpec` plus `"instructions_text"`, the instruction file's content, or `null` when it cannot be read.

`RoutineSpec`: `{"name","at"?,"schedule"?,"timezone"?,"worker"?,"instructions","project"?,"enabled","items"?,"direct_writes"?,"category"?,"bot"?,"read_only"?,"on"?}`, as `[[routine]]` with `[routine.output]` flattened. `category` labels the Routine's Inbox items (ADR 0118); in `routine-update`, a missing `category` keeps the one in the file and `""` removes it. `bot` names a `[[bot]]` of the same file; `read_only` denies Claude Code's edit tools to the run (ADR 0082). `on` is `review` or absent (ADR 0084); a Routine with `on` has no `at` or `schedule`. Editing a connection, an MCP server or a Routine removes the ignored `default`, `connections` and `mcp` keys from the file. `instructions` is the file's path relative to `.muxa/`.

`SettingsBot`: a `BotSpec` plus `"soul_text"` (`.muxa/bots/<name>/soul.md`, empty when there is none), `"memory_text"` (`memory.md`, which the Bot's runs write) `"memory_versions"`, how many earlier memories `bot-memory-restore` can bring back, and `"memory_history"`: `[{"version","at"}]`, newest first, `at` in Unix seconds when that memory was replaced (absent from servers before ADR 0086). A text is `null` when it cannot be read. The Soul counts in `revision`; the Memory does not, so a run does not make a client's edit stale.

`BotSpec`: `{"name","description"?,"worker"?,"enabled","members"?,"handoffs_per_day"?,"commands"?,"subscriptions"?}`, as `[[bot]]` in `.muxa/routines.toml` (ADR 0082). `name` is 1 to 64 lowercase letters, digits, `-` or `_`. A `daily_items` from a client or a file before ADR 0094 is ignored, and `bot-update` removes it from the file. A turned-off Bot turns off its Routines. `members` makes the Bot a team lead (ADR 0085): up to 6 other Bots of the same file, none of which leads a team. `handoffs_per_day` is 1 to 50, absent 10. `subscriptions` (ADR 0103): its own order of subscriptions, only from its Workspace's list, for its runs, talks and members; absent: the Workspace's. A name the Workspace does not list is skipped when the host starts an agent, never refused. If the Bot lists no login for the configured fallback agent, it uses the Workspace's logins for that agent (ADR 0115). `commands` (ADR 0088): up to 50 shell command patterns, each the inside of a Claude Code `Bash(...)` rule (one line, no parentheses), that only this Bot may run. Its Routine runs and members run with `--permission-mode dontAsk`, so any other command is refused; its talks may still ask the user. A talk proposes commands with `bot-update`, and the proposal's note names each one. A Bot has its Workspace's access only (ADR 0087). Its runs, talks and team members use the chosen agent with the Workspace's env, connections, MCP servers and permission policy (ADRs 0114 and 0115). Claude Code gets `--strict-mcp-config` even in a Workspace with no server, unless `claude_connectors`. A `worker` on the Bot or on its Routines is ignored. Clients stop offering it.

`SettingsWorker`, also `WorkerSpec` in ops: `{"name","description"?,"agent","args":[...],"instructions"?,"workspaces"?,"loop"?:{"check","max_attempts"?,"timeout"?}}`, as `[[worker]]`. `agent` is `claude-code` or `codex`.

`settings-update` applies `ops` in order. Each `Op` is `{"op", ...}`:

| `op` | Fields | Effect |
|---|---|---|
| `workspace-add` | `name`, `root`, `repos`? | A new `[[workspace]]` at the end |
| `workspace-update` | `workspace`, `root`?, `repos`?, `hidden_repos`?, `agent_command`?, `park_after`?, `claude_connectors`?, `bot_rules`?, `subscriptions`?, `switch_subscriptions`?, `library`?, `shared_memory`?, `fallback`?, `fallback_command`? | Sets the fields that are present; `null` removes `agent_command`, `park_after`, `library`, `fallback` or `fallback_command`; an empty `subscriptions` removes the list; `switch_subscriptions: true` and `shared_memory: true` remove the key, `false` writes it |
| `workspace-remove` | `workspace` | Removes the Workspace and the Keychain secrets of its connections. Its folder and `.muxa/` stay |
| `project-add`, `project-update` | `workspace`, `project`: Project | Adds a `[[workspace.project]]`, or replaces the one named `project.name` |
| `project-remove` | `workspace`, `name` | Removes it. Its Threads and its memory stay |
| `env-set` | `workspace`, `key`, `value` | Sets one `[workspace.agent] env` variable |
| `env-unset` | `workspace`, `key` | Removes it |
| `loop-checks` | `workspace`, `checks` | `"any"`, a list of commands, or `null` for no Task Loops |
| `routines-gate` | `workspace`, `enabled`, `direct_writes`? | Sets `[workspace.routines]` |
| `connection-add`, `connection-update` | `workspace`, `connection`: ConnectionSpec, `secret`? | Adds a connection, or changes the one named `connection.name`. `secret` goes to the Keychain |
| `connection-secret` | `workspace`, `name`, `secret` | Replaces the connection's Keychain secret |
| `connection-remove` | `workspace`, `name` | Removes the connection and its Keychain secret |
| `mcp-add`, `mcp-update` | `workspace`, `mcp`: McpSpec | Adds a server, or replaces the one named `mcp.name`; `mcp-update` without `enabled` keeps it |
| `mcp-remove` | `workspace`, `name` | |
| `routine-add`, `routine-update` | `workspace`, `routine`: RoutineSpec, `instructions_text`? | Adds a Routine, or changes the one named `routine.name`. `instructions_text` replaces the instruction file's content |
| `routine-remove` | `workspace`, `name` | Removes the Routine. Its instruction file stays |
| `bot-add`, `bot-update` | `workspace`, `bot`: BotSpec, `soul_text`? | Adds a Bot, or changes the one named `bot.name`. `soul_text` replaces its `soul.md` |
| `bot-remove` | `workspace`, `name` | Removes the Bot. Its Routines must go first; its folder stays |
| `bot-rename` | `workspace`, `from`, `to` | Renames a Bot (ADR 0089): its `[[bot]]`, every Routine with `bot = from`, every team that lists it, and its folder `.muxa/bots/<from>/` with the Soul and Memory. `to` follows the name rules and must be free, as must its folder. The server then moves the Bot's Inbox items and counts to the new name. |
| `bot-memory-restore` | `workspace`, `name`, `version` | Brings back kept memory `version`, 1 the newest of 5; the current one is kept in its place |
| `assistant-update` | `enabled`, `worker`?, `soul_text`?, `subscriptions`? | Sets `[assistant]`; `soul_text` replaces `assistant/soul.md` beside `workspaces.toml`; `subscriptions` replaces its list, absent keeps it |
| `subscription-add`, `subscription-update` | `subscription`: SubscriptionSpec | Adds a `[[subscription]]`, or changes the one named `subscription.name` (ADR 0103) |
| `subscription-adopt` | `workspace`, `agent`, `name`, `plan`? | Makes the login the Workspace's env names (`CLAUDE_CONFIG_DIR` for `claude-code`, `CODEX_HOME` for `codex`) a subscription `name` with that folder, or reuses a subscription that has it; removes the variable from the env; puts the subscription first in the Workspace's `subscriptions`. No env is `bad-request` |
| `subscription-remove` | `name` | Removes it. Refused while a Workspace lists it; a Bot's or the assistant's list may still name it and skips it |
| `build-update` | `dir`?, `drop_after`?, `extra_paths`? | Sets `[build]`; `null` removes `dir` or `drop_after`, and `[]` removes `extra_paths`. `dir` must be absolute after `~/` |
| `worker-add`, `worker-update` | `worker`: WorkerSpec | Adds a worker, or replaces the one named `worker.name` |
| `worker-remove` | `name` | |
| `library-update` | `path`?, `remote_sync`?, `create`? | Sets `[library]`; `null` removes `path`. `create: true` makes the folder |
| `library-instructions-set` | `workspace`?, `text` | Replaces the user's `INSTRUCTIONS.md`, or the Workspace's in its Library folder. At most 16 KiB. The folder must exist or be created in the same update |
| `library-import` | `subscription` | Copies the login's memory for each Workspace's repos, its skills, rules and `CLAUDE.md` (Codex: `AGENTS.md`) into the Library, once. A taken name gets `-<subscription>`. Never credentials, settings, hooks or plugins; the login is not changed |
| `library-sync` | | Sync now: commits memory, pulls with a rebase and pushes, also while a problem stands. Its outcome shows in `library.problems` and `last_sync` |

Names are not renamed: a Keychain account, a Routine's state and a Task's labels hold them. To rename, remove and add.

Rules:
1. `revision` must be the current one, else `conflict` and nothing changes. The client reads `settings` again and shows the user what changed.
2. The ops apply all or none. The result must pass the same checks as loading the files: a root and listed repos that exist, names, variables, loop checks, build paths of plain relative names, the connections an MCP server needs, workers and their workspaces, schedules and time zones. The Routines of every Workspace an op touched must load, also while `routines_enabled` is false. Any failure is `bad-request`, its message starts with the op's index (`ops[2] connection-add: …`), and nothing changes.
3. `value` and `secret` are write-only. They are never sent back, never logged, and never in an error message. A `secret` goes only to the host's macOS Keychain (service `muxa`, account `<workspace>/<name>`), at most 1800 bytes of one line. An env `value` goes only into `workspaces.toml`, as before.
4. An `instructions_text` or `soul_text` is at most 12 KiB of UTF-8 without NUL. The file must stay inside `.muxa/`, also through a symlink.
5. Each file is written whole to a temporary file and renamed over the old one; the old one is kept as `<file>.bak`. A file keeps its mode; a new file gets 0600.
6. With `--settings-read-only`, `settings-update` is `read-only` and nothing changes.
7. A Keychain or file failure is `backend`. The Keychain is written before the files, so a failed file write can leave a new secret without its connection.

`[codex]` is not in the view and no op changes it; edit it by hand.

### Error codes

`bad-request`, `version`, `not-found`, `backend`, `closed`, `conflict`, `would-lose-work` (closing would lose work, or `thread-done` would stop a working agent; nothing changed), `read-only` (the host locked its settings with `--settings-read-only`), `daemon` (`muxa-bridge connect` cannot reach the daemon; see Handshake).

A request the server cannot read, such as a type it does not know, gets `bad-request` with the request's `id` when it has one. Servers before ADR 0104 sent it without the `id`, so a client gives a request newer than its host a timeout.

## Not yet specified

Review from a draft PR, adding a place to an open Task (ADR 0068), and everything from protocol v1 beyond terminals: Tasks, Inbox, Reader, Chat, Routines. Each is added here when it is built.
