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

Agent Corner checks local processes under your Mac account. You can work in any project folder.

- **Terminal.** Each independent Claude Code or Codex session gets a pet. Standard installs and custom executables ending in `/bin/claude` or `/bin/codex` usually work without a symlink.
- **Claude Code in VS Code.** Each independent extension session gets a pet.
- **Codex in apps.** In ChatGPT, VS Code and other apps, conversations on the same recognized local server share a pet while a thread is open.

[Missing a pet?](docs/guide.md#missing-a-pet) · [Session grouping](session-grouping.md)

## License

[AGPL-3.0-only](LICENSE) covers the entire project, including the artwork.

## Disclaimer

Agent Corner is not affiliated with or endorsed by OpenAI or Anthropic.
