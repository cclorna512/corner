# Agent Corner guide

[Back to Agent Corner](../README.md) · [Build from source](#build-from-source) · [How to read the numbers](#how-to-read-the-numbers) · [Scope and privacy](#scope-and-privacy)

See which Claude Code or Codex session is using your Mac’s memory or CPU. Agent Corner puts a small panel in the corner of your screen. Each crab represents Claude Code and each cloud represents Codex. The more a session uses, the bigger its pet grows.

**macOS 14 or later** · Runs locally · Read-only monitoring

Works with supported sessions in terminals and VS Code, plus local Codex work in ChatGPT and Orca. [Get started](#try-it-while-you-work) or [see what counts](../session-grouping.md).

![The same five simulated sessions in Pearl Dark and Meadow, with individual memory readings and a combined total of 346 MiB](agent-corner.png)

*Pearl Dark and Meadow showing the same five example sessions. A sleeping pet can still hold memory.*

![Recently quiet demo with gold stars appearing over builder](recently-quiet.gif)

*The gold stars mean recently quiet. A session can still be waiting for a model response. The clip uses the simulated sessions from `make demo-quiet`.*

See [measurement limits and checks](verification.md) for what the readings can tell you and what still needs desktop testing.

## Try it while you work

### Install the Mac app

On Apple Silicon, download the **Agent Corner DMG** from [GitHub Releases](https://github.com/cclorna512/corner/releases). The app and disk image are signed with Developer ID and notarized by Apple.

1. Quit any earlier copy of Agent Corner and open the DMG.
2. Drag **Agent Corner** onto the **Applications** folder.
3. Eject the disk image, then open **Agent Corner** from Applications.

**Look for the small cloud in the menu bar.** The app stays out of the Dock. With no supported sessions, the cloud may be the only thing you see. Start Claude Code or Codex and give the panel up to five seconds to appear. Click a pet to inspect its processes. Click **CPU** or **RAM** to change what pet size means.

### Build from source

Use Swift 6, the macOS SDK, clang and make. In a fresh checkout, run the following command for Preview. If no supported sessions are active, Preview opens a labeled demo.

```sh
make preview
```

For the live-only build, run `make run`. Quit one copy before launching another. When switching source versions, use a fresh folder or run `make clean` first. After a rebuild, quit and reopen to load the new version.

**Seeing an asterisk?** `*` marks an incomplete reading. For example, a worker can exit while Corner is measuring CPU. Hover over the total for details. If Corner later recovers work it cannot place in time, it reports those seconds separately to avoid a misleading CPU spike.

A background job can go unseen if its launcher exits between samples before Corner observes their connection.

After the first build, you can also double-click **Build/Agent Corner Preview.app** in Finder. Preview includes **Show Demo** and **Return to Live** in the cloud menu. Both versions show a [build ID](verification.md) above **Quit Agent Corner**.

To see **Recently quiet** right away, quit the running copy and use `make demo-quiet`. Watch **builder**. The demo starts 28 seconds into a pause, so the stars appear within a few seconds. Choose **Return to Live** from the cloud menu or by right-clicking **−**. **Replay Quiet Demo** brings builder to the first visible spot even after a swap or hide, then restarts the transition. The live arrangement and your pet limit stay unchanged. For other examples, **Return to Demo** restores the scene you used earlier in this launch.

For a compact focus setup, try **Pearl Dark**, **RAM**, labels on and **Top** controls. Choose three under **Maximum Visible Pets**. Open **+N** to see the remaining sessions. New installs still show up to ten.

Open **Appearance** from the cloud menu or right-click **−** on the panel. Choose **Glass** (the initial default), **Pearl Light**, **Pearl Dark** or **Meadow**. Glass follows the Mac’s appearance. The other three keep their palette. Switching keeps the panel in place and preserves pet order and readings. Each build remembers your menu selection. If you previously saved automatic Pearl, the first launch selects and saves the Pearl shade matching your Mac at that moment.

To start directly in [Pearl Dark or Meadow](agent-corner.png), quit the running copy and use `make pearl-dark` or `make meadow` in the project directory. These launch shortcuts apply to one run. Select a style in **Appearance** to save it.

- The preview uses live sessions when available. If none are present at launch, it displays a labeled **Demo** using the supplied example. The first live session replaces the automatic demo. The preview bundles its example data and artwork, so it can move outside the project directory on your Mac.
- **Build/Agent Corner.app** is the optimized live-only build. With no supported sessions or previously observed workers, only the menu bar cloud remains. A new session can take up to five seconds to appear.
- Click **−** beside the RAM/CPU switch to hide the panel and inspector. Choose **Show** from the menu bar cloud or open the same app again in Finder to restore the panel at its previous position with the same pet order.
- If the menu bar is crowded, right-click **−** on the panel for the full cloud menu. If you reopen the running app when no sessions are available, the menu opens at the pointer. After installing a new build, quit the old running copy once to pick up these changes.
- Choose **Maximum Visible Pets** in the cloud menu or by right-clicking **−**. Set a limit from 1 to 10 (default 10). Extra sessions appear as **Waiting for space** under **+N**. The inspector calls them **Off panel** because they can still be working. Raising the limit brings them back in order and leaves **Hidden by you** alone. The same limit applies to live sessions and the demo.
- **Drag any corner** to scale the whole panel from 85% to 175%, as space allows. The opposite corner stays put. If the panel is near the bottom right of the screen, pull the top-left corner outward. **Reset Panel Size** restores 100% and keeps your pet limit. Each build saves both settings.
- The panel fits the visible pets in one or two centered rows at your chosen scale. RAM and CPU share the same space for each pet. Switching views changes the pet size and reading while keeping its feet and click target in place.
- With four pets, the panel averages the RAM and CPU centering adjustments across both rows. Either metric opens with the same click targets. Opposing loads can still leave uneven margins. With five or six pets and **Top** selected, **+N** and the hidden total sit below the usage figures when sessions are hidden. Five and six pets can share the same panel size when large pets need the room.
- A growing pet uses empty space first. If both readings need less room for two seconds, its neighbors can move closer. The glass keeps spare space for brief pauses. If a fresh layout would save at least 15% of the panel area for a full minute without widening or raising it, the glass can contract. With two or three visible pets, a row can also shed at least 24 points of spare height after a full minute. An eligible full refit always takes priority. The last two polls must have complete RAM and CPU readings for every visible pet. When a drag holds the layout still and one unseen reading replaces another, the minute starts over on the next displayed reading. Wake and gaps of three seconds or more restart the wait. A partial number marked **\*** delays confirmation. A timing estimate marked **≈** can still qualify. Hovering over the panel, using the inspector, switching metrics, dragging or resizing defers that change. Changing the visible sessions or toggling **Show Labels** fits the panel again. Dragging keeps the panel inside the visible display, clear of the Dock and menu bar. The lower-right corner stays anchored when space permits. If a new row needs a temporary adjustment, the original position returns when the row goes away.
- In the cloud menu, turn off **Show Labels** for a smaller panel. Hover over a pet to see its name and reading, or click for the inspector. The total and RAM/CPU switch stay visible.
- Open the cloud menu or right-click **−** and choose **Totals and Controls → Top** (default) or **Bottom**. With two or more visible pets, **Bottom** puts the RAM/CPU switch, **−** and any **+N** directly under the pets. The totals sit on one centered line below the controls. This adds 22 points of height if the top bar fits on one row. The optional Codex footnote always comes last. A single visible pet keeps its horizontal layout. Each build remembers your choice.
- Drag **Opacity** left for more transparency, or right for a stronger background. The default is 45%. If text shows through Pearl Dark, try 70%. At that setting Pearl’s gradient matches the three color stops in the design kit. Fixed themes keep a minimum tint or landscape layer for readability. macOS Reduce Transparency makes the background opaque.
- Switch **RAM** and **CPU** to resize the pets and rank the inspector. Click a pet, use the arrows to inspect other sessions, then Escape or × to dismiss.
- **Drag a pet outside the grid** and drop it on **Hidden sessions** or the smaller **Hide Pet** target. Returning to a pet on the grid swaps the two pets. If space is too tight for either target, drop on **+N** when available or right-click the pet and choose **Hide Pet**. A waiting session automatically fills the open spot. Hidden sessions still contribute to RAM and CPU totals.
- **Drag a row back** onto the main panel to restore a session. When inspecting a hidden row, **Back to Hidden sessions** or Escape returns to your place in the list. Escape again closes it. Waiting sessions can show the recently quiet stars in the list and the same hint in +N help. A deliberate hide keeps the hint inside the list. The compact bar works even if you hide every pet. When you reach the visible limit, restoring a session moves the last visible pet to the front of the waiting list. Releasing outside both panels cancels the drag.
- Click **+N** or choose **Hidden sessions** from the cloud menu to keep the list open for several moves. **Hidden by you** sessions stay off the panel until restored. **Waiting for space** sessions appear automatically in order. Click the crossed-out eye to keep a waiting session hidden. Click the open eye to bring a manually hidden session back.
- While you point at the open list, the window and its controls stay in place as the numbers update. Scroll to reach new sessions. If that session leaves or becomes visible, its previous position stays inactive until you move away. Scrolling and explicit navigation can reposition the list.
- For a click-only alternative, right-click a pet and choose **Hide Pet** or right-click a hidden row and choose **Show on Panel**. Clicking a pet or a row also opens its inspector, which has a **Hide** or **Show** control.
- **Drag a pet onto another pet** to exchange their spots. Positions freeze on mouse-down. The outline shows the drop target and the other pet previews its new position. With four pets, each row can use a different height. A large pet tucks into a smaller preview during a drag. The rows adjust after release, keeping both columns aligned.
- With five pets, a large pet in the shorter row can use the spare width there. The panel holds still during a drag. On release the panel can widen to fit the new top row or contract when the large pet moves back down. Both rows keep the same height. With seven or nine pets, the shorter row stays centered and every spot can fit the largest pet. As you drag across rows, the lifted pet slides toward the outlined spot. Small sideways movements near a boundary keep the highlighted target. Aim toward the center of the next pet to switch targets. On grids with different column widths, a large pet can tuck into a narrow preview. On release the pets slide apart if they need more room.
- If the roster changes during a drag, the swap is canceled. You can also right-click a pet and choose **Move Earlier** or **Move Later** to step through the visible pets in reading order. Move the panel by dragging the total or empty margins.
- Sessions start in discovery order. Order and visibility survive live updates, panel Hide and Show, label and metric changes. When a session exits, the remaining pets keep their relative order. The demo has its own arrangement. Quitting clears both arrangements.
- **Show Demo** combines the six supplied examples with six synthetic sessions. At the default limit of ten, open **+2**, drag **web** into the list and watch **worker** take a spot. Drag **web** back to the panel to restore it. The supplied example has two node processes under **web**, including PID 4980 holding 6.8 GiB. Switch to CPU and open **cusp** to see how two compiler processes contribute to 176%. All twelve examples have synthetic RAM and CPU breakdowns. Working folders require live readings.

## How to read the numbers

With one visible pet the panel places the pet on the left and the session name, numbers and controls on the right. If other sessions are hidden, **+N** sits above the switch. The number beside the name belongs to that pet. The line below includes all tracked sessions and shared costs. For example, **api 111 MiB** plus **+1 · 107 MiB** gives **218 MiB** before any separate server costs. When only one session contributes, the panel shows its usage once.

The panel keeps **agents / Mac in use / capacity** on one line, including in the single-pet view. Narrow panels use condensed type. For example, **1.3 GiB / 12.5 GiB / 16 GiB** means tracked agents hold 1.3 GiB on a Mac using an estimated 12.5 GiB of its 16 GiB. Hover over the numbers for a breakdown. The first value includes hidden sessions and counts shared Codex server usage once. The middle value already includes agent activity.

- **RAM** adds the live physical footprints of tracked processes. Readings below 1 GiB use MiB. The whole-Mac estimate uses [Darwin page counters](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/vm_statistics.h) for anonymous pages minus purgeable pages, plus wired memory and physical compressor storage. It excludes file cache and may differ from [Activity Monitor’s Memory Used](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac).
- **CPU** uses 100% for one logical CPU throughout. For example, **35% / 156.7% / 800%** means tracked agents used 0.35 cores and the Mac used about 1.57 of eight cores. The Mac value comes from the change in busy and idle CPU ticks. It shows **—** until there are two valid samples at startup or after wake. Demo panels show **—** for Mac readings.

An 88.5% reading over one second means the tree was credited with about 0.885 CPU seconds. When you see **≈**, open the inspector or hover over the total. For example, **72% CPU observed · 16.5% timing uncertain** means the sampler directly measured 72% and found the remaining 16.5% in a parent's child counters. That remainder can include earlier work. **Other / exited** includes work outside the top three, including both measured and uncertain CPU from workers that exited.

If a session's CPU is unavailable, the first value shows **—\***. Hover to see the measured subtotal and which sessions are missing. During worker churn, **\*** can also mark a partial reading. A worker born within the last interval can contribute its own CPU immediately when its identity and start time are verified. Partial readings alone cannot put a pet to sleep. A previously matched Codex worker can become ambiguous when a second terminal opens in the same project. The first pet gets **\*** and cannot earn a quiet cue from that gap. The worker stays under **Unmatched**. The total can still be complete because that work is counted once. The comparison with the Mac turns amber only when directly observed agent CPU exceeds the Mac estimate. If delayed CPU alone takes the total above that estimate, the panel keeps **≈** in the normal text color. The two sets of counters cover slightly different intervals.

The sampler checks about once a second while sessions are present. The panel skips identical displays and keeps the underlying data current for inspection. After at least 2% CPU, a change in the worker list or a verified busy Claude session, the sampler also checks for workers about 250, 500 and 750 milliseconds into the next interval. If a worker exits, its last measured CPU still counts toward that interval. When macOS transfers CPU time to the parent, the sampler subtracts work already seen on that branch, even if the transfer takes several polls. These checks never advance the pet's activity state on their own.

When a worker outlives its launcher, the sampler keeps checking that worker during busy intervals. Each check allows up to 128 direct identity lookups for missing descendants, including rechecks around counter reads. A matching PID, start time and user let the sampler count CPU through the last verified reading. Once a change of parent is verified, it stops expecting a transfer through the old launcher.

Work after a detached worker’s last observation can still go unseen if it exits before the next check. An exited worker may be missing from the process list while its final counters are still available. Corner checks the same process identity again after reading the parent. When the exit record proves that the parent has yet to collect the worker, another job can count immediately. If the last live reading and a verified exit time place the worker’s own final CPU in this interval, it counts as observed work. The same CPU cannot count again at collection.

During cancellation, Corner checks whether the CPU and elapsed time collected by a parent could include the workers already measured. It first reserves the minimum CPU and elapsed time for direct children that the same parent has already collected. The combined deduction cannot exceed what the launcher could have collected. If a later exit record proves a previous deduction was too large, Corner can return those CPU seconds separately from the current rate. When several orders still fit, **\*** can mean some work is missing or its timing is unclear. The inspector explains incomplete readings. If there is little room, hover over the note for the full explanation. The same explanation is available through accessibility and when hovering over a hidden session.

If the process list skips a new worker, Corner can check the immediate children of an existing session and a new helper. In a Claude or Codex terminal, seeing the helper launch can also let Corner recover its first worker on the next reading. If both lookups miss the whole branch, some work can still go uncounted.

A worker can start while Corner is reading the process list. When the preceding scan and the verified parent chain bound its start, the rate includes only work that could not have run before the previous timestamp. The inspector reports the remainder in CPU seconds. An unreadable sibling no longer discards this worker’s measured CPU. If a new worker or its parent has unreadable counters, the next complete sample can still confirm their identities and relationship. Corner reports any verified older work separately. Corner also checks for workers already measured when a Codex service first registers. A service that predates the available readings still needs a baseline.

Unmatched child credit is marked **≈**. A pet's size follows the displayed amount. Only directly measured CPU can trigger a CPU warning or a hop. Even an expensive short job can miss the warning if all its CPU appeared later in its parent's counters. Capacity is checked across all tracked process trees, including hidden sessions and the terminal server, before assigning work to pets. For example, on eight cores, 500% observed plus 400% uncertain over one second shows **500%\*** and four excluded CPU seconds. If measured CPU alone exceeds capacity, the affected rates reset. A worker older than the preceding scan with no matching history, a broken sequence of readings or a wake event can also require a fresh baseline. Comparisons with the Mac use the same precision as the displayed numbers. A value below 0.1% has no precise displayed magnitude to compare against an idle Mac.

If the process list skips a known session, the sampler checks its identity and eligibility directly, then retries the list. A still-verified session keeps its position and hidden state with missing readings until it returns. Missing but readable workers keep RAM marked partial. The first complete poll restores the CPU baseline. After a worker read fails, verified changes in individual processes can still contribute on that poll and the first recovery poll. On the first reliable reading, the sampler subtracts CPU it already counted during the interruption. Any additional child CPU that can be traced to the latest wait appears once as **≈** with **\***. The inspector or hover text shows CPU with no reliable interval separately in CPU-seconds. For example, five CPU-seconds accumulated across 30 missing readings do not become a 500% spike. When a separately measured service exits after an incomplete reading, the sampler subtracts verified work it has already reported. If a service is first recognized while collecting a child, the earlier measurements follow the child into the service’s accounting.

On an eight-core Mac, 500% CPU means about five cores of work over the sampling interval. A parallel build can reach that level even when the agent itself is nearly idle. Click the pet in CPU view to see the busiest processes still running. The app keeps no historical list of exited commands.

In RAM view, a 500 MiB cloud is about 62% wider than a 100 MiB cloud. A 500 MiB crab is about 13.4 points taller than a 200 MiB cloud. The artwork has different proportions, so equal readings give the two species similar visible area. Use the numbers to compare close readings.

The [RAM sizing curve](../sizing.md) keeps small sessions comparable across Macs. Above 1 GiB it spreads the remaining growth over the Mac’s installed memory. On a 32 GiB Mac, a crab grows from 108.3 points at 8 GiB to 110.3 at 16 GiB and 112.2 at 32 GiB. Other sessions and changes in free memory do not affect its target size.

On an eight-core Mac, a Codex cloud grows from 44.5 points wide at idle to 56.5 points at 10% CPU. The layout updates when width changes by at least 3 points in CPU view or 1 point in RAM view. Small changes add up. After five steady RAM samples, the pet can also [adjust inside its existing space](../sizing.md#when-a-small-change-settles) without moving the panel. The numbers and activity cues still use every sample. Pet size reaches its maximum at all installed RAM or half the available CPU capacity.

A large sleeping pet in RAM view means a quiet session still holds memory. Switching to CPU will shrink it if usage is low. Click the pet to see whether the memory belongs to the CLI itself or to a child process.

| Mark | Meaning |
| --- | --- |
| zz | Ordinary sleep after 15 quiet seconds, or after the stars expire. One confirmed CPU reading of at least 1% wakes a sleeping pet. |
| ✨ | Recently active, now quiet. The pet keeps its eyes open. Two gentle shimmers give way to still stars for up to two minutes. Reduce Motion keeps the stars still throughout. |
| Hop or dot | Two consecutive samples confirmed at least 2% CPU activity. After a short burst, three consecutive reliable readings below 1% stop the hop while the eyes stay open. Reduce Motion uses the dot. |
| — | No valid reading yet, or the sampler needs a fresh baseline. |
| * | Partial value. Hover for details about missing readings, pending worker counters or excluded CPU time. |
| ≈ | Worker CPU can arrive late or be missed when jobs exit together. The agent total also gets this mark if it exceeds the Mac estimate. |
| Amber ↑ | A session exceeds 25% of installed RAM or its directly observed CPU exceeds half the available CPU capacity. A RAM pet can keep growing after the arrow appears. |
| Cube | A Docker client is present. The pet excludes container and VM usage. |
| Other / exited | Session CPU outside the displayed processes, including work credited after a worker exited. |

### When the stars appear

The stars mean **local work has gone quiet**. An agent may still be thinking, waiting for input or blocked. For a shared host such as VS Code or ChatGPT, the signal covers the whole pet. A busy background worker can keep it awake. Conversely, work inside a Docker container can continue after local CPU falls quiet. A sparkle can appear during that work.

- Each burst can earn one sparkle. Confirmed CPU must stay at or above 2% of one logical CPU for six seconds, or for at least three seconds totaling one CPU-second. The first 15 seconds after discovery or Mac wake are excluded.
- The pet rests with open eyes until it has spent 30 of the last 33 seconds below 1% CPU. An occasional spike can delay the mark briefly. Two consecutive readings at or above 2% restart the wait or clear the stars. A verified busy signal from Claude does the same immediately.
- Hiding the panel leaves sampling running. Missing readings and sleep discard unfinished progress. After a gap an existing mark can return on a fresh quiet reading for the same pet, with its original expiry and no repeat shimmer.

### Session details

Claude pets retain their last known name across missing registration reads. Renaming a session updates its label. On grids of four to six pets, long names may shorten in the middle to keep the panel compact. Hover over a pet for the full name. Terminal and Orca sessions without a short, verified name use the first observed working folder. Codex servers in VS Code and ChatGPT keep their host labels. Duplicate labels receive stable suffixes.

The inspector shows the process age immediately when available. Folder names appear after the first lookup for the selected pet. **Folder unavailable** means the lookup failed for a process whose identity still matched.

A detached worker stays with its original session while it remains identifiable. New children of that worker count too, except when an independently verified agent starts inside a detached terminal. A new terminal can start as a shell and then run a supported client with the same PID. Once verified, that client gets its own pet and keeps its workers. A previously observed nested agent stays with its original session. If a shell exits before the first sample, the sampler can sometimes link an orphan by its process group. It needs a still-running, older group leader inside one verified session. If two agents or pipeline neighbors share the group, the app stops using that leader to infer ownership. The inspector marks this as an estimate. After that session exits, the **left behind** count and memory appear separately. Hover over the count to see process names and PIDs. Quit clears these links. A new process group, a missing leader or competing sessions can leave an unseen background job unassigned.

## How shared Codex work is counted

See [What each pet represents](../session-grouping.md) for the grouping rules and the reasons behind them.

Each independent local Codex process tree gets one pet. **Codex (Orca)** identifies a dedicated local process launched through Orca’s provider. Its pet includes that process and its own descendants. Orca's parent app, launch host and renderer stay outside that total.

**VS Code** shows the local Codex extension server and its own workers. Select the pet to see **Codex (VS Code)**, the server PID and its busiest processes. The editor, plugin host and renderer stay outside the total. An integrated terminal running the Codex CLI uses the usual terminal rules.

**ChatGPT** and **VS Code** each get one pet per local Codex server with at least one open thread marker. Switching conversations can reuse the same server, so the same pet shows the combined CPU and RAM of the server and its workers once. Hover or click to see the marker count and whether a command worker is visible. The server can hold several markers while idle. The count cannot tell us how many turns are running or which conversation launched a worker.

If checking thread markers fails, the app retries once. For a previously verified server it keeps the pet’s place for less than three seconds from the last successful check. The pet shows **—** and contributes no stale RAM or CPU during that gap. A confirmed zero removes the pet immediately.

For example, a command that holds 500 MiB can grow a 200 MiB ChatGPT pet to roughly 700 MiB. When it exits, the pet can return to 200 MiB while the server and its bundled helpers stay in memory. The inspector includes those helpers in usage and excludes recognized helpers from the count of visible command workers.

Some Codex terminals run shell commands through a shared background server. The app measures the entire server tree once per poll. Only terminal clients participate in this estimate, including when an Orca session uses the same folder.

- **Codex shared server** in the footnote below the pets shows the terminal server and recognized runtime helpers while a terminal is present and there is measurable usage. The line follows the RAM/CPU switch. When both footer amounts need space, “Server” is short for “Codex shared server”. Hover for process details. The combined total includes this amount once. The server has no effect on a pet’s size, hopping or stars.
- With one terminal, its pet includes the client and live command workers. A **terminal icon** and **Only terminal** in the inspector mark this estimate. For example, a 27 MiB client with 827 MiB of server overhead shows **27 MiB** on the pet, **827 MiB** above it and **854 MiB** in the total.
- With multiple Codex terminals, a **folder icon** marks a reading that includes workers matched by folder. An exact working directory match takes priority. A worker in a subfolder such as `.build` can also join a single enclosing project if all client folders are readable. A session opened at the home directory or a shared temporary root gets exact matches only. The inspector marks these processes **Folder match**. Folder matching is an estimate.
- The **Unmatched workers** amount (**Unmatched** on narrow panels, **Unmatched Codex workers** when shown alone) on the same line shows only live workers with measurable usage that cannot be matched to a single session. It disappears when those workers exit. A quiet worker with memory still allocated can appear here. Hover for its process name, PID and reading.
- When startup time is uncertain, the warning and any CPU seconds excluded from the rate follow the worker to its matched terminal or **Unmatched workers**.
- CPU credited to the server after a worker exits stays with **Codex shared server**. The **Unmatched workers** amount excludes this credit and the server overhead. When a replacement server starts before the previous one exits, the same footer includes both verified servers. Connected workers still follow the usual matching rules.
- No server pet appears. The server alone cannot keep the panel open. If the same verified server returns after a terminal gap, the sampler remembers CPU already counted for its workers and skips a rate across the gap. A missing registration temporarily excludes server measurements and marks the total incomplete.

## Compare with Activity Monitor

Select RAM and inspect a pet. Compare the process IDs with Activity Monitor's Memory column at the same time. The first number includes hidden sessions and any shared server remainder, so it can exceed the sum of the visible pet labels. Compare the middle number with Memory Used. macOS and the app may display different units or round values differently.

The readings cover directly attributable memory. VS Code extension hosts and renderer windows can serve multiple projects or extensions. WindowServer serves the desktop. A container started by an agent can keep using memory inside Docker's virtual machine after the initiating command exits. These costs can be related to your work without belonging to a single local process tree. Agent Corner leaves them out of the pet totals. A **cube** beside the reading means the session currently includes a process named `docker`, `docker-compose` or `docker-buildx`. This hint can disappear while a container keeps running. A short command can finish between polls. The app does not query Docker.

A Docker command follows the same rules as other workers. A child of a verified local agent or desktop server counts toward that pet. A command launched by the shared terminal server follows the sole-terminal or folder estimate. If no terminal is a unique match, its local usage appears in **Unmatched workers** and hovering explains the Docker exclusion. A Docker client outside any tracked tree does not count. The process name alone never assigns an owner.

## Test RAM in Codex

Select **RAM**. Use a temporary Codex session in a directory that no other Codex terminal is using. Ask that session to run the following command in the foreground and wait for it to finish.

```sh
python3 -c 'import time; data = bytearray(b"x") * (470 * 1024**2); time.sleep(45)'
```

Click the session and look for Python. This adds about 475 MiB including interpreter overhead, then releases it automatically. A 29 MiB session reached 506 MiB during the live check. A command run directly in a separate shell has its own process tree.

## Scope and privacy

The app uses the macOS SDK's libproc interfaces, SwiftUI and AppKit. It runs as the current user without a service, network access by the app, terminal automation, CLI hooks or stored activity history. It reads executable paths, process identities and parent links, terminal status, resource counters and relevant working directory names. It never reads process arguments, environment variables, transcripts or prompts.

For a detected Claude root, the app checks the local registration file at `~/.claude/sessions/<pid>.json`. It matches PID and launch time before using a user-assigned or automatic name. A timestamped **busy** status keeps a pet awake, except for parked work. Missing or unrecognized status falls back to CPU activity. Status alone cannot trigger hopping or change any measurement. The app saves appearance, label visibility, opacity, the visible limit and panel scale. Session names and measurements stay in memory.

For shared Codex work, the app reads the PID and launch time from `~/.codex/app-server-daemon/daemon.pid`. It checks both against a same-user process running the native executable in the local server release directory. An updater using the same executable is excluded. Full working directories are compared in memory for the current scan. Only the last component is displayed. If the registration is missing, stale or unsupported, terminal monitoring continues without a shared reading.

Local terminal sessions require a recognized native executable. Supported layouts include native versioned Claude, standalone Codex, common Homebrew locations and recognized native binaries launched by npm. A Node-only wrapper is ambiguous.

Orca can start native Codex without a terminal. Agent Corner checks the Codex executable and its direct parent, the same user's `Orca.app/Contents/MacOS/orca-provider-exec` under `/Applications` or `~/Applications`. Remote sessions without a local Codex process are outside this check.

For ChatGPT, Agent Corner checks the bundled Codex executable and matching Codex (Aperitif) helper under the same installation. The ChatGPT interface, renderer and separate maintenance process stay outside the total. For Codex in VS Code, it checks the native binary inside the current user's `~/.vscode/extensions/openai.chatgpt-…` installation and the parent plugin host in Visual Studio Code under `/Applications` or `~/Applications`.

For both servers, Agent Corner compares device and inode numbers for the server's open files with empty, UUID-named markers in `~/.codex/thread-writer-locks`. It does not open the markers, retrieve the names of other open files, connect to the server, or read thread contents. If the installation layout changes or the markers are unavailable, detection may stop.

The Claude Code extension in VS Code starts its own native binary without a terminal. The app checks the Anthropic extension path under `~/.vscode/extensions` and the same-user VS Code plugin host. Each qualifying root gets a pet. VS Code itself is excluded. The app counts local processes, so the number of pets may differ from the number of chat tabs. Other terminal-less workers can count as descendants of a known session. Remote jobs, Docker workloads, CloudDesk and ordinary chats without a local Codex server are outside the intended scope.

Agent Corner runs with App Sandbox off and does not need elevated privileges. Use it where local process monitoring is permitted. Local builds use the linker’s normal signature. Developer ID signing and Apple notarization are separate release steps.

## Build and check

Use macOS 14 or later with the Swift 6 command line toolchain, a macOS SDK, clang and make. The build targets the current Mac's architecture. No third-party libraries or package downloads are required.

| Command | Result |
| --- | --- |
| `make preview` | Build and open the optimized local preview. |
| `make demo-five` | With the app closed, open the preview on the original five-session RAM example, even if live sessions exist. Use **Return to Live** to switch back. A normal launch restores the 12-session demo. |
| `make demo-quiet` | Open the preview just before **builder** goes quiet. See the two shimmers, then the change to zz after two minutes. |
| `make preview-check` | Build the preview, copy it to a temporary folder and verify the bundled artwork and demo without opening a window. |
| `make pearl-light`, `make pearl-dark` or `make meadow` | Open the preview in Pearl Light, Pearl Dark or Meadow for this run. The older `make pearl` shortcut opens Pearl Light. Quit any existing copy first. |
| `make run` | Build and open the optimized live-only app. |
| `make preview-app` or `make app` | Build without launching. |
| `make test` | Exercise fixture totals, artwork, layout, grouping, visibility, timing, retention and inspector behavior. |
| `make window-check` | Exercise swaps at intermediate sizes, leaving and returning to the grid on small screens, dragging between panels, +N, minimize, restore and native scrolling in hidden AppKit panels. |
| `make smoke` | Load the plush assets, both Pearl waves and Meadow from a test app and print aggregate live detection counts. |
| `make render` | Render synthetic light and dark examples at 1× and 2× into `.build/renders`. The compact examples use a gradient to simulate a blurred desktop. Real glass requires a desktop window. |
| `make motion-preview` | Replay RAM and CPU switches, a synthetic burst and delayed contraction in `Build/Compact.gif` without running a workload. |
| `make pearl-preview` | Use the optional design kit to render `Build/Pearl.png` in both appearances on simulated backdrops. This leaves the live theme unchanged. |
| `make source-export` | Use Python 3 to create a local review archive from the explicit list in `Tools/SourceFiles.txt`. The command prints the archive SHA-256. Keep it with the running build ID when reporting an issue. Review the archive before sharing. |
| `make clean && make check` | Recompile and run the probe, tests, packaged smoke check and renders. Build both apps. |
| `make benchmark` | Compare a CPU burn and three parallel builds with wait4. Check work before and after launcher exit, the next job, the following idle interval and the cost of extra lookups during a 192-file build. |
| `make sampler-cost` | Time 24 seconds of optimized live polling, including worker checks, and report individual stage costs separately. |
| `make app-cost` | Measure the CPU and memory of one running app from this project's Build folder for ten minutes. Use `make app-cost DURATION=30` for a short check. |

For a desktop performance check, launch the latest live build with `make run`. Measure several quiet sessions with the panel visible, then hidden, then without any sessions. Record panel visibility and workload alongside each result. The goal is below 1% of one core over ten quiet minutes. The sampler-only measurement excludes window rendering. Keep active use separate from the [quiet measurements](verification.md#desktop-checks).

The app reads the first five colors from the original atlases and the other five from 20 individual PNGs in `Plush_10/Plush.xcassets`. Keep both asset folders in the project when building. See [verification notes](verification.md) for checks and limitations.

## License

Agent Corner is licensed under the [GNU Affero General Public License, version 3 only](../LICENSE) (`AGPL-3.0-only`). This covers the entire project, including the source code, documentation, icons, pet artwork, backgrounds and demo media.

Agent Corner is an independent project. It is unaffiliated with Anthropic or OpenAI.
