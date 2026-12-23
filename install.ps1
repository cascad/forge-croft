#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._ -]*$')][string]$Distribution = 'Ubuntu',
    [ValidatePattern('^forge-v[0-9][A-Za-z0-9._-]*$')][string]$Ref,
    [string]$InstallPath = (Join-Path $env:LOCALAPPDATA 'forge-croft'),
    [string]$CommandDir = '',
    [string]$GuestPrefix = '',
    [string]$GuestCommandDir = '',
    [string]$GuestBinary = '',
    [switch]$Check,
    [switch]$Uninstall,
    [switch]$Yes,
    [switch]$InstallSystemDependencies,
    [switch]$InstallWsl,
    [switch]$InstallWezTerm,
    [switch]$WezTermOnly,
    [switch]$SkipWezTerm,
    [switch]$AddToPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (($InstallWezTerm -or $WezTermOnly) -and $SkipWezTerm) { throw 'Choose either WezTerm setup or -SkipWezTerm.' }
if ($WezTermOnly -and $Uninstall) { throw 'Choose either -WezTermOnly or -Uninstall.' }

function Test-ForgeTerminal([string]$Directory) {
    # Minimum pair verified with the WSL grid test. The 2024 stable
    # package has an older, unversioned pair which miscounts VS15.
    foreach ($name in 'wezterm.exe', 'wezterm-gui.exe', 'wezterm-mux-server.exe', 'conpty.dll', 'OpenConsole.exe') {
        $file = Get-Item -LiteralPath (Join-Path $Directory $name) -ErrorAction SilentlyContinue
        if (-not $file -or $file.PSIsContainer) { return $false }
        if ($name -in @('conpty.dll', 'OpenConsole.exe')) {
            if ($file.VersionInfo.ProductVersion -notmatch '^(\d+\.\d+\.\d+)' -or
                [version]$Matches[1] -lt [version]'1.22.250204002') { return $false }
        }
    }
    return $true
}

function Install-ForgeTerminal([string]$Root) {
    $ProgressPreference = 'SilentlyContinue'
    $target = Join-Path $Root 'wezterm'
    $receipt = Join-Path $target 'forge-archive.sha256'
    if ((Test-Path -LiteralPath $target) -and
        (-not (Test-Path -LiteralPath $receipt -PathType Leaf) -or
         ((Get-Item -LiteralPath $target -Force).Attributes -band [IO.FileAttributes]::ReparsePoint))) {
        throw "Refusing to overwrite an unmanaged directory: $target"
    }
    $files = @('wezterm.exe','wezterm-gui.exe','wezterm-mux-server.exe','strip-ansi-escapes.exe',
               'libEGL.dll','libGLESv2.dll','OpenConsole.exe','conpty.dll','mesa/opengl32.dll')
    $url = 'https://github.com/wezterm/wezterm/releases/download/nightly/WezTerm-windows-nightly.zip'
    $stage = Join-Path $Root ('.wezterm-' + [guid]::NewGuid().ToString('N'))
    $payload = Join-Path $stage 'payload'
    New-Item -ItemType Directory -Path $payload -Force | Out-Null
    try {
        $sum = Join-Path $stage 'checksum'
        Invoke-WebRequest -Uri "$url.sha256" -UseBasicParsing -OutFile $sum
        if ((Get-Content -LiteralPath $sum -Raw) -notmatch '^([a-fA-F0-9]{64})(?:\s|$)') { throw 'Invalid WezTerm checksum.' }
        $digest = $Matches[1]
        if ((Test-ForgeTerminal $target) -and (Get-Content -LiteralPath $receipt -Raw).Trim() -eq $digest) {
            Write-Host '  WezTerm       Portable build is already current.'
            return
        }
        $archive = Join-Path $stage 'wezterm.zip'
        Invoke-WebRequest -Uri $url -UseBasicParsing -OutFile $archive
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $digest) {
            throw 'WezTerm SHA256 mismatch. Existing installation unchanged. Retry after the nightly release completes.'
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($archive)
        try {
            foreach ($entry in $zip.Entries) {
                if ($entry.FullName.Replace('\','/') -notmatch '^WezTerm-windows-[\w.-]+/((?:mesa/)?[\w.-]+\.(?:dll|exe))$') { continue }
                if ($Matches[1] -notin $files) { continue }
                $file = Join-Path $payload $Matches[1]
                New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force | Out-Null
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $file)
            }
        } finally { $zip.Dispose() }
        if (-not (Test-ForgeTerminal $payload)) { throw 'WezTerm archive is incomplete or contains an old ConPTY.' }
        & (Join-Path $payload 'wezterm.exe') -V
        if ($LASTEXITCODE -ne 0) { throw 'WezTerm failed its launch check.' }
        Set-Content -LiteralPath (Join-Path $payload 'forge-archive.sha256') -Value $digest -Encoding Ascii
        $old = Join-Path $stage 'old'
        if (Test-Path -LiteralPath $target) {
            # Only replace files created by Setup. Never follow links or discard
            # a user's portable configuration during an update.
            foreach ($folder in @($target, (Join-Path $target 'mesa'))) {
                if (-not (Test-Path -LiteralPath $folder)) { continue }
                foreach ($entry in Get-ChildItem -LiteralPath $folder -Force) {
                    $relative = $entry.FullName.Substring($target.Length + 1).Replace('\','/')
                    if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                        ($entry.PSIsContainer -and $relative -ne 'mesa') -or
                        (-not $entry.PSIsContainer -and $relative -notin $files -and $relative -ne 'forge-archive.sha256')) {
                        throw "Unmanaged file in the portable WezTerm directory: $($entry.FullName)"
                    }
                }
            }
            [IO.Directory]::Move($target, $old)
        }
        try { [IO.Directory]::Move($payload, $target) }
        catch {
            if (Test-Path -LiteralPath $old) { [IO.Directory]::Move($old, $target) }
            throw
        }
    } finally {
        $entry = Get-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
        if ($entry -and $entry.FullName -eq $stage -and $entry.Parent.FullName -eq $Root.TrimEnd('\') -and
            -not ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
            ((Test-Path -LiteralPath $target) -or -not (Test-Path -LiteralPath (Join-Path $stage 'old')))) {
            Remove-Item -LiteralPath $entry.FullName -Recurse -Force
        }
    }
}

Write-Host 'FORGE CROFT  /  Setup for Windows + WSL' -ForegroundColor Cyan
if ($WezTermOnly) {
    $InstallPath = [IO.Path]::GetFullPath($InstallPath)
    Write-Host "  WezTerm       Portable Nightly in $InstallPath\wezterm"
    if (-not $Check) { Install-ForgeTerminal $InstallPath }
    return
}
Write-Host "  Distribution  $Distribution"

if ($Uninstall) {
    if ($Check) { throw 'Choose either -Check or -Uninstall.' }
    if (-not $CommandDir) { $CommandDir = Join-Path $InstallPath 'bin' }
    $hostScript = Join-Path $CommandDir 'forge-croft.ps1'
    if (-not (Test-Path -LiteralPath $hostScript -PathType Leaf)) {
        if (Test-Path -LiteralPath $InstallPath) { throw "Missing Forge launcher. Rerun Setup to repair $InstallPath." }
        Write-Host 'Forge Croft is already removed.'
        return
    }
    if (-not (Select-String -LiteralPath $hostScript -Quiet -SimpleMatch '# Forge Croft installed launcher')) {
        throw "Unrecognized launcher: $hostScript"
    }
    $removeArgs = @('uninstall')
    if ($Yes) { $removeArgs += '--yes' }
    & $hostScript @removeArgs
    if ($LASTEXITCODE -ne 0) { throw 'Forge Croft removal failed.' }
    return
}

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

$privateTerminal = Join-Path $InstallPath 'wezterm'
$wezterm = Get-Command wezterm.exe -ErrorAction SilentlyContinue
$systemTerminal = if ($wezterm) { Split-Path -Parent $wezterm.Source } else { Join-Path $env:ProgramFiles 'WezTerm' }
$managed = Test-Path -LiteralPath (Join-Path $privateTerminal 'forge-archive.sha256') -PathType Leaf
$usePortable = $managed -or $InstallWezTerm -or (-not $SkipWezTerm -and -not (Test-ForgeTerminal $systemTerminal))
$hasWezTerm = $usePortable -or (Test-Path -LiteralPath (Join-Path $systemTerminal 'wezterm.exe') -PathType Leaf)
if ($SkipWezTerm) {
    Write-Host '  WezTerm       Installation skipped'
} elseif ($managed -and -not $InstallWezTerm -and (Test-ForgeTerminal $privateTerminal)) {
    Write-Host "  WezTerm       Reuse $privateTerminal"
} elseif ($usePortable) {
    Write-Host "  WezTerm       Portable Nightly with updated ConPTY in $privateTerminal"
} else {
    Write-Host "  WezTerm       Reuse $systemTerminal"
}

$temporaryScript = $null
try {
    $checkout = $PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'forge\croft.sh'))
    if ($checkout) {
        $script = Join-Path $PSScriptRoot 'install.sh'
    } else {
        $temporaryScript = New-TemporaryFile
        $script = $temporaryScript.FullName
        $download = 'https://github.com/cascad/forge-croft/releases/latest/download'
        if ($Ref) { $download = "https://github.com/cascad/forge-croft/releases/download/$Ref" }
        $request = @{
            Uri = "$download/install.sh"
            OutFile = $script
            UseBasicParsing = $true
        }
        Invoke-WebRequest @request
    }
    $linuxScript = (& $wsl.Source --distribution $Distribution --exec wslpath -a -u $script)
    if ($LASTEXITCODE -ne 0 -or -not $linuxScript) { throw 'Could not map the installer path into WSL.' }
    $options = @('--yes', '--prefix', $GuestPrefix, '--command-dir', $GuestCommandDir)
    if ($Check) { $options += '--check' }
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
        if ($usePortable -and -not $SkipWezTerm -and ($InstallWezTerm -or -not $managed -or -not (Test-ForgeTerminal $privateTerminal))) {
            Install-ForgeTerminal $InstallPath
        }
    }
    & $wsl.Source --distribution $Distribution --exec bash "$linuxScript" @options
    if ($LASTEXITCODE -ne 0) { throw "Forge Croft Setup in WSL exited with code $LASTEXITCODE." }
    if ($Check) { return }
    $release = (& $wsl.Source --distribution $Distribution --exec cat "$GuestPrefix/current")
    if ($LASTEXITCODE -ne 0 -or "$release" -notmatch '^forge\.[A-Za-z0-9]+$') { throw 'Invalid WSL installation.' }
    $guestAssets = (& $wsl.Source --distribution $Distribution --exec wslpath -w "$GuestPrefix/releases/$release/forge")
    if ($LASTEXITCODE -ne 0 -or -not $guestAssets) { throw 'Could not open the installed assets from Windows.' }
    if ($hasWezTerm) {
        $terminalDir = if ($usePortable) { $privateTerminal } else { $systemTerminal }
        $guestTerminal = & $wsl.Source --distribution $Distribution --exec wslpath -a -u "$terminalDir\wezterm.exe"
        if ($LASTEXITCODE -ne 0 -or -not $guestTerminal) { throw 'Could not resolve WezTerm for WSL.' }
        [IO.File]::WriteAllText((Join-Path $guestAssets 'windows-wezterm.path'), "$guestTerminal`n", [Text.UTF8Encoding]::new($false))
    }
    $profile = Join-Path $InstallPath "terminal\$release"
    New-Item -ItemType Directory -Force -Path $profile, $CommandDir | Out-Null
    Copy-Item -LiteralPath (Join-Path $guestAssets 'wezterm.lua') -Destination $profile -Force
    Copy-Item -LiteralPath (Join-Path $guestAssets 'fonts') -Destination $profile -Recurse -Force
    Copy-Item -LiteralPath (Join-Path $guestAssets 'windows-launch.ps1') -Destination $hostLauncher -Force
    $addedToPath = $false
    if (Test-Path -LiteralPath $hostSettings) {
        try {
            $oldSettings = Get-Content -LiteralPath $hostSettings -Raw -Encoding UTF8 | ConvertFrom-Json
            $addedToPath = $oldSettings.PSObject.Properties['addedToPath'] -and $oldSettings.addedToPath -eq $true
        } catch { Write-Verbose 'Recreating unreadable launcher settings.' }
    }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $settings = @{
        distribution = $Distribution
        launcher = "$GuestCommandDir/forge-croft"
        wezterm = (Join-Path $profile 'wezterm.lua')
        release = $release
        installPath = $InstallPath
        guestPrefix = $GuestPrefix
        addedToPath = $addedToPath -or ($AddToPath -and ($userPath -split ';') -notcontains $CommandDir)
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
rem Leave the batch context before launching PowerShell so uninstall can delete this file.
(goto) 2>nul & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0forge-croft.ps1" %*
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
    if ($hasWezTerm) {
        Write-Host "  WezTerm       & '$command' --wezterm --demo"
    }
    Write-Host "  Doctor        & '$command' doctor"
} finally {
    if ($temporaryScript) { Remove-Item -LiteralPath $temporaryScript.FullName -Force }
}
