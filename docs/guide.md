# Agent Corner guide

[Install Agent Corner](../README.md#installation) · [Build from source](#build-from-source)

Look for the **cloud in the menu bar**. If you don’t see it, try hiding another icon to make room. There’s no Dock icon. To bring up the panel or menu, reopen Agent Corner in Finder.

Start a local Claude Code or Codex session. Your first pet can take about five seconds to appear.

## Use the panel

Select **RAM** or **CPU**. Larger pets use more. Click a pet to see its top processes, then press **Esc** to close.

| Action | How |
| --- | --- |
| Move | Drag the total. |
| Resize | Drag any corner. |
| Swap | Drag one pet onto another. |
| Hide | Right-click a pet and choose **Hide Pet**. |
| Restore | Open **+N**, right-click the session and choose **Show on Panel**. |

Click **−** to hide the panel. Choose **Show** from the menu bar cloud to bring it back. Right-click **−** for [themes](agent-corner.png), labels and pet limits.

## Missing a pet?

Give the first pet up to five seconds to appear. If you see **+N**, open it to check for hidden pets.

- **Terminal.** Agent Corner checks the running executable. A path like `~/local/bin/claude` usually works as is. Changing `PATH` alone won’t help. A launcher that exits early can hide a session, and an unrelated program at a matching path can appear.
- **Codex in apps.** Agent Corner needs to detect an open local thread. Temporary threads can leave no marker. Several conversations may [share a pet](../session-grouping.md).

<details>
<summary>Optional symlink for a custom terminal install</summary>

For a native executable outside a recognized location, such as `~/tools/claude`, a link in `~/.local/bin` can help. Skip this if you use a managed launcher. The link can change which command your shell runs.

In zsh, set `target` to the full path of the native `claude` or `codex` executable. Avoid scripts and shared launchers.

```zsh
(
  target="$HOME/tools/claude"
  agent="${target##*/}"
  link="$HOME/.local/bin/$agent"

  if [[ "$target" != /* || ( "$agent" != claude && "$agent" != codex ) ]]; then
    echo "Use the full path to a binary named claude or codex."
  elif [[ -e "$link" || -L "$link" ]]; then
    echo "Left existing $link untouched."
  elif [[ ! -f "$target" || ! -x "$target" || -L "$target" ||
          $(/usr/bin/file -b "$target") != Mach-O*executable* ]]; then
    echo "Choose the native $agent executable."
  else
    mkdir -p "$HOME/.local/bin" && /bin/ln -sv "$target" "$link"
  fi
)
```

Quit and reopen Agent Corner so it picks up the link. The example leaves existing links untouched. If an update moves the executable, remove only the link you created, then repeat with the new path.

</details>

## How to read the numbers

**Example readings for a Mac with 16 GiB of RAM and eight logical cores.** Your numbers will vary.

| View | Agents | Mac in use | Total |
| --- | --- | --- | --- |
| **RAM** | 1.9 GiB | 11.8 GiB | 16 GiB |
| **CPU** | 238% | 315.5% | 800% |

**Agents** includes hidden sessions and shared servers. **Total** is your Mac’s capacity. In CPU view, **100% means one logical core**, so 238% is about 2.4 cores.

Hover for details on partial (`*`), estimated (`≈`) or unavailable (`—`) readings.

### What your pet is doing

- **Hopping** means the session is working locally.
- [✨ Sparkles](recently-quiet.gif) mean local activity has gone quiet. The session may still be waiting for a reply.
- **Sleeping (zz)** means the session is quiet. It can still hold memory.

Sparkles and sleep reflect the work Agent Corner can see. A background job may still be running after its shell closes.

### Compare with Activity Monitor

In **RAM** view, click a pet. Match each process ID to a row in Activity Monitor, then compare the **Memory** values. The Mac total is an estimate and can differ from **Memory Used**.

## Scope and privacy

Agent Corner tracks local processes. Codex conversations in ChatGPT or VS Code can share one pet per server. If the same server starts another conversation, work still running from the previous one can appear on that pet.

Agent Corner reads local process data and session names. It never reads prompts or transcripts, sends data over the network or saves activity history.

[Session grouping](../session-grouping.md) · [Pet sizing](../sizing.md) · [Measurement limits](verification.md)

## Performance

With the panel visible for five hours, Agent Corner averaged **1.44% of one CPU core**. Median memory use after warm-up was **65 MiB**. A later one-hour test averaged 2.37% of one core. Both tests used pre-release builds on an eight-core Apple silicon Mac with 16 GiB of RAM.

## Build from source

Use macOS 14 or later with Swift 6, the macOS SDK, Clang and Make. From the project folder, run `make preview` to see live sessions or a demo if none are running.

Quit Preview before running `make run` for live sessions only. Use `make check` to test the build.
