<div align="center">

# CSwap

**Run several Claude desktop apps side by side on Windows, each signed in to a different account.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Windows%2011-0078D6)
![Built with](https://img.shields.io/badge/built%20with-PowerShell%205.1-5391FE)
![Dependencies](https://img.shields.io/badge/dependencies-none-success)

[Why](#why) · [Features](#features) · [Install](#install) · [Usage](#usage) · [What is separate](#what-each-profile-keeps-separate) · [How it works](#how-it-works) · [FAQ](#faq)

</div>


<p align="center">
  <img src="docs/screenshots/cswap-taskbar.png" alt="Three Claude taskbar buttons, each with its own coloured badge: Personal, Work and Client" width="720">
</p>

---

## Why

The Claude desktop app runs one copy at a time, signed in to one account. If you have a personal account and a work account (or several team seats), you have to sign out and back in every time you switch, and you lose sight of whatever the other account was doing.

CSwap gives each account its own profile: its own window, its own taskbar button with a coloured badge, its own tray icon and its own sign-in. All of them run at once. It is a single PowerShell script with no dependencies.

## Features

- **True side-by-side instances.** Each profile is an independent Claude desktop process with its own sign-in, settings and session list.
- **One taskbar button per account.** Every profile gets a generated icon (the Claude logo plus a coloured badge with a short label) and its own taskbar group, so windows of different accounts never stack together.
- **Tray icons that stay put.** A small background keeper re-applies each profile's tray icon and tooltip when Claude resets them.
- **History carried over.** New profiles start as a copy of your existing Claude data, so each account still sees its past sessions after you sign in.
- **Follows Claude updates.** Profiles run from a private copy of the app that is re-synced automatically when Claude updates.
- **Never touches your original data.** The default profile uses Claude's normal data folder as is; the others work on copies.
- **No install, no admin.** Standard Windows APIs, called from PowerShell 5.1, which ships with Windows.

## Requirements

| Requirement | Notes |
|---|---|
| Windows 11 | Shortcuts use the headless console host (`conhost --headless`), which Windows 10 lacks. |
| Claude desktop, MSIX build | The standard Windows install. CSwap finds it with `Get-AppxPackage -Name Claude`. |
| Windows PowerShell 5.1 | Built into Windows. |
| Disk space | Each extra profile starts as a copy of your Claude data folder (caches and logs excluded). |

## Install

1. **Get the files** and keep them in a permanent folder. The shortcuts point at the script, so do not move it later.

   ```powershell
   git clone https://github.com/ImTheRealARB/CSwap.git $HOME\CSwap
   ```

   Or download the ZIP from GitHub and extract it.

2. **List your profiles.** Copy the example and edit it.

   ```powershell
   Copy-Item $HOME\CSwap\profiles.example.json $HOME\CSwap\profiles.json
   notepad $HOME\CSwap\profiles.json
   ```

   ```json
   {
     "profiles": [
       { "name": "Personal", "label": "P", "color": "#1C7ED6", "default": true  },
       { "name": "Work",     "label": "W", "color": "#C2255C", "default": false }
     ]
   }
   ```

   | Field | What it does |
   |---|---|
   | `name` | Shown in shortcut names, tooltips and window groups. Used with `-Launch`. |
   | `label` | One or two characters drawn on the icon badge. |
   | `color` | Badge colour as `#RRGGBB`. Avoid orange so no profile looks like the stock Claude icon. |
   | `default` | Exactly one profile is `true`. It uses Claude's original data folder; the rest get copies. |

3. **Quit Claude** completely (tray icon, then Quit). The copy step needs the data folder to be idle.

4. **Run setup** (safe to run again later).

   ```powershell
   powershell -ExecutionPolicy Bypass -File $HOME\CSwap\cswap.ps1 -Setup
   ```

   Setup copies the app, draws the icons, creates the profile folders and adds shortcuts named `Claude - <name>` to your Desktop and to **Start menu > CSwap**.

5. **Open each profile** from its shortcut and sign in to the matching account. Pin the shortcuts to the taskbar if you like.

## Usage

| Command | What it does |
|---|---|
| `cswap.ps1 -Setup` | Creates or refreshes icons, profile folders and shortcuts. Never overwrites an existing profile folder. |
| `cswap.ps1 -Launch "<name>"` | Opens a profile (the shortcuts call this) and stays in the background as its keeper until the profile closes. |
| `cswap.ps1 -ImportLogins` | Copies tool logins and settings that Claude Code saved inside Claude's sandbox to your real AppData. Only adds missing files. |

**Adding a profile later:** add it to `profiles.json`, quit Claude, and run `-Setup` again.

**The default profile and the normal Claude app share one data folder,** so only one of them can run at a time. Open the default profile from its CSwap shortcut instead of the normal Claude icon. If the normal app is open, CSwap tells you to quit it first.

### Why `-ImportLogins` exists

Windows runs the MSIX build of Claude in a light sandbox. Anything Claude Code starts from inside it (GitHub CLI, npm, Playwright and so on) has its writes to `AppData` silently redirected into Claude's private folder. CSwap profiles run outside that sandbox, so those tools look logged out there. `-ImportLogins` copies the missing files across and writes a log to `%USERPROFILE%\.cswap\import-logins.log`. Run it again after you log in to a tool from the normal Claude app.

## What each profile keeps separate

This is the question most people ask first, so here is the exact split.

| Separate per profile | Shared by all profiles |
|---|---|
| Sign-in and account | Claude Code skills, plugins, `CLAUDE.md` and settings (`~\.claude`) |
| Session list and Claude Code history for that account | Claude Code MCP servers (`~\.claude.json`) |
| Desktop MCP servers (`claude_desktop_config.json`) | Conversation transcripts on disk (`~\.claude\projects`) |
| Desktop extensions and tool toggles | Your project folders |
| Connectors and usage limits (stored by Anthropic per account) | |

Anything in the left column starts as a copy of your current setup and then lives its own life. Anything in the right column is one set of files on disk, so a skill or MCP server you add appears in every profile at once.

## How it works

```mermaid
flowchart LR
    S[Shortcut: Claude - Work] --> L["cswap.ps1 -Launch Work"]
    L --> A["Private app copy<br/>%USERPROFILE%\.cswap\app"]
    A -->|--user-data-dir| D["Profile data<br/>.cswap\profiles\Work"]
    L --> K[Keeper loop, every 15 s]
    K --> T[Taskbar ID and icon]
    K --> R[Tray icon and tooltip]
```

- **Separate instances.** Claude desktop is an Electron app, and Electron allows one running copy per data folder. Starting it with `--user-data-dir=<folder>` gives each profile its own folder, so they can all run at once.
- **History.** Claude files the session lists of every account it has seen under one data folder, keyed by account ID. A copied folder therefore already contains each account's history; signing in picks the right one. Setup also rewrites "No folder" session paths in the copy so they point at the copy.
- **Taskbar.** Windows groups taskbar buttons by an AppUserModelID. CSwap gives each profile's windows their own ID and stamps the same ID on its shortcut, so the button shows that profile's icon.
- **App copy.** Windows draws a blank taskbar icon for an MSIX app whose windows carry a custom ID. Profiles therefore run from a plain copy of the app folder, mirrored from the installed package whenever its version changes.

## Project structure

```
CSwap/
├── cswap.ps1              # the whole tool: setup, launcher, keeper, login import
├── profiles.example.json  # template; copy to profiles.json (gitignored)
└── LICENSE
```

Data CSwap creates on your machine lives in `%USERPROFILE%\.cswap\` (app copy, profile folders, icons) plus the shortcuts.

## Uninstall

1. Quit every CSwap profile.
2. Delete the shortcuts from your Desktop and the **CSwap** folder in the Start menu.
3. Delete `%USERPROFILE%\.cswap`. This removes the extra profiles' data; your original Claude data folder is untouched.

## Limitations

- Windows only, and only the MSIX build of Claude desktop.
- It relies on how the current Claude app stores its data. A future Claude release could change that; the script stops with a clear error rather than guessing.
- Profile copies are one-time snapshots. Changes in one profile's left-column settings do not flow to the others.
- Tested on Windows 11 with Claude desktop 6.x and 18.x.

## FAQ

**Does this get around usage limits?**
No. Every profile signs in to an account you already have, and each account keeps its own plan and limits. CSwap only saves you from signing in and out.

**Is this an official Anthropic tool?**
No. CSwap is an independent project and is not affiliated with or endorsed by Anthropic. "Claude" is a trademark of Anthropic. The icons are generated locally from the logo in your own Claude install. The code ships no Anthropic artwork; the README screenshot only shows icons generated that way.

**Can I give each profile its own skills or Claude Code MCP servers?**
Not at the moment. Claude Code reads those from your user folder, which all profiles share. Desktop MCP servers and extensions are already per profile.

**What happens when Claude updates?**
The next time you launch a profile, CSwap re-copies the app. If a CSwap window is open at that moment, it keeps the old copy and warns you; close all profiles and launch again.

## Contributing

Issues and pull requests are welcome, especially reports from other Windows and Claude versions. Before opening a PR, run `-Setup` and launch at least two profiles to check that taskbar and tray icons still separate correctly.

## License

MIT. See [LICENSE](LICENSE).
