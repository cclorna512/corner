# What Agent Corner can measure

[Agent Corner](../README.md) samples local processes. [Session grouping](../session-grouping.md) explains which processes each pet includes. The examples use simulated readings.

## Measurement limits

An asterisk (`*`) marks an incomplete reading. A launcher handing off to a client can briefly trigger it even when the total is complete. If a session becomes unreadable just as your Mac wakes or sampling resumes, the next few readings can omit its RAM or CPU without showing an asterisk.

- A sleeping pet can hold substantial memory. Recently quiet means local activity settled. A remote model may still be working.
- The agent total counts hidden sessions, shared server overhead and unmatched workers once each. The Mac total uses different counters. A delayed child exit can make a single CPU reading exceed the Mac estimate. Hover for the observed and uncertain portions. Only observed CPU can trigger amber in this comparison, a pet, a hidden row or the hidden total.
- A process that leaves its launcher before the first sample may be missed. Folder and process group matches are estimates. Docker's virtual machine and activities inside containers are outside the total.
- VS Code and ChatGPT can share a server across conversations. A host pet can cover several conversations.
- A long pause in the interface can delay sampling. After a gap over three seconds, the CPU baseline resets and the first reading shows **—**. Work entirely inside that gap can be missed.
- After a Codex terminal reconnect, the first interrupted interval has no server rate. If the process list briefly omits the server, Agent Corner checks its identity directly. If it cannot verify the same live parent, it discards the previous balance. Later child CPU can then be counted again. A real terminal restart under load still needs verification.

## CPU accounting checks for contributors

- Give a collector a helper with a worker and a second direct child. Collect both direct children while the helper either collects or abandons the worker. Keep an independent job on the same poll and another one on the next. Repeat with the sibling's exit already visible and with the input order reversed. Compare both CPU and elapsed lifetime.
- Make two workers' final counters unreadable. Return the exit records one at a time. The separate CPU seconds may only increase by the amount the matching records prove. A later real wait must not repeat that work.
- Start a worker while the process list is being read and hide a sibling's counters for a poll. Check that both workers' verified CPU survives. Repeat with the parent or new worker unreadable instead. For those cases require matching identities and parentage on the next clean poll. Try a changed PID, a moved child, a reset and two consecutive missing samples.
- Interrupt a peer's readings while a worker starts and exits. After reading the whole tree again, count each payment once. Check the following independent job. Delayed CPU that reaches the parent in the latest interval can appear with **≈** and **\***. CPU spanning missed readings appears separately in CPU-seconds in the details and contributes nothing to current load. A failed identity check or wake breaks recovery.
- A parent can collect another job while an earlier worker is still waiting. Corner checks the child's exit record after reading the parent. An exit record with a verified start time lets unrelated work count without using the earlier worker's payment. A stale counter alone cannot establish that order.
- Vary which siblings a helper collects. Check that their combined deduction fits the helper’s final counters and that its own final CPU survives. Move a wait between the parent and worker reads. Repeat with no final record, stale counters, a reused PID and a delayed matching record. Previously excluded work must never produce a new spike.
- If a launcher disappeared, its parent's CPU and collected lifetimes can rule out a wait that could not have fit. Several orders can still fit the same totals. Corner keeps the conservative amount and marks unresolved transfers with **\***. That reading cannot establish quiet. A worker that escapes before Corner sees the change can still be missed.
- For a process born during enumeration, verify both the current physical chain and its start time. Withhold up to the machine's full CPU capacity from birth to the last timestamp. Keep those CPU seconds separate. Do not backfill a previously running worker with no trusted interval or a reused process identity.
- Drop a new worker or both new rows from the first list while the direct child query still returns them. Start work after the poll. Compare lifetime CPU and the following job. Retry with an older birth, a changed identity, an unavailable child query and a wake.
- Hide the worker from both lists for one poll. If a newly born direct helper was verified in a clean Claude or Codex terminal interval, its first live worker can qualify on the next poll. Check that only the guaranteed share enters the rate. Repeat after a change of parent, a service split or a reset. If both lists missed the whole branch, keep the reading incomplete.
- Let a newly launched helper and worker run above 2% together, then drop below 1% for a poll. Verify one additional round of worker checks before both processes disappear. Test a cancellation alongside a sibling job, a normal wait and a separate job afterward. A quiet launch, direct workers alone and a wake must not extend sampling.
- In two Codex terminals, start a server worker during enumeration. Check the inspector, hidden help text and accessibility descriptions for each terminal. Only the affected share should show the startup warning. Repeat with no matching folder.

## Sample checks

- Compare the current rate, CPU seconds excluded from the rate, their combined lifetime, a second session and the next job. Include both an orderly wait and a cancellation with fresh work at the helper and its parent. Verify an exited worker can reappear under a different parent after a missed listing without a second deduction.
- Aim at a hidden session, change the roster before pressing, then test a click and a drag. A surviving row should stay in place with fresh numbers. A missing or promoted row should have no action. Repeat near the scroll limit and after several removals. Check the eye, title and close button in a constrained work area, including 175% zoom and a list overlapping the panel. Confirm departure and deliberate scrolling release the hold.
- Compare two displayed CPU values that round to a tie. Check that the Mac comparison stays neutral. Hover over an incomplete CPU or RAM reading in the hidden list and verify the explanation for the selected metric.

With one terminal, 27 MiB belonged to the client and 827 MiB to the older server. The server amount appears separately. Two simultaneous VS Code workers held about 293 and 388 MiB. Their host and helpers accounted for another 142 MiB. The inspector separated the workers while the pet reported 823 MiB.

From a fresh source directory, use `make -j3 check motion-preview pearl-preview` with no flag overrides. Both apps use Swift 6, `-O -whole-module-optimization -j 2`, the host architecture and a macOS 14 deployment target. The menu shows Live or Preview and a build ID. During packaging, the Makefile records the first 12 hex digits of the executable’s SHA-256 before distribution signing. Signing changes the executable hash. To verify a download, run `shasum -a 256` on the original DMG or source ZIP. Compare the result with the line for that filename in `SHA256SUMS.txt` from the same release. Rebuilding leaves the running copy unchanged. Even clean builds of identical source can have different executable IDs. For a bug report, include the ID of the running app and, when available, the SHA-256 of the original source archive (`shasum -a 256 "Build/Agent Corner Source.zip"`).

The launcher-exit replay covers zero, four and eight concurrent jobs, normal collection and the next fresh job. The window checks cover one-pet total drags, scale limits, corner buttons and interrupted resizing. The tests include a reconnection with a missing process row, process identity changes, hidden sessions, resize corners and swap motion. In a replay of a 2.50 CPU-second job, the total stayed at 2.50 when the process list omitted the server on the second poll without a client. The worker test used real macOS counters with simulated terminal connections.

## Desktop checks

- Start a new terminal under a launcher that has already detached. Wait two polls before replacing the shell with a supported client under the same PID. Keep one earlier nested client as a control. The new terminal should have its own pet and keep its workers after the original owner exits.
- With six sessions in the hidden list, aim beside the third eye. Add a seventh before pressing. Repeat while going back to six. The reading must still open details and the eye must still change visibility. Check permanent and overlay scrollbars on a physical trackpad.
- Switch between two inspectors before a sample arrives. Look for the process age while the folder is pending. Simulate a denied lookup for the same process and check for **Folder unavailable**. A replacement PID must supply neither a stale name nor a warning.

- On a crowded menu bar, hide the panel and reopen the same app from Finder. Confirm that Show and Quit remain reachable even with no sessions.
- Check VoiceOver, labels at 85%, swaps at 175% near a display edge and Reduce Motion. Test Pearl Dark over a busy window at 45% and 70% opacity and with Reduce Transparency. Low opacity can reveal text behind the panel.
- Use `make app-cost` for ten quiet minutes each with the live panel visible, hidden and with no sessions. The target of less than 1% of one core remains unverified.

## Project and artwork

Agent Corner is an independent project unaffiliated with Anthropic or OpenAI. The ten plush color variants were generated with ChatGPT. The [project license](../LICENSE) covers the code, documentation and artwork, including Pearl and Meadow.
