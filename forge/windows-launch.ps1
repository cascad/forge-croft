# Forge Croft installed launcher
$ErrorActionPreference = 'Stop'
$remaining = @($args)
if ($remaining.Count -gt 0 -and $remaining[0] -eq '--help') {
    Write-Output 'Forge Croft'
    Write-Output 'forge-croft [--wezterm] [DIRECTORY | --demo] | --shell [DIRECTORY] | --version | doctor [DIRECTORY] | uninstall [--yes]'
    exit 0
}
$doctor = $remaining.Count -gt 0 -and $remaining[0] -in @('doctor', '--doctor')
if ($doctor -and $remaining.Count -gt 2) {
    [Console]::Error.WriteLine('Usage: forge-croft doctor [DIRECTORY]')
    exit 2
}
$settingsPath = Join-Path $PSScriptRoot 'forge-croft.json'
try {
    $settings = Get-Content -LiteralPath $settingsPath -Encoding UTF8 -Raw | ConvertFrom-Json
    foreach ($field in @('distribution', 'launcher', 'wezterm')) {
        if ($settings.$field -isnot [string] -or -not $settings.$field.Trim()) {
            throw "Missing or invalid $field in $settingsPath"
        }
    }
} catch {
    if (-not $doctor) { throw }
    Write-Output "[FAIL] Windows launcher settings $settingsPath. $($_.Exception.Message)"
    exit 1
}

function Find-WezTerm {
    $portable = Join-Path $settings.installPath 'wezterm'
    if (Test-Path -LiteralPath (Join-Path $portable 'forge-archive.sha256') -PathType Leaf) {
        $binary = Join-Path $portable 'wezterm.exe'
        if (Test-Path -LiteralPath $binary -PathType Leaf) { $binary }
        return
    }
    $binary = (Get-Command wezterm.exe -ErrorAction SilentlyContinue).Source
    if (-not $binary) { $binary = Join-Path $env:ProgramFiles 'WezTerm\wezterm.exe' }
    if (Test-Path -LiteralPath $binary -PathType Leaf) { $binary }
}

if ($remaining.Count -gt 0 -and $remaining[0] -eq 'uninstall') {
    if ($remaining.Count -gt 2 -or ($remaining.Count -eq 2 -and $remaining[1] -ne '--yes')) {
        throw 'Usage: forge-croft uninstall [--yes]'
    }
    if (-not $settings.installPath -or -not $settings.guestPrefix) { throw 'Update this installation with Setup first.' }
    $root = [IO.Path]::GetFullPath($settings.installPath)
    $terminal = Join-Path $root 'terminal'
    if ($settings.release -notmatch '^forge\.[A-Za-z0-9]+$' -or
        $settings.wezterm -ne (Join-Path $terminal "$($settings.release)\wezterm.lua")) { throw 'Invalid installed WezTerm location.' }
    $commands = @('forge-croft.cmd', 'forge-croft.ps1') | ForEach-Object { Join-Path $PSScriptRoot $_ }
    foreach ($file in $commands) {
        if ((Test-Path -LiteralPath $file) -and -not (Select-String -LiteralPath $file -Quiet -SimpleMatch 'Forge Croft installed launcher')) {
            throw "A different command exists at $file."
        }
    }
    $files = @($commands) + @($settingsPath)
    $directories = @()
    $portable = Join-Path $root 'wezterm'
    $mesa = Join-Path $portable 'mesa'
    foreach ($base in @($root, $terminal, $PSScriptRoot, $portable, $mesa)) {
        $entry = Get-Item -Force -LiteralPath $base -ErrorAction SilentlyContinue
        if ($entry -and ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unexpected reparse point: $base"
        }
    }
    if (Test-Path -LiteralPath (Join-Path $portable 'forge-archive.sha256') -PathType Leaf) {
        foreach ($name in 'wezterm.exe','wezterm-gui.exe','wezterm-mux-server.exe','strip-ansi-escapes.exe',
                 'libEGL.dll','libGLESv2.dll','OpenConsole.exe','conpty.dll','mesa\opengl32.dll','forge-archive.sha256') {
            $files += Join-Path $portable $name
        }
        $directories += @($mesa, $portable)
    }
    foreach ($dir in (Get-ChildItem -LiteralPath $terminal -Directory -ErrorAction SilentlyContinue)) {
        if ($dir.Name -notmatch '^forge\.[A-Za-z0-9]+$') { continue }
        $fonts = Join-Path $dir.FullName 'fonts'
        $fontDir = Get-Item -Force -LiteralPath $fonts -ErrorAction SilentlyContinue
        if (($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            ($fontDir -and ($fontDir.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw "Unexpected reparse point in $($dir.FullName)"
        }
        $files += @( (Join-Path $dir.FullName 'wezterm.lua'), (Join-Path $fonts 'codicon.ttf'), (Join-Path $fonts 'LICENSE-codicon.txt') )
        $directories += @($fonts, $dir.FullName)
    }
    Write-Host "Remove Forge Croft from $root and $($settings.distribution):$($settings.guestPrefix), including settings, demo and state."
    if ($remaining.Count -eq 1 -and (Read-Host 'Remove this installation? [y/N]') -ne 'y') { exit 0 }
    $wslArgs = @('--distribution', $settings.distribution, '--cd', '~', '--exec')
    $guestSetup = "$($settings.guestPrefix)/forge-setup.sh"
    & wsl.exe @wslArgs test -f $guestSetup
    if ($LASTEXITCODE -eq 0) {
        $guestBin = $settings.launcher.Substring(0, $settings.launcher.LastIndexOf('/'))
        & wsl.exe @wslArgs bash $guestSetup --uninstall --yes --prefix $settings.guestPrefix --command-dir $guestBin
        if ($LASTEXITCODE -ne 0) { throw 'WSL removal failed.' }
    } else {
        & wsl.exe @wslArgs test ! -e $settings.guestPrefix/current
        if ($LASTEXITCODE -ne 0) { throw 'Repair the WSL installation before removing it.' }
    }
    if ($settings.addedToPath) {
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $kept = @($userPath -split ';' | Where-Object { $_ -ne $PSScriptRoot })
        [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
    }
    foreach ($file in $files) {
        if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -Force -LiteralPath $file }
    }
    $directories += $terminal
    if ($PSScriptRoot -eq (Join-Path $root 'bin')) { $directories += $PSScriptRoot }
    foreach ($dir in @($directories) + @($root)) {
        if ([IO.Directory]::Exists($dir) -and -not [IO.Directory]::GetFileSystemEntries($dir).Length) {
            [IO.Directory]::Delete($dir)
        }
    }
    Write-Output 'Forge Croft removed from Windows and WSL.'
    exit 0
}

if ($doctor) {
    Write-Output 'Forge Croft Doctor (Windows + WSL)'
    Write-Output "[OK]   Windows launcher settings $settingsPath"
    $failed = $false
    $hostFont = Join-Path (Split-Path -Parent $settings.wezterm) 'fonts\codicon.ttf'
    if (-not (Test-Path -LiteralPath $settings.wezterm -PathType Leaf) -or
        -not (Test-Path -LiteralPath $hostFont -PathType Leaf)) {
        Write-Output "[FAIL] Windows WezTerm profile or font missing at $($settings.wezterm). Rerun Windows Setup."
        $failed = $true
    } else {
        $wezterm = Find-WezTerm
        if ($wezterm) {
            $directory = Split-Path -Parent $wezterm
            $badHost = $false
            foreach ($name in 'OpenConsole.exe','conpty.dll') {
                $component = Get-Item -LiteralPath (Join-Path $directory $name) -ErrorAction SilentlyContinue
                if (-not $component -or $component.VersionInfo.ProductVersion -notmatch '^(\d+\.\d+\.\d+)' -or
                    [version]$Matches[1] -lt [version]'1.22.250204002') { $badHost = $true }
            }
            if ($badHost -and (Test-Path -LiteralPath (Join-Path $directory 'forge-archive.sha256'))) {
                Write-Output '[FAIL] Portable WezTerm needs a working ConPTY pair. Rerun Windows Setup.'
                $failed = $true
            } elseif ($badHost) {
                Write-Output "[WARN] Legacy ConPTY can shift editor rows. Rerun Windows Setup: $wezterm"
            } else {
                Write-Output "[OK]   WezTerm $wezterm (ConPTY $($component.VersionInfo.ProductVersion))"
            }
            if (-not $failed) {
                & $wezterm --config-file $settings.wezterm show-keys --lua | Out-Null
                if ($LASTEXITCODE -eq 0) { Write-Output '[OK]   WezTerm accepted the Windows profile.' }
                else {
                    Write-Output '[FAIL] WezTerm could not load the Windows profile.'
                    $failed = $true
                }
            }
        } elseif (Test-Path -LiteralPath (Join-Path $settings.installPath 'wezterm\forge-archive.sha256')) {
            Write-Output '[FAIL] Portable WezTerm missing. Rerun Windows Setup.'
            $failed = $true
        } else {
            Write-Output '[WARN] WezTerm was not found. The current terminal can run Croft.'
        }
    }
    if (-not (Get-Command forge-croft.cmd -ErrorAction SilentlyContinue)) {
        Write-Output '[WARN] forge-croft.cmd is outside Windows PATH. The full launcher path still works.'
    }
    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
        Write-Output '[FAIL] wsl.exe was not found.'
        exit 1
    }
    $doctorEnv = @('FORGE_CROFT_WINDOWS_HOST=1')
    if ($settings.release) { $doctorEnv += "FORGE_CROFT_RELEASE=$($settings.release)" }
    $project = (Get-Location).ProviderPath
    if ($remaining.Count -eq 2) {
        $project = $remaining[1]
        if (-not $project.StartsWith('/')) { $project = (Resolve-Path -LiteralPath $project).ProviderPath }
    }
    & wsl.exe --distribution $settings.distribution --cd $project --exec env @doctorEnv bash $settings.launcher doctor
    if ($LASTEXITCODE -ne 0) {
        Write-Output "[FAIL] WSL check failed in '$($settings.distribution)'. Check the selected distribution and installation."
        $failed = $true
    }
    if ($failed) { exit 1 }
    Write-Output '[OK]   Windows and WSL installation is ready.'
    exit 0
}

$openWezTerm = $remaining.Count -gt 0 -and $remaining[0] -eq '--wezterm'
$openShell = $remaining.Count -gt 0 -and $remaining[0] -eq '--shell'
if ($openWezTerm -or $openShell) { $remaining = @($remaining | Select-Object -Skip 1) }
if ($remaining.Count -gt 1) { throw 'Specify one project directory.' }

$project = (Get-Location).ProviderPath
$guestArgs = @()
if ($remaining.Count -gt 0) {
    $target = $remaining[0]
    if ($openShell -and $target -like '--*') { throw 'Usage: forge-croft --shell [DIRECTORY]' }
    switch -Wildcard ($target) {
        '--demo' { $guestArgs = @('--demo'); $project = '~'; break }
        '--version' { $guestArgs = @('--version'); $project = '~'; break }
        '--*' { throw "Unknown option: $target" }
        '/*' { $project = $target }
        default { $project = (Resolve-Path -LiteralPath $target).ProviderPath }
    }
}
$wslArgs = @('--distribution', $settings.distribution, '--cd', $project)
if ($openShell) {
    $wezterm = Find-WezTerm
    if (-not $wezterm) { throw 'Install WezTerm to start a Forge shell.' }
    & $wezterm --config-file $settings.wezterm start --always-new-process -- wsl.exe @wslArgs
    exit $LASTEXITCODE
}
$wslArgs += @('--exec', 'env')
if ($settings.release) { $wslArgs += "FORGE_CROFT_RELEASE=$($settings.release)" }
if ($openWezTerm) {
    $wezterm = Find-WezTerm
    if (-not $wezterm) {
        throw 'Install WezTerm or launch without --wezterm.'
    }
    $wslArgs += @('TERM_PROGRAM=WezTerm', 'TERM=xterm-256color', 'COLORTERM=truecolor',
                  'bash', $settings.launcher)
    & $wezterm --config-file $settings.wezterm start --always-new-process -- wsl.exe @wslArgs @guestArgs
} else {
    $wslArgs += @('bash', $settings.launcher)
    & wsl.exe @wslArgs @guestArgs
}
exit $LASTEXITCODE
