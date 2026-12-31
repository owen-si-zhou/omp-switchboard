# OMP Switchboard

A macOS menu-bar app + omp extension that lists **all terminal windows** (Ghostty / iTerm2 / Terminal.app, plus any terminal that runs an omp session). Press **⌘⇧Space** to open a Spotlight-style switcher panel; click an entry to focus that terminal window.

[中文](README.md)

## Components

| Path | Purpose |
|---|---|
| `extension/switchboard.ts` | omp extension: on `session_start` / `session_switch` / `session_shutdown`, writes session metadata (sessionId, pid, tty, cwd, sessionFile, title) to `~/.omp/switchboard/registry/<sessionId>.json` |
| `app/main.m` | Objective-C / AppKit menu-bar app: multi-terminal enumeration + search panel + focus |
| `app/Info.plist` | App bundle config (`LSUIElement` hides the Dock icon, `NSAppleEventsUsageDescription` declares the automation permission) |
| `build.sh` | Build the `.app` and ad-hoc sign it |
| `install.sh` | Install the extension to `~/.omp/agent/extensions/` and the app to `~/Applications/` |

## Install

```sh
./build.sh
./install.sh
open -g ~/Applications/OmpSwitchboard.app
```

On the first menu click or hotkey switch, macOS asks once to allow OMP Switchboard to control Ghostty / iTerm / Terminal — click Allow.

## Usage

- **⌘⇧Space**: open / close the switcher panel (Spotlight-style: search field on top, terminal list below)
- Type to filter live (matches title, path and terminal name; space-separated tokens)
- `↑`/`↓` to move, `Enter` or click to focus, `Esc` to close
- The menu-bar icon lists the same terminals plus "Open Switcher", "Refresh", "Quit"

## Supported terminals

| Terminal | Enumeration | Focus | Notes |
|---|---|---|---|
| **Ghostty** | AppleScript `windows/tabs/terminals` | `activate` + `focus terminal id` | First-class; precise terminal id |
| **iTerm2** | AppleScript `windows/tabs/sessions` | `activate` + `select session` | Focus by session id |
| **Terminal.app** | AppleScript `windows/tabs` (`tty` on tab) | `activate` + `selected tab` + `frontmost` | Match tab by tty |
| **Other terminals** (Warp / Alacritty / Kitty / WezTerm …) | Resolve owning app by walking the process tree from the tty recorded in the omp registry | Activate app, then raise the matching window via Accessibility | Requires the omp extension; first use needs Accessibility permission |

## How it works

```mermaid
flowchart LR
    E["omp extension<br/>session_start/switch/shutdown"] -->|writes JSON| R["~/.omp/switchboard/registry/"]
    R --> A["Menu-bar app"]
    G["Ghostty / iTerm2 / Terminal AppleScript"] -->|queried once when panel opens| A
    P["Process tree tty → owning app<br/>ps / NSRunningApplication"] -->|fallback| A
    A -->|click entry| F["AppleScript focus for known apps<br/>AX raise window otherwise"]
```

- No polling: terminal list is queried once when the panel/menu opens, joined with the registry
- Title precedence: omp session jsonl header `title` → terminal title → last cwd segment
- Registry matching precedence: pid → tty → ended entry on same tty (title memory)
- Known terminal apps use native focus APIs; unknown ones fall back to Accessibility

## Requirements

- macOS 13+
- [Ghostty](https://ghostty.org) / iTerm2 / Terminal.app (any combination, or any terminal running omp)
- [omp](https://github.com/can1357/oh-my-pi) (interactive sessions auto-load `~/.omp/agent/extensions/*.ts`)

## Limitations

- macOS only
- Generic (non-Ghostty/iTerm2/Terminal) focus depends on Accessibility permission
- The registry is written only by interactive omp sessions (`-p` without a controlling tty is skipped)
- Focuses existing terminals only; does not open new windows or resume closed sessions

## License

MIT
