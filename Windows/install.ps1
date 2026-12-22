# Builds Jump and installs it for the current user. Run from any folder with the .NET 10 SDK available.
param([switch]$NoStartup)
$ErrorActionPreference = 'Stop'
$dotnet = @("$HOME\.dotnet\dotnet.exe", (Get-Command dotnet -ErrorAction SilentlyContinue).Source) |
    Where-Object { $_ -and (Test-Path $_) -and ((& $_ --list-sdks) -match '^10\.') } | Select-Object -First 1
if (!$dotnet) { throw 'Install the .NET 10 SDK first.' }

$target = Join-Path $env:LOCALAPPDATA 'Programs\Jump'
$stage = Join-Path ([IO.Path]::GetTempPath()) "jump-build-$PID"
try {
    # Self-contained, so removing or upgrading .NET cannot break the launcher at sign-in.
    & $dotnet publish "$PSScriptRoot\App" -c Release -r win-x64 --self-contained true -p:DebugType=none -o $stage -v quiet -nologo
    if ($LASTEXITCODE) { throw 'Build failed. The installed version was not changed.' }

    $exe = Join-Path $target 'Jump.exe'
    Get-Process Jump -ErrorAction SilentlyContinue | Where-Object Path -eq $exe | ForEach-Object {
        $_ | Stop-Process -Force; $_.WaitForExit(5000) | Out-Null
    }
    New-Item -ItemType Directory -Force $target | Out-Null
    # Remove files from the last install only. Anything else in the folder is kept.
    $list = Join-Path $target 'installed-files.txt'
    if (Test-Path $list) {
        Get-Content $list | Where-Object { $_ -and $_ -notmatch '\.\.|:' } | ForEach-Object {
            Remove-Item -LiteralPath (Join-Path $target $_) -Force -ErrorAction SilentlyContinue
        }
    }
    Copy-Item "$stage\*" $target -Recurse -Force
    Get-ChildItem $stage -Recurse -File | ForEach-Object { $_.FullName.Substring($stage.Length + 1) } | Set-Content $list -Encoding UTF8

    if (!$NoStartup) {
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Startup')) 'Jump.lnk'))
        $link.TargetPath = $exe; $link.Arguments = '--background'; $link.WorkingDirectory = $target; $link.Save()
    }
    # Let Explorer start it, so closing the terminal or tool that ran this script cannot take Jump with it.
    $start = Join-Path ([IO.Path]::GetTempPath()) 'Start Jump.lnk'
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($start)
    $link.TargetPath = $exe; $link.Arguments = '--background'; $link.WorkingDirectory = $target; $link.Save()
    explorer.exe $start
    for ($i = 0; $i -lt 50 -and !(Get-Process Jump -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
    Remove-Item $start -ErrorAction SilentlyContinue
    if (!(Get-Process Jump -ErrorAction SilentlyContinue)) { throw 'Installed, but Jump did not start.' }
    "Installed Jump to $target. Press Win+Space to open it."
}
finally { if (Test-Path $stage) { Remove-Item $stage -Recurse -Force } }
