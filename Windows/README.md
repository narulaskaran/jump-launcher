# Jump for Windows

Build with the .NET 10 SDK on Windows 11. From the repository root run
`dotnet run -c Release --project Windows/App`. To create a standalone x64 build use
`dotnet publish Windows/App -c Release -r win-x64 --self-contained true`.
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
| Ctrl+K | Selected app actions |
| Ctrl+, | Settings and appearance |
| Esc | Go back or dismiss |

Try `notepad`, `1250*4`, `caffeine 30m`, `caffeine off`, `dark mode` or `light mode`.
Settings can refresh the application index. Launch frequency and recency stay on this device.

Clipboard history starts off. Enable it in Settings and search with `clip` or
`clip search terms`. The latest 100 text or image copies are protected by
Windows DPAPI for up to 30 days. Unmarked sensitive data may be captured.
Disabling history deletes stored copies.

Use `scripts folder` to open `~/.config/jump/scripts`. Jump prompts before
launching a PowerShell script under your execution policy. Header comments can
include `# @jump.title Example`, `# @jump.subtitle Description` and
`# @jump.arg1 Label`. Commands time out after two minutes.

[Support matrix](../Conformance/SUPPORT.md) · [Build and test](../CONTRIBUTING.md)
