# What each pet represents

Current decision · 27 December 2026

**Keep the pet stable when conversations change folders.** A pet represents an independent local session when we can identify one. For ChatGPT and VS Code extension conversations sharing a server, one pet shows that server’s combined usage. Terminal clients each keep their own pet. Folder names help explain the work in the inspector. They never cause pets to split, merge or change identity.

## Grouping and labels

| Source | One pet per | Panel label |
| --- | --- | --- |
| Codex extension in VS Code | Verified local extension server with at least one open thread marker | **VS Code** |
| Codex in ChatGPT | Verified local ChatGPT Codex server with at least one open thread marker | **ChatGPT** |
| Codex in a terminal, including VS Code’s integrated terminal | Independent terminal client | First observed working folder, falling back to **codex** |
| Codex in Orca | Dedicated local Codex process tree | First observed working folder, falling back to **Orca** |
| Claude Code in a terminal or VS Code | Independent verified Claude Code process tree | Short verified session name when available, then folder or **claude** |

Two independent VS Code servers can appear as **VS Code** and **VS Code·2**. Two conversations on the same server always share one **VS Code** pet, even in different projects. The same rule applies to ChatGPT. A thread marker can remain open while idle, so its count belongs in the inspector and tooltip. It cannot tell us how many conversations are working.

If a marker check fails twice, a previously confirmed pet keeps its position briefly and shows missing readings. A successful count of zero removes it immediately.

The inspector leads with combined usage across sessions on that server. The marker count and visible workers follow when there is room. With Docker or a process-group estimate, the three-line summary prioritizes the server scope and caveats. Hover for the complete details. If a process list skips a known root, a direct check must still confirm the same user, PID, start time and eligibility to keep its place. A verified session keeps its order and hidden state during the gap, with no stale readings or false left-behind workers.

If the list skips only the server’s host helper, the sampler checks its current parent directly. The parent must belong to the same user, be alive, have started by the time the server launched and match the expected host executable. When these checks pass the server keeps its live readings and arrangement. The host’s resource use stays outside the pet.

When a Claude registration is temporarily unavailable, keep the last verified label for that process. A valid registration can rename it or clear the name. The busy signal still needs a fresh read.

## What the numbers include

- Keep a previously observed detached worker and its later same-user descendants with the original session. A new process under an already detached launcher may first appear as a shell. Once its terminal and supported executable are verified, it owns its tree, even if the PID stayed the same or the earlier session exited. Carry over the verified worker readings. If no baseline exists, mark the first CPU reading partial. A nested CLI previously seen inside the original session stays there. After the original session exits, its surviving workers count as left behind. Exclude a process older than its apparent parent. If a listed child references an omitted parent, verify that parent by user, PID and start time before recovering the link. For a new parent, require a live link to a known member. Limit new-parent checks to 16 per scan and keep the recovered sample partial.
- An orphan first seen under launchd can inherit a session only through a current process group. Require the same user, a verified older leader in exactly one tree, a fresh identity check and no competing ownership. Exclude the monitor and independent session roots. If the leader has shared the group with another verified tree or a sibling in the same shell pipeline, stop inferring new matches from that leader for its lifetime. An omitted list entry cannot clear a dispute for the same live identity. Mark each accepted estimate in the inspector. A matching name or folder alone gives no such link.
- A Docker client in the tree gets a cube even below the top three. Its local process counts. The container and shared VM stay outside the session. The cube takes precedence over a folder or terminal icon, whose explanation stays available in the inspector. Unmatched clients have a Docker explanation on the total and worker footnote. A client name never selects a pet. The local server and worker activity govern the sparkle. A busy VM cannot keep a pet awake by itself.

- Count each process once. A VS Code or ChatGPT pet includes its Codex server, bundled helpers and workers. Exclude the host app, editor extension host and renderer processes.
- Show the three largest processes by the selected metric. Include the PID, age and working folder when available. A pending lookup leaves the folder blank. Show **Folder unavailable** only if the process still has the same identity and the lookup failed. Keep individual workers distinguishable even when they have the same executable name.
- The agent total includes hidden sessions and any remaining shared Codex usage once. Processes left running after their session exits appear separately under **left behind**.

### The terminal daemon

Only Codex terminal clients participate in this estimate. The daemon has no pet of its own. A verified daemon forms a separate tree even when launched from a terminal. A missing registration suppresses its readings. A worker that still belongs to that server should not appear under **left behind**. Across a gap, retain the pending CPU balance only for the same surviving process identity. Reconcile before publishing another rate so the server cannot collect the same measured work twice.

During a server handover, the old server can keep running alongside its replacement. Keep both verified trees separate from the launchers while their identities and executable paths still check out. Count both servers’ overhead under one footer and apply the usual folder rules to their workers. A replacement alone does not make the first server’s workers left behind.

When a daemon is first recognized while running, move its earlier counters out of the launcher's tree. Keep the last verified balance across a missed launcher path or first server reading. When the parent collects the service, subtract CPU already measured for the collected branches. A worker verified to have survived elsewhere cannot have been collected in that wait. Keep any new CPU from the service and independent jobs, even when the parent collects them together. If a service exits with a break in its readings, the launcher may be unable to time the remainder of that combined wait. Report that remainder separately in CPU-seconds. The launcher's own measured CPU and the next independent job keep their usual rates.

When a worker starts during an incomplete reading, count its own CPU once the start time places it inside the measured interval. An unreadable shell can still connect the worker to its parent if its identity and parent were verified. Move that payment with the branch if the daemon registers during the interruption. Recovered CPU without a unique live process stays in the shared remainder.

If one registered service launched its replacement, carry each branch's measured CPU through the actual parents, starting at the leaves. When a child is collected during a sample, reread just its collector and verify its identity. Each additional read requires another confirmed collection. If verification fails, keep the uncertainty visible. After a long interruption, a completed worker's already measured CPU can stay with its verified collector without looking up the exited worker on every poll.

If a matched worker goes missing, keep only its identity and the last verified client for uncertainty reporting. Mark the affected client partial when a worker read, directory match or registration is unavailable. A partial contribution cannot count as quiet or confirm a settled size. Recheck the match on recovery. A verified exit clears the association.

If two terminals can both claim a worker, or a missing peer folder prevents a unique subfolder match, move the measured work to **Unmatched** once. Mark the previous pet with **\*** and pause its quiet cue while the worker could still belong to it. A second pet with reliable readings can still earn its own cue. The shared amount keeps the overall total complete unless a measurement is actually missing. A unique new match, a verified move outside the project, exit or process identity change ends the old association.

| Terminal clients | How to count the daemon |
| --- | --- |
| None | Exclude it from the panel. |
| One | Assign live command workers to the terminal. A terminal icon and **Only terminal** in the inspector identify the estimate. |
| Several | Assign a live worker by a unique exact folder match, then by a single enclosing project when all client folders are known. Home and temporary roots require exact matches. A folder icon and **Folder match** identify the estimate. |

Show **Codex shared server** in the footnote below the pets for measurable daemon and bundled helper usage, including residual CPU credited after exit. Include this in the combined total once. Only the terminal and its attributed workers affect the pet’s size and activity. A helper can start a command whose work still belongs to a pet. The server and helpers stay separate even if their own working folder matches.

Show **Unmatched workers** on the same footnote row only for live, unmatched command workers with measurable usage. Use **Unmatched** and, if necessary, **Server** when the two amounts need a narrower line and **Unmatched Codex workers** when it appears alone. Its amount is separate from **Codex shared server** and included in the total once. Folder matching estimates usage for existing terminal pets. It never decides how many pets to show.

## Why we chose this

In a [single-terminal test](docs/verification.md#sample-checks), the server was nearly 38 hours old and the client was only minutes old. Grouping them made a 27 MiB terminal look like it was using 854 MiB. The separate footnote makes that cost visible without attributing it to the latest session.

In the [two-conversation VS Code test](docs/verification.md#sample-checks), two Python workers held about **293 MiB** in one folder and **388 MiB** in another. Their server and helpers accounted for another **142 MiB** in one sample. The panel showed one **VS Code** pet at **823 MiB**. The inspector showed both workers separately.

That distinction still works if both commands move into the same folder. Their PIDs remain distinct, but the folder alone can no longer tell us which conversation owns each worker.

## Questions for the next review

- Can Codex reliably link a conversation to a worker’s PID and start time, including concurrent commands in the same folder, without reading prompts or transcripts?
- If that becomes possible, how should we show shared server costs and handle missing ownership data without making pets appear, disappear or change identity mid-session?
