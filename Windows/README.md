# Jump for Windows

Requires Windows 11. Jump builds from source with the .NET 10 SDK.

## One-shot install with a coding agent

Copy this into Claude Code, Codex, Cursor, or any coding agent running on Windows (not inside WSL):

```text
Install Jump on this Windows 11 machine. Use winget to install Git (Git.Git) and the .NET 10 SDK (Microsoft.DotNet.SDK.10) if either is missing, then refresh PATH in the current shell. Clone https://github.com/narulaskaran/jump-launcher into ~/jump-launcher (or my preferred directory) and run `powershell -ExecutionPolicy Bypass -File Windows\install.ps1` from the clone. Confirm that Jump.exe is running from %LOCALAPPDATA%\Programs\Jump. Then tell me that Win+Space opens it, that it starts at sign-in, and whether PaletteBridge is running, since it conflicts with Jump.
```

## Manual build & install

Paste into PowerShell. Skip the `winget` lines for tools you already have.

```powershell
winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements
winget install --id Microsoft.DotNet.SDK.10 -e --accept-source-agreements --accept-package-agreements

# Pick up the new tools without reopening the terminal
$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')

git clone https://github.com/narulaskaran/jump-launcher.git "$HOME\jump-launcher"
powershell -ExecutionPolicy Bypass -File "$HOME\jump-launcher\Windows\install.ps1"
```

The script creates a standalone x64 build, installs it to `%LOCALAPPDATA%\Programs\Jump`,
starts it at sign-in and launches it. Add `-NoStartup` to skip sign-in.
To update, run `git pull` in the clone and run the script again.

For development run `dotnet run -c Release --project Windows/App`.

## Using Jump

Use `Jump.exe --background` at login. Launching it again toggles the existing panel.

While running, Jump handles Win+Space and primary taskbar Start clicks.
Tapping Win alone does nothing. Quit Jump to return these controls to Windows.
Do not run PaletteBridge alongside Jump. The original PowerToys shortcut stays available.

| Key | Action |
| --- | --- |
| Win+Space | Show or dismiss |
| Up / Down | Move selection |
| Tab | Open options for the selected row, such as a Caffeine duration, or accept completion |
| Right at end | Accept completion |
| Enter | Run selection or copy calculator result |
| Ctrl+Shift+Enter | Run selected app as administrator |
| Ctrl+K | Selected app actions |
| Ctrl+, | Settings and appearance |
| Esc | Go back or dismiss |

Try `notepad`, `1250*4`, `caffeine 30m`, `caffeine off`, `dark mode` or `light mode`.
Run as administrator is also in Ctrl+K. Windows asks for approval each time. Store
apps such as Calculator do not support it.
Type `restart`, `shut down`, `sign out`, `sleep` or `lock` to control the computer. The first
three ask for confirmation, and apps with unsaved work can still stop them.
On the Caffeine row press Tab to pick a duration or type one, such as `45m`, `1h 30m` or `1.5` for hours.
While Caffeine is on, a cup icon sits in the taskbar's notification area. Hover to
see when it ends, or click it to extend or turn it off. Windows 11 puts new icons
behind the **^** arrow. Drag the cup next to the clock once to keep it in view.
The application index refreshes in the background when Jump opens and the last
scan is over ten minutes old. Settings can refresh it immediately. Launch frequency and recency stay on this device.

Clipboard history starts off. Enable it in Settings and search with `clip` or
`clip search terms`. The latest 100 text or image copies are protected by
Windows DPAPI for up to 30 days. Unmarked sensitive data may be captured.
Disabling history deletes stored copies.

Use `scripts folder` to open `~/.config/jump/scripts`. Jump prompts before
launching a PowerShell script. An execution policy you or your administrator set is
respected. Without one, Jump allows local scripts for that run and still blocks unsigned downloads. Header comments can
include `# @jump.title Example`, `# @jump.subtitle Description` and
`# @jump.arg1 Label`. Commands time out after two minutes.

## Footprint

Jump targets less than 40 MB of private memory while closed. Keep it there:

- Render in software. A Direct3D device costs more than the whole launcher.
- List applications in the short-lived `Jump.exe --index` child so shell extensions
  never load into the resident process. Icons are read from its index only for visible rows.
- Keep input hooks on their own thread. Work there delays input for the whole desktop.
- Release rows and icons after the panel closes.

Errors, exits and runs that ended unexpectedly are recorded in `%LOCALAPPDATA%\Jump\jump.log`. Windows does not deliver
Win+Space to Jump while an app running as administrator has focus.

[Support matrix](../Conformance/SUPPORT.md) · [Build and test](../CONTRIBUTING.md)
