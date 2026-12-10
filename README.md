<h1 align="center">CSwap</h1>

<p align="center">
  Run several Claude desktop apps side by side on Windows, each signed in to a different account.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/platform-Windows%2011-0078D6" alt="Windows 11">
  <img src="https://img.shields.io/badge/PowerShell-5.1-5391FE?logo=powershell&logoColor=white" alt="PowerShell 5.1">
  <img src="https://img.shields.io/badge/dependencies-none-success" alt="No dependencies">
</p>

<p align="center">
  <img src="docs/screenshots/cswap-taskbar.png" alt="Three Claude taskbar buttons, each with its own coloured badge: Personal, Work and Client" width="720">
</p>

The Claude desktop app runs one copy at a time, signed in to one account, so switching between a personal and a work account means signing out and back in. CSwap gives each account its own window, taskbar button, tray icon and sign-in, all running at once. It is a single PowerShell script with no install and no admin rights.

## Installation

Requires Windows 11 and the standard (Microsoft Store / MSIX) Claude desktop app.

```powershell
git clone https://github.com/ImTheRealARB/CSwap.git $HOME\CSwap
Copy-Item $HOME\CSwap\profiles.example.json $HOME\CSwap\profiles.json
notepad $HOME\CSwap\profiles.json
```

List one entry per account. Exactly one is `default`: it keeps Claude's original data folder, the others get copies of it.

```json
{
  "profiles": [
    { "name": "Personal", "label": "P", "color": "#1C7ED6", "default": true  },
    { "name": "Work",     "label": "W", "color": "#C2255C", "default": false }
  ]
}
```

Quit Claude completely (tray icon, then Quit), then run setup:

```powershell
powershell -ExecutionPolicy Bypass -File $HOME\CSwap\cswap.ps1 -Setup
```

This adds a `Claude - <name>` shortcut per profile to your Desktop and Start menu. Open each one and sign in to the matching account. Keep the folder where it is; the shortcuts point at the script.

## Usage

| Command | What it does |
|---|---|
| `cswap.ps1 -Setup` | Creates or refreshes icons, profile folders and shortcuts. Never overwrites an existing profile. Rerun it after editing `profiles.json`. |
| `cswap.ps1 -Launch "<name>"` | Opens a profile. The shortcuts call this. |
| `cswap.ps1 -ImportLogins` | Copies CLI logins (GitHub CLI, npm, ...) that Claude Code saved inside Claude's app sandbox to your real `AppData`. Only adds missing files. |

Open the default profile from its CSwap shortcut rather than the normal Claude icon: the two share a data folder, so only one of them can run at a time.

### What each profile keeps separate

| Separate per profile | Shared by all profiles |
|---|---|
| Sign-in, plan and usage limits | Claude Code skills, plugins, `CLAUDE.md`, settings (`~\.claude`) |
| Session list and history for that account | Claude Code MCP servers (`~\.claude.json`) |
| Desktop MCP servers, extensions and connectors | Claude Code transcripts on disk (`~\.claude\projects`) |
| | Your project folders |

New profiles start as a copy of your current setup, so past sessions are still there after you sign in.

<details>
<summary><b>How it works</b></summary>

- **Instances.** Claude desktop is an Electron app, and Electron allows one running copy per data folder. CSwap starts each profile with its own `--user-data-dir`.
- **Taskbar.** Each profile's windows and shortcut share a custom AppUserModelID, so Windows gives every account its own button and generated badge icon.
- **App copy.** Windows draws a blank taskbar icon for a Store app with a custom ID, so profiles run from a private copy of the app, re-synced whenever Claude updates.
- **Tray.** A small background keeper re-applies each profile's tray icon and tooltip when Claude resets them.

</details>

<details>
<summary><b>Uninstall</b></summary>

Quit every profile, delete the shortcuts (Desktop and Start menu > CSwap), then delete `%USERPROFILE%\.cswap`. Your original Claude data folder is never touched.

</details>

> [!NOTE]
> Windows only. CSwap depends on how the Windows Store build of Claude is packaged (taskbar IDs, the app sandbox), and there is no Claude desktop app for Linux.

## FAQ

**Does this get around usage limits?** No. Every profile signs in to an account you already have, with its own plan and limits.

**Is this an official Anthropic tool?** No. CSwap is independent and not affiliated with or endorsed by Anthropic. "Claude" is a trademark of Anthropic. Icons are generated locally from your own Claude install; no Anthropic assets ship with this repo.

## Contributing

Issues and pull requests are welcome, especially reports from other Windows and Claude versions. Before opening a PR, run `-Setup` and launch at least two profiles to check that their taskbar and tray icons stay separate.

## License

[MIT](LICENSE)
