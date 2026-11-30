# Forge Croft installed launcher
$ErrorActionPreference = 'Stop'
$remaining = @($args)
if ($remaining.Count -gt 0 -and $remaining[0] -eq '--help') {
    Write-Output 'Forge Croft'
    Write-Output 'forge-croft [--wezterm] [DIRECTORY | --demo] | --version | doctor'
    exit 0
}
$doctor = $remaining.Count -gt 0 -and $remaining[0] -in @('doctor', '--doctor')
if ($doctor -and $remaining.Count -ne 1) {
    [Console]::Error.WriteLine('Usage: forge-croft doctor')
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
    $binary = (Get-Command wezterm.exe -ErrorAction SilentlyContinue).Source
    if (-not $binary) { $binary = Join-Path $env:ProgramFiles 'WezTerm\wezterm.exe' }
    if (Test-Path -LiteralPath $binary -PathType Leaf) { $binary }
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
            & $wezterm --config-file $settings.wezterm show-keys --lua | Out-Null
            if ($LASTEXITCODE -eq 0) { Write-Output '[OK]   WezTerm accepted the Windows profile.' }
            else {
                Write-Output '[FAIL] WezTerm could not load the Windows profile.'
                $failed = $true
            }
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
    & wsl.exe --distribution $settings.distribution --cd '~' --exec env @doctorEnv bash $settings.launcher doctor
    if ($LASTEXITCODE -ne 0) {
        Write-Output "[FAIL] WSL check failed in '$($settings.distribution)'. Check the selected distribution and installation."
        $failed = $true
    }
    if ($failed) { exit 1 }
    Write-Output '[OK]   Windows and WSL installation is ready.'
    exit 0
}

$openWezTerm = $remaining.Count -gt 0 -and $remaining[0] -eq '--wezterm'
if ($openWezTerm) { $remaining = @($remaining | Select-Object -Skip 1) }
if ($remaining.Count -gt 1) { throw 'Specify one project directory.' }

$project = (Get-Location).ProviderPath
$guestArgs = @()
if ($remaining.Count -gt 0) {
    $target = $remaining[0]
    switch -Wildcard ($target) {
        '--demo' { $guestArgs = @('--demo'); $project = '~'; break }
        '--version' { $guestArgs = @('--version'); $project = '~'; break }
        '--*' { throw "Unknown option: $target" }
        '/*' { $project = $target }
        default { $project = (Resolve-Path -LiteralPath $target).ProviderPath }
    }
}
$wslArgs = @('--distribution', $settings.distribution, '--cd', $project, '--exec', 'env')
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
