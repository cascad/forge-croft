#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._ -]*$')][string]$Distribution = 'Ubuntu',
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._/-]*$')][string]$Ref = 'forge',
    [string]$InstallPath = (Join-Path $env:LOCALAPPDATA 'forge-croft'),
    [string]$CommandDir = '',
    [string]$GuestPrefix = '',
    [string]$GuestCommandDir = '',
    [string]$GuestBinary = '',
    [switch]$Check,
    [switch]$Yes,
    [switch]$InstallSystemDependencies,
    [switch]$InstallWsl,
    [switch]$InstallWezTerm,
    [switch]$AddToPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Write-Host 'FORGE CROFT  /  Setup for Windows + WSL' -ForegroundColor Cyan
Write-Host "  Distribution  $Distribution"

$wsl = Get-Command wsl.exe -ErrorAction SilentlyContinue
if (-not $wsl) { throw 'Enable Windows Subsystem for Linux and rerun this installer.' }
$installed = @(& $wsl.Source --list --quiet 2>$null | ForEach-Object { ($_ -replace '\x00', '').Trim() })
if ($installed -notcontains $Distribution) {
    if ($InstallWsl -and -not $Check) {
        & $wsl.Source --install --distribution $Distribution --no-launch
        if ($LASTEXITCODE -ne 0) { throw "WSL installation exited with code $LASTEXITCODE." }
        Write-Host "Open '$Distribution' once to create the Linux user, then rerun Forge Croft Setup."
        return
    }
    throw "WSL distribution '$Distribution' is unavailable. Run .\install.ps1 -InstallWsl or wsl --install -d $Distribution."
}

$guestHome = (& $wsl.Source --distribution $Distribution --exec printenv HOME)
if ($LASTEXITCODE -ne 0 -or -not $guestHome) {
    throw "Open '$Distribution' once to finish Linux user setup, then retry."
}
$guestHome = "$guestHome".Trim()
if (-not $GuestPrefix) { $GuestPrefix = "$guestHome/.local/share/forge-croft" }
if (-not $GuestCommandDir) { $GuestCommandDir = "$guestHome/.local/bin" }
foreach ($guestPath in @($GuestPrefix, $GuestCommandDir)) {
    if (-not $guestPath.StartsWith('/') -or $guestPath -match '[\r\n"]') { throw "Expected an absolute WSL path: $guestPath" }
}

if (-not $CommandDir) { $CommandDir = Join-Path $InstallPath 'bin' }
$InstallPath = [IO.Path]::GetFullPath($InstallPath)
$CommandDir = [IO.Path]::GetFullPath($CommandDir)
$command = Join-Path $CommandDir 'forge-croft.cmd'
Write-Host "  Install (WSL) $GuestPrefix"
Write-Host "  Command       $command"
if (-not $Yes -and -not $Check) {
    Write-Host '  [1] Install / update   [2] Check only   [0] Exit'
    switch (Read-Host '  Select [1]') {
        { $_ -in @('', '1') } {}
        '2' { $Check = $true }
        '0' { return }
        default { throw 'Unknown selection.' }
    }
}

$wezterm = Get-Command wezterm.exe -ErrorAction SilentlyContinue
$programFilesWezTerm = Join-Path $env:ProgramFiles 'WezTerm\wezterm.exe'
if (-not $wezterm -and -not (Test-Path -LiteralPath $programFilesWezTerm -PathType Leaf)) {
    if ($InstallWezTerm -and -not $Check) {
        & winget.exe install --exact --id Wez.WezTerm
        if ($LASTEXITCODE -ne 0) { throw "WezTerm installation exited with code $LASTEXITCODE." }
    } else {
        Write-Host '  WezTerm       Optional. Rerun with -InstallWezTerm to install it.'
    }
}

$temporaryScript = $null
try {
    $checkout = $PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'forge\croft.sh'))
    if ($checkout) {
        $script = Join-Path $PSScriptRoot 'install.sh'
    } else {
        $temporaryScript = New-TemporaryFile
        $script = $temporaryScript.FullName
        $request = @{
            Uri = 'https://raw.githubusercontent.com/cascad/forge-croft/forge/install.sh'
            OutFile = $script
            UseBasicParsing = $true
        }
        Invoke-WebRequest @request
    }
    $linuxScript = (& $wsl.Source --distribution $Distribution --exec wslpath -a -u $script)
    if ($LASTEXITCODE -ne 0 -or -not $linuxScript) { throw 'Could not map the installer path into WSL.' }
    $options = @('--yes', '--prefix', $GuestPrefix, '--command-dir', $GuestCommandDir)
    if ($Check) { $options += '--check' }
    if ($InstallSystemDependencies) { $options += '--install-deps' }
    if ($GuestBinary) { $options += @('--binary', $GuestBinary) }
    if ($PSBoundParameters.ContainsKey('Ref')) { $options += @('--ref', $Ref) }

    $hostLauncher = Join-Path $CommandDir 'forge-croft.ps1'
    $hostSettings = Join-Path $CommandDir 'forge-croft.json'
    if (-not $Check) {
        foreach ($entry in @($command, $hostLauncher)) {
            if ((Test-Path -LiteralPath $entry) -and
                -not (Select-String -LiteralPath $entry -Quiet -SimpleMatch 'Forge Croft installed launcher')) {
                throw "A different command already exists at $entry. Choose another -CommandDir."
            }
        }
        if ((Test-Path -LiteralPath $hostSettings) -and -not (Test-Path -LiteralPath $hostLauncher)) {
            throw "A different file already exists at $hostSettings. Choose another -CommandDir."
        }
    }
    & $wsl.Source --distribution $Distribution --exec bash "$linuxScript" @options
    if ($LASTEXITCODE -ne 0) { throw "Forge Croft Setup in WSL exited with code $LASTEXITCODE." }
    if ($Check) { return }
    $release = (& $wsl.Source --distribution $Distribution --exec cat "$GuestPrefix/current")
    if ($LASTEXITCODE -ne 0 -or "$release" -notmatch '^forge\.[A-Za-z0-9]+$') { throw 'Invalid WSL installation.' }
    $guestAssets = (& $wsl.Source --distribution $Distribution --exec wslpath -w "$GuestPrefix/releases/$release/forge")
    if ($LASTEXITCODE -ne 0 -or -not $guestAssets) { throw 'Could not open the installed assets from Windows.' }
    $profile = Join-Path $InstallPath "terminal\$release"
    New-Item -ItemType Directory -Force -Path $profile, $CommandDir | Out-Null
    Copy-Item -LiteralPath (Join-Path $guestAssets 'wezterm.lua') -Destination $profile -Force
    Copy-Item -LiteralPath (Join-Path $guestAssets 'fonts') -Destination $profile -Recurse -Force
    Copy-Item -LiteralPath (Join-Path $guestAssets 'windows-launch.ps1') -Destination $hostLauncher -Force
    $settings = @{
        distribution = $Distribution
        launcher = "$GuestCommandDir/forge-croft"
        wezterm = (Join-Path $profile 'wezterm.lua')
        release = $release
    }
    $pendingSettings = Join-Path $CommandDir ('.forge-croft-' + [Guid]::NewGuid().ToString('N'))
    try {
        $settings | ConvertTo-Json | Set-Content -LiteralPath $pendingSettings -Encoding UTF8
        Move-Item -LiteralPath $pendingSettings -Destination $hostSettings -Force
    } finally {
        if (Test-Path -LiteralPath $pendingSettings) { Remove-Item -LiteralPath $pendingSettings }
    }
    @'
@echo off
rem Forge Croft installed launcher
setlocal DisableDelayedExpansion
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0forge-croft.ps1" %*
exit /b %errorlevel%
'@ | Set-Content -LiteralPath $command -Encoding Ascii

    if ($AddToPath) {
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        if (($userPath -split ';') -notcontains $CommandDir) {
            $updatedPath = (@($userPath, $CommandDir) | Where-Object { $_ }) -join ';'
            [Environment]::SetEnvironmentVariable('Path', $updatedPath, 'User')
        }
        if (($env:Path -split ';') -notcontains $CommandDir) { $env:Path += ";$CommandDir" }
    }
    Write-Host ""
    Write-Host "  Ready         & '$command' --demo"
    Write-Host "  WezTerm       & '$command' --wezterm --demo"
    Write-Host "  Doctor        & '$command' doctor"
} finally {
    if ($temporaryScript) { Remove-Item -LiteralPath $temporaryScript.FullName -Force }
}
