# Agent Corner

Monitor each session as a pet that grows with its RAM or CPU use. Codex is a cloud, and Claude Code is a crab. Click a pet to see its top processes.

Runs locally on your Mac. Monitoring is read-only and needs no special permissions.

**12.7 MB** download · **13.8 MB** app<br>
**65 MiB** median RAM · **1.4%** of one CPU core on average in a five-hour pre-release test

<p align="center">
  <img src="docs/agent-corner.gif" width="560" alt="Agent Corner demo showing a sleeping crab holding 2.4 GiB of RAM, a sparkle after activity slows, and a cloud using 230% CPU.">
</p>

<p align="center">
  <a href="https://github.com/cclorna512/corner/releases/download/v0.2/Agent-Corner-0.2.dmg"><strong>Download for Mac (.dmg)</strong></a> ·
  <a href="docs/guide.md">Guide</a> ·
  <a href="docs/guide.md#build-from-source">Build from source</a>
</p>

<p align="center">
  <a href="docs/coding-crew.png"><img src="docs/coding-crew.png" width="64%" alt="Agent Corner in light and dark modes. A sleeping pet can still use memory."></a>
  <a href="docs/how-to-read-the-corner.png"><img src="docs/how-to-read-the-corner.png" width="34%" alt="How to read the corner. Sparkles mean recently quiet. The three numbers show agent usage, total Mac usage and capacity."></a>
</p>

## Installation

**macOS 14 or later on Apple silicon.**

1. Download and open the [signed and notarized DMG](https://github.com/cclorna512/corner/releases/download/v0.2/Agent-Corner-0.2.dmg).
2. Quit any running copy of Agent Corner. Drag **Agent Corner** into **Applications** and choose **Replace** if prompted. Eject the disk image.
3. Open **Agent Corner** from Applications. Look for the cloud in the menu bar.

Start a Claude Code or Codex session to see your first pet.

## How sessions are detected

Agent Corner checks local processes running under your account. You can start a session in any project folder.

- **Terminal.** Each independent Claude Code or Codex session gets a pet. Agent Corner recognizes standard native, Homebrew and npm installs. In v0.2, a custom install can also work without a symlink if the running executable ends in `/bin/claude` or `/bin/codex`, such as `~/local/bin/claude`.
- **VS Code and ChatGPT.** Agent Corner recognizes the Claude Code extension in VS Code. For Codex, conversations on the same local server share a pet while the server has an open thread.
- **Orca and other launchers.** Outside a terminal, standalone Codex needs a recognized release and an open local thread. A temporary thread that leaves no local marker can be missed.

macOS reports the actual executable behind a link. Adding a folder to `PATH` alone won’t enable detection. A launcher that exits early can leave a session undetected, and an unrelated program at a matching terminal path can appear. See [how sessions are grouped](session-grouping.md).

<details>
<summary>Missing a pet? Create a symlink for a custom installation</summary>

Agent Corner checks `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin` for links at startup. In zsh, set `target` to the full path of the **native executable** named `claude` or `codex`. For example, `~/tools/claude` becomes accessible through `~/.local/bin/claude`. Avoid scripts, interpreters and shared launchers.

The link can change which program your shell runs. Skip this step if you need to keep using a managed launcher.

```zsh
(
  target="$HOME/tools/claude"
  agent="${target##*/}"
  link="$HOME/.local/bin/$agent"

  if [[ "$agent" != claude && "$agent" != codex ]]; then
    echo "Choose a binary named claude or codex."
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

**Quit and reopen Agent Corner.** It resolves symlinks at startup. If an update moves the executable, recreate the link. To undo, remove only the symlink you created in `~/.local/bin` and restart Agent Corner.

</details>

## License

[AGPL-3.0-only](LICENSE) covers the entire project, including the artwork.

## Disclaimer

Agent Corner is not affiliated with or endorsed by OpenAI or Anthropic.
