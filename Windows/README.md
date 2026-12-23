# Jump for Windows

Build with the .NET 10 SDK on Windows 11. `Windows/install.ps1` creates a standalone
x64 build, installs it to `%LOCALAPPDATA%\Programs\Jump`, starts it at sign-in and
launches it. Pass `-NoStartup` to skip sign-in. For development run
`dotnet run -c Release --project Windows/App`.
Use `Jump.exe --background` at login. Launching it again toggles the existing panel.

While running, Jump handles Win+Space and primary taskbar Start clicks.
Tapping Win alone does nothing. Quit Jump to return these controls to Windows.
Do not run PaletteBridge alongside Jump. The original PowerToys shortcut stays available.

| Key | Action |
| --- | --- |
| Win+Space | Show or dismiss |
| Up / Down | Move selection |
| Tab or Right at end | Accept completion |
| Enter | Run selection or copy calculator result |
| Ctrl+Shift+Enter | Run selected app as administrator |
| Ctrl+K | Selected app actions |
| Ctrl+, | Settings and appearance |
| Esc | Go back or dismiss |

Try `notepad`, `1250*4`, `caffeine 30m`, `caffeine off`, `dark mode` or `light mode`.
Run as administrator is also in Ctrl+K. Windows asks for approval each time. Store
apps such as Calculator do not support it.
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
