# nom

nom is rex's Linux client: a GTK desk that shows and drives the sessions on your rex hosts, as rex's Mac app does.

**Two words for one thing.** rex names a tab and a pane with a person-facing word and an API word. In what the person sees (the desk's strings, its menus, and the docs' rules about what the desk shows) the words are **tab** and **pane**, as rex's Mac app and its actions use them (`client.tab.new`, `pane.split`). Where an id, a method, an event or the wire is meant, the words are **window** and **block**, as rex's API uses them (`window_id`, `block_id`, `session.new_window`). The desk's own GTK window is "the desk's window", never a bare "window" where a rex window could be meant.

## Language

### Where things run

**Server**:
The rex program on a machine (`rex server`). It runs that machine's sessions and their blocks, keeps them running whether or not any client is looking, and serves them to clients.
_Avoid_: daemon, broker, authority

**Host**:
A rex server you connect to by label, as `rex hosts` and `hosts.list` name it: a label, the endpoints to try in turn, and an icon. The desk shows the hosts the rex it dials lists, as rex's Mac app shows its remote hosts.
_Avoid_: machine, profile, origin, route

**Host key**:
What the desk keeps a host's facts by: its place, folds, filter choice, marks, forwards and recent paths. A listed host's key is its listed id, and the own host's is the `host_id` rex reports in its `up`, or, when rex reports none, a key for this run alone that is never written. Never the host's label, which may change, and never a fixed "local"; a host whose key isn't known yet has no saved facts applied until it is. nom's own word.
_Avoid_: host name, as a key

**Host handle**:
The store's id for one host object on this run: given as the store makes the host, never given again, never kept. What holds a host past a call (a question, a menu, a prompt, a transfer) holds its handle, and finds no host once the store has let it go, even where a host listed again has its key. nom's own word.
_Avoid_: host key, for what holds a host object

**Home**:
The server a device follows for its hosts and shortcuts (`rex home`). Every device that follows the same home sees the same host list.

**Session**:
A group of related work, such as one project, on one host (rex: "a group of related work, such as one project. The server keeps a session running whether or not anything is looking at it"). It holds windows in an order, and has an id and a label. A host can hold several sessions, in `session.list` order.
_Avoid_: layout (for a session), workspace, project

**Window (tab)**:
A tab within a session (rex: "a window is a tab within a session. It holds a layout of blocks"). API and ids: window (`window_id`). On screen: tab ("New Tab", `client.tab.*`). The session's window order is its tab order.
_Avoid_: workspace; a bare "window" for the desk's GTK window

**Block (pane)**:
One application in a window (rex: "a block is one application in a window"): a terminal, a tunnel (a port forward) or an onboarding walkthrough. API and ids: block (`block_id`). On screen: pane ("Split Pane", `pane.*`). A block that isn't a terminal shows its label, with no stream opened for it.
_Avoid_: view, attachment

**Terminal**:
A block of rex's terminal kind (`com.superlogical.terminal`): a program's pseudo-terminal on its host, with the screen and scrollback the server keeps for it. A terminal running `ssh` belongs to the host whose server runs it; the desk shows it with the ssh icon and the title the remote sets.
_Avoid_: tty (in new text), shell, pty (except the OS pseudo-terminal pair)

**Port forward**:
rex's forward: a tunnel block in a session that forwards a port from one machine to an address on another. Dial: the client listens and the host connects. Listen: the host listens and the client connects. On screen: a tunnel pane, which shows what it forwards and how many connections it relays.
_Avoid_: jump, proxy

**Onboarding block (pane)**:
A block showing a host's onboarding walkthrough (rex's "Open Onboarding Session…"), shown by its label with no stream opened for it.

**Audio block (microphone block, speaker block)**:
A block of rex's `com.superlogical.audio` creator, which lends a client's audio to the host's machine (rex: "audio blocks connect a client to a virtual microphone and speaker"). A microphone block plays its owner's microphone into Rex Microphone, where programs on the host record it. A speaker block sends what programs on the host play into Rex Speaker to its owner. Both are made detached (rex: "Create one detached with session.new_block"). Audio is experimental. nom is a client of these blocks only: the host's side is the server's.
_Avoid_: audio pane, mic

**Rex Microphone, Rex Speaker**:
The devices a host's server adds to its machine for audio blocks, by these names, as programs there see them. On a Linux host they are PipeWire or PulseAudio nodes, there only while an owner's stream is open.

### What you use

**Client**:
A program connected to a server (rex: "a client is one program connected to the server, such as Rex.app or this command"): rex's Mac app, its iOS app, the `rex` CLI, and nom's desk. Each says what it is when it connects.
_Avoid_: viewer, frontend, device

**Desk**:
nom's client: one GTK window whose sidebar lists every host, as rex's Mac app does. nom's own word.

**Toolbar**:
What Rex.app's settings call the row with the desk's own buttons, wherever Toolbar layout puts it: with Left the sidebar's title row, with Above the tab bar.
_Avoid_: top bar, header (a pane has a header)

**Tab bar**:
The toolbar across the top of the desk's window, in place of the sidebar, when Toolbar layout is Above: the session button, the shown session's tabs, the eye, the command mark and the plus.
_Avoid_: tab strip

**Session button**:
The tab bar's first button, with the shown host's icon and the names of the shown session and its host. It opens Change Session…. nom's own word.

**Owner**:
The client a block follows when clients want different things for it, such as a terminal's size (rex's `session.own_block`: "the block follows its owner"). The desk takes a block only at the person's acts: where they last typed, pressed, navigated to or brought the desk's window forward. Focus alone claims nothing.
_Avoid_: controller

**Place**:
Where the desk is in what it shows: which host, which session, which tab and which pane. Each client keeps its own. rex keeps one focused block per window and one active window per session, shared by every client. The desk keeps its own tab per session, and reads each tab's focused pane from rex. nom's own word.

**Id and label**:
rex's names for a session, window, block or client. An id never changes and is never reused, such as `block:01a10d99-0c06-7795-bf67-798ce4c36a33`. A label is a name you choose and can change. The desk keeps rex's ids as they are.

### How blocks are arranged

**Layout**:
How a window's blocks are arranged (rex: a window "holds a layout of blocks"; `session.view` gives "the session's windows, their layouts, and their blocks"): its tiled layer's split tree, with its floating layers in front.
_Avoid_: arrangement; never "layout" for a session

**Split**:
The division of a layout, or of a pane, into two panes side by side or stacked, sized by a ratio (rex's `session.new_split` and its split ids).

**Floating layer (floating window)**:
Blocks floating over a window's tiled layer, back to front, each layer with its own split tree, its bounds as fractions of the window, and a minimized state. A minimized layer isn't drawn and its terminals keep running. API: floating layer (`layer_id`, `session.new_layer`). On screen: rex's Mac app says floating pane and floating window ("Float Pane", "Minimize Floating Window").
_Avoid_: layer (on its own), overlay, popup

**Detached**:
A block the server keeps running outside every window (`session.detach_block`, placement `detached`), which can be placed in one again (`session.move_block`).
_Avoid_: unplaced, hidden, background

### Lua

**Action**:
A named command that a host's `init.lua` defines (`rex.action`) or a client offers (`client.tab.new`). You run it from the command palette, a key or `rex do NAME`.
_Avoid_: command (on its own), macro, hook

**Prompt**:
A question an action asks with `rex.ui.input` or `rex.ui.pick` (rex's Custom UI). Every connected app that can show it is asked, the first answer wins, and a cancel on one cancels it everywhere.
_Avoid_: dialog, popup

**Script**:
A Lua file run by `rex do`, as a client of a server.
_Avoid_: plugin, hook

**Plugin**:
A Lua module a host's `init.lua` names with `rex.plugin` (rex's "block plugins"), which offers block types of its own. The host's server runs it, and `server.plugin_restart` restarts it.
_Avoid_: extension, add-on

### What needs you

**Program status**:
What a program reports about itself with OSC 7501, rex's Program Status Protocol: idle, working, done, blocked or error, as records on its terminal.
_Avoid_: state, activity (Activity is the desk's view that lists it)

**Attention**:
What on a terminal may need you and you haven't seen yet. rex's Mac app marks a tab that has it with a needs-attention dot.
_Avoid_: alert, notification

**Activity**:
The desk sidebar's mode, after rex's Activity mode: the panes across every connected host whose programs are working or need you, one row per pane, grouped by program status: Blocked, Failed, Working, Done, Idle. A row leads to its pane.
_Avoid_: island, inbox

**Tab indicator**:
The mark on a tab showing its terminals' most severe program status (working, a progress pie, or needs attention with its message) and whether it holds attention you haven't seen (rex's "tab indicators").
_Avoid_: tab mark, status dot, spinner

**Badge**:
The desk's count of tabs, across every connected host, with a program that's blocked, failed or finished that you haven't seen, or that you marked unread, leaving out muted tabs (rex's Dock badge; a Linux desk has no Dock).
_Avoid_: unread count, island count

### Words nom doesn't use

- **Daemon**: nom has no daemon; the program on a host is rex's server.
- **Tty**: rex's terminal block (above).
- **Layout**, as a host's tabs and panes: rex's session.
- **Active client**: rex's owner.
- **Needs you**: the desk's list of what needs you is rex's Activity.
- **Client core** and **Link**: the desk holds rex's state once, in `src/desk/`.
- **Preview**: the last-line preview was cut.
- **Exit status**, as a nom daemon's record that keeps a failed program's pane: rex's server decides what a terminal leaves when its program ends.