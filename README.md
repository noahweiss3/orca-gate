<div align="center">

<a href="https://github.com/noahweiss3/orca-gate/releases/latest">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/hero-dark.gif">
    <img alt="Permission requests from Claude, Codex and Cursor appear as cards in the corner of the screen. Shortcuts allow one, deny one, dock the cards to the side, bring them back and clear them all." src=".github/assets/hero-light.gif" width="800">
  </picture>
</a>

<sub>▶ Click to download. This is the real panel, showing sample requests.</sub>

# Orca Gate

**Answer your coding agents' permission requests from anywhere on your Mac, without switching windows.**

[![Latest release](https://img.shields.io/github/v/release/noahweiss3/orca-gate)](https://github.com/noahweiss3/orca-gate/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)

</div>

Orca Gate is a menu bar app for people who run several agents at once in [Orca](https://github.com/stablyai/orca). When one needs permission, a card appears in the corner of your screen. Press <kbd>⌥</kbd><kbd>↩</kbd> to allow it or <kbd>⌥</kbd><kbd>⌫</kbd> to deny it, and keep typing where you were. The panel never takes keyboard focus when it appears.

Orca Gate is an independent project and isn't affiliated with Orca.

## Quickstart

You need Orca in `/Applications`. Download the latest zip from [Releases](https://github.com/noahweiss3/orca-gate/releases/latest) and drag **Orca Gate.app** to `~/Applications` (since it isn't notarized by Apple, right-click → **Open** the first time, or run `xattr -dr com.apple.quarantine ~/Applications/Orca\ Gate.app`). Or build from source with Xcode 26 or later:

```sh
git clone https://github.com/noahweiss3/orca-gate.git && cd orca-gate
./scripts/build-app.sh
open ~/Applications/Orca\ Gate.app
```

Then choose **Install hooks** from the shield icon in the menu bar. Start new agent sessions afterwards so they pick up the hooks.

**Using Codex?** It asks you to review the new hook the next time it starts. Orca Gate gets no Codex requests until you trust it there.

**Just looking?** This shows sample cards you can try the shortcuts on. It doesn't install hooks or connect to your agents:

```sh
~/Applications/Orca\ Gate.app/Contents/MacOS/OrcaGate --demo-panel
```

## Shortcuts

Orca Gate only claims these keys while cards are waiting. While docked, it claims only <kbd>⌥</kbd><kbd>←</kbd>, so you can't approve something you can't see.

| Keys | On a permission request | On a question |
|---|---|---|
| <kbd>⌥</kbd><kbd>↩</kbd> | Allow | Go to the thread |
| <kbd>⌥</kbd><kbd>⌫</kbd> | Deny | Dismiss |
| <kbd>⌥</kbd><kbd>O</kbd> | Go to the thread | Go to the thread |
| <kbd>⌥</kbd><kbd>↓</kbd> / <kbd>⌥</kbd><kbd>↑</kbd> | Show or hide details | Show or hide details |
| <kbd>⌥</kbd><kbd>⇥</kbd> | Next card | Next card |

While a request's details are open, <kbd>Esc</kbd> also denies it.

| Keys | On the whole stack |
|---|---|
| <kbd>⌥</kbd><kbd>→</kbd> / <kbd>⌥</kbd><kbd>←</kbd> | Dock to a small tab at the screen edge, or bring the cards back |
| <kbd>⌥</kbd><kbd>⇧</kbd><kbd>⌫</kbd> | Clear every card without allowing or denying anything |

## What works with what

| Agent | How requests reach Orca Gate | Status |
|---|---|---|
| Claude Code | Permission hook | Tested in Orca terminals and chats |
| Codex | Permission hook | Tested in Orca terminals |
| Cursor, Antigravity, Grok, Droid | Reads the prompt on the Orca terminal's screen | Experimental, not yet tested on live prompts |

Questions from any agent Orca reports as waiting also appear as cards. For Orca chats, expand the card (<kbd>⌥</kbd><kbd>↓</kbd>) to read the latest messages and reply inline right from the card without switching windows.

When an Orca chat with no Orca Gate hook (such as Cursor) asks permission, the card shows the full command. You still allow or reject it in Orca, which only lets its own desktop and mobile apps answer, so the card has no Allow or Deny. It stays up until you have answered.

**Jumping to a thread (<kbd>⌥</kbd><kbd>O</kbd>):** For terminal agents, Orca Gate switches straight to that terminal tab. For Orca chats, Orca's CLI doesn't yet have a command to focus a specific chat tab; by default, **Open chat threads in a new window** (under **Settings**) opens the agent's worktree in a new Orca window, including for paired remote hosts. Turn it off for best-effort local worktree activation. Orca's CLI can't open folder workspaces, so for those it only brings Orca to the front.

## No cards showing up?

<details>
<summary><b>The agent runs without asking</b></summary>

Orca answers for chats in bypass mode, so Orca Gate shows no permission cards for them. Start the agent with approvals turned on.

</details>

<details>
<summary><b>Codex requests never appear</b></summary>

- Codex runs the hook only after you trust it. Restart Codex and choose **Review hooks**.
- If `~/.codex/config.toml` has `approvals_reviewer = "auto_review"`, another model reviews requests instead of you. Set it to `"user"` to get cards.

</details>

<details>
<summary><b>The agent isn't running in Orca</b></summary>

Orca Gate shows a request only when it can match it to an agent waiting in Orca. It hands back anything else within about 6 seconds, so scripts and headless runs aren't left waiting for you.

</details>

## How it works

```mermaid
flowchart LR
    A[Claude Code or Codex] -->|permission hook| S[Local server<br/>127.0.0.1]
    T[Other agents in<br/>Orca terminals] -->|screen text| P[Orca poller]
    O[Orca CLI] -->|which agents are waiting| P
    S --> Q[Queue]
    P --> Q
    Q --> C[Card in the corner]
    C -->|allow or deny| A
    C -->|types the answer| T
```

Orca Gate holds a hook request open until you answer, then sends your decision back to the agent. Closing a card with **X** or **Clear all** decides nothing: the agent goes back to its own prompt.

<details>
<summary><b>Privacy and security</b></summary>

- The server listens only on `127.0.0.1`, and each hook request must carry a random token created on your Mac.
- Orca Gate has no analytics and makes no internet connections itself. It uses Orca's command line tool, which can contact Orca servers you have paired.
- **Install hooks** edits `~/.claude/settings.json` and `~/.codex/hooks.json`. It keeps your other hooks and saves a backup next to each file, ending in `.orca-gate-backup`.
- Both files then contain the token. If you keep them in a git repo, leave it out of your commits.
- The commands agents ask to run are written to `~/Library/Logs/OrcaGate.log`. The log is trimmed once it passes 1 MB.
- So dismissed cards stay dismissed after a restart, the app saves their chat IDs and a hash of each message, not the text.

</details>

<details>
<summary><b>Settings</b></summary>

Both are under **Settings** in the menu bar menu.

| Setting | Options |
|---|---|
| When a new request arrives | Stay docked (default) or expand the panel. Applies only while docked. |
| Dock tab style | Slim pill, edge bump, glass tile (default) or agent strip |
| Open chat threads in a new window | On (default) opens the chat's worktree in a new Orca window (works for remote hosts too). Off uses best-effort local worktree activation. |

**Pause for 15 min**, in the same menu, sends requests straight to the agents' own prompts.

</details>

<details>
<summary><b>Uninstall</b></summary>

Choose **Uninstall hooks** from the menu, quit Orca Gate, then delete `~/Applications/Orca Gate.app`.

</details>

## Development

```sh
swift test                  # run the tests
./scripts/record-hero.sh    # rebuild the animation above (needs ffmpeg)
```

`Sources/GateCore` holds the logic and is covered by the tests. `Sources/OrcaGate` is the app itself.

## License

[MIT](LICENSE)
