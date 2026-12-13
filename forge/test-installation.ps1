#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._ -]*$')][string]$Distribution = 'Ubuntu',
    [string]$GuestBinary = ''
)

$ErrorActionPreference = 'Stop'
$checkout = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$installer = Join-Path $checkout 'install.ps1'
if (-not $GuestBinary) {
    $GuestBinary = & wsl.exe --distribution $Distribution --exec wslpath -a -u (Join-Path $checkout '.forge/bin/croft')
    if ($LASTEXITCODE -ne 0) { throw 'Could not resolve the default binary in WSL.' }
}
& wsl.exe --distribution $Distribution --cd $checkout --exec python3 -B forge/smoke.py --install-only $GuestBinary
if ($LASTEXITCODE -ne 0) { throw 'WSL installation tests failed. Build the current checkout and make sure python3 is installed in WSL.' }

$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$fixture = Join-Path $temp ('forge-croft-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $guest = & wsl.exe --distribution $Distribution --exec wslpath -a -u $fixture
    if ($LASTEXITCODE -ne 0 -or -not $guest) { throw 'Could not open the fixture from WSL.' }
    $prepare = 'import sys; from pathlib import Path; from smoke import install_test_binaries; install_test_binaries(Path(sys.argv[1]), Path(sys.argv[2]))'
    & wsl.exe --distribution $Distribution --cd (Join-Path $checkout 'forge') --exec python3 -B -c $prepare "$guest/tools" $GuestBinary
    if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the offline installation binaries.' }
    $options = @{
        Distribution = $Distribution
        Yes = $true
        GuestBinary = "$guest/tools/croft"
        GuestPrefix = "$guest/Guest Data"
        GuestCommandDir = "$guest/Guest Bin"
        InstallPath = (Join-Path $fixture 'Windows Data')
    }
    $bin = Join-Path $options.InstallPath 'bin'
    $launcher = Join-Path $bin 'forge-croft.cmd'
    $settingFile = Join-Path $bin 'forge-croft.json'

    function Test-Doctor([int]$expectedCode, [string]$marker) {
        $output = & $launcher doctor
        if ($LASTEXITCODE -ne $expectedCode -or ($output -join [Environment]::NewLine) -notlike "*$marker*") {
            throw "Expected doctor exit $expectedCode and '$marker'. Output: $output"
        }
    }

    function Test-WezTermSetup {
        # Isolate host detection and WinGet. The real WSL install still runs.
        function Get-Command {
            [CmdletBinding()]
            param([string]$Name)
            if ($Name -ne 'wezterm.exe') { Microsoft.PowerShell.Core\Get-Command @PSBoundParameters }
        }
        function winget.exe {
            if (($args -join ' ') -notlike 'install --exact --id Wez.WezTerm --source winget*') {
                throw "Unexpected WinGet arguments: $args"
            }
            Add-Content -LiteralPath $wingetLog -Value 'Wez.WezTerm'
            $app = Join-Path $env:ProgramFiles 'WezTerm'
            New-Item -ItemType Directory -Force -Path $app | Out-Null
            New-Item -ItemType File -Path (Join-Path $app 'wezterm.exe') | Out-Null
            $global:LASTEXITCODE = 0
        }
        $originalProgramFiles = $env:ProgramFiles
        $wingetLog = Join-Path $fixture 'winget.log'
        try {
            $env:ProgramFiles = Join-Path $fixture 'Program Files'
            & $installer @options -Check
            if ((Test-Path -LiteralPath $options.InstallPath) -or (Test-Path -LiteralPath $wingetLog)) {
                throw 'Check performed an installation.'
            }
            & $installer @options -SkipWezTerm
            if (Test-Path -LiteralPath $wingetLog) { throw '-SkipWezTerm invoked WinGet.' }
            & $installer @options
            & $installer @options
            if (@(Get-Content -LiteralPath $wingetLog).Count -ne 1) {
                throw 'Windows setup should install WezTerm once and reuse it on reinstall.'
            }
        } finally {
            $env:ProgramFiles = $originalProgramFiles
        }
    }

    Test-WezTermSetup
    $expected = & wsl.exe --distribution $Distribution --exec $GuestBinary --version
    if ($LASTEXITCODE -ne 0) { throw 'Original binary did not run in WSL.' }
    $installed = & $launcher --version
    if ($LASTEXITCODE -ne 0 -or "$installed" -ne "$expected") { throw 'Windows launcher did not run the installed WSL binary.' }
    Test-Doctor 0 'Windows and WSL installation is ready.'

    $settings = Get-Content -LiteralPath $settingFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Set-Content -LiteralPath $settingFile -Value '{ broken JSON' -Encoding ASCII
    Test-Doctor 1 'Windows launcher settings'
    $settings | ConvertTo-Json | Set-Content -LiteralPath $settingFile -Encoding UTF8

    $font = Join-Path (Split-Path -Parent $settings.wezterm) 'fonts\codicon.ttf'
    if (-not (Resolve-Path -LiteralPath $font).Path.StartsWith($fixture + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The installed font is outside the test directory.'
    }
    Move-Item -LiteralPath $font -Destination (Join-Path $fixture 'codicon.backup')
    Test-Doctor 1 'Windows WezTerm profile or font missing'
    & $installer @options -SkipWezTerm
    Test-Doctor 0 'Windows and WSL installation is ready.'
    $removeOptions = @{ InstallPath = $options.InstallPath; Yes = $true; Uninstall = $true }
    & $launcher uninstall --yes
    if ($LASTEXITCODE -ne 0) { throw 'Installed Windows uninstall command failed.' }
    & wsl.exe --distribution $Distribution --exec test ! -e $options.GuestPrefix
    if ($LASTEXITCODE -ne 0 -or (Test-Path -LiteralPath $options.InstallPath)) { throw 'Windows or WSL data survived uninstall.' }
    & $installer @removeOptions
    & $installer @options -SkipWezTerm
    Test-Doctor 0 'vim_mode = true'
    Write-Host 'OK   Windows launcher, WSL routing, doctor, uninstall and clean reinstall'
} finally {
    $entry = Get-Item -LiteralPath $fixture -Force
    if ($entry.FullName -ne $fixture -or $entry.Parent.FullName.TrimEnd('\') -ne $temp.TrimEnd('\') -or
        ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unexpected temporary path: $fixture"
    }
    Remove-Item -LiteralPath $entry.FullName -Recurse -Force
}
