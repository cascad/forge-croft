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

    function Test-CheckoutMenu([string]$stub) {
        $menuDir = Join-Path $fixture 'Menu Test'
        New-Item -ItemType Directory -Path $menuDir | Out-Null
        Copy-Item -LiteralPath (Join-Path $checkout 'forge-croft.cmd') -Destination $menuDir
        Copy-Item -LiteralPath $stub -Destination (Join-Path $menuDir 'wsl.exe')
        $previousPath = $env:Path
        Push-Location -LiteralPath $menuDir
        try {
            $env:Path = "$menuDir;$previousPath"
            # Menu actions go straight to WSL, with one first-run build.
            foreach ($case in @(
                @{ Key = '0'; Expected = '' }
                @{ Key = '2'; Expected = '--build|demo' }
                @{ Key = '1'; Expected = '--shell' }
                @{ Key = '3'; Expected = '.' }
            )) {
                $output = $case.Key | & .\forge-croft.cmd
                $actions = @($output -match '^stub wsl ' -replace '^stub wsl ', '')
                if ($LASTEXITCODE -ne 0 -or ($actions -join '|') -ne $case.Expected) {
                    throw "Menu selection $($case.Key) routed to $actions. Expected $($case.Expected)."
                }
            }
        } finally {
            $env:Path = $previousPath
            Pop-Location
        }
    }

    # No setup step may download a terminal. The test binary and assets are local.
    function Invoke-WebRequest { throw 'Offline setup attempted a Windows download.' }

    $build = Join-Path $fixture 'mock.ps1'
    @'
param([string]$Out)
Add-Type -OutputAssembly $Out -OutputType ConsoleApplication -TypeDefinition @"
using System;
using System.IO;
using System.Reflection;

public class TestTerminal {
    public static void Main(string[] args) {
        if (Path.GetFileName(Assembly.GetExecutingAssembly().Location) == "wsl.exe") {
            int script = Array.IndexOf(args, "forge/croft.sh");
            if (script < 0) {
                Console.WriteLine("stub wsl --shell");
                return;
            }
            if (args.Length == script + 1) {
                Console.WriteLine("stub wsl demo");
                return;
            }
            if (args[script + 1] == "--build") {
                Directory.CreateDirectory(".forge/bin");
                File.WriteAllText(".forge/bin/croft", "fixture");
            }
            Console.WriteLine("stub wsl " + String.Join(" ", args, script + 1, args.Length - script - 1));
        } else {
            Console.WriteLine(Environment.GetEnvironmentVariable("WEZTERM_CONFIG_FILE"));
            Console.WriteLine(String.Join("\n", args));
        }
    }
}
"@
'@ | Set-Content -LiteralPath $build -Encoding Ascii
    $terminalFixture = Join-Path $fixture 'wezterm.exe'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $build $terminalFixture
    if ($LASTEXITCODE -ne 0) { throw 'Could not build the Windows launch test fixture.' }
    Test-CheckoutMenu $terminalFixture

    & $installer @options -Check
    if (Test-Path -LiteralPath $options.InstallPath) { throw 'Check performed an installation.' }
    $personal = Join-Path $fixture 'User profile.lua'
    Set-Content -LiteralPath $personal -Value '-- user configuration' -Encoding Ascii
    $previousPath = $env:Path
    $previousConfig = $env:WEZTERM_CONFIG_FILE
    try {
        $env:Path = "$fixture;$previousPath"
        $env:WEZTERM_CONFIG_FILE = $personal
        & $installer @options
        if ((Test-Path -LiteralPath (Join-Path $options.InstallPath 'wezterm')) -or
            (Test-Path -LiteralPath (Join-Path $options.InstallPath 'terminal')) -or
            (Get-Content -LiteralPath $personal) -ne '-- user configuration') {
            throw 'Windows setup installed or changed a terminal profile.'
        }
        $shellArgs = & $launcher --shell $fixture
        if ($LASTEXITCODE -ne 0 -or ($shellArgs -join '|') -ne
            "$personal|start|--always-new-process|--|wsl.exe|--distribution|$Distribution|--cd|$fixture") {
            throw "Installed --shell did not preserve the user's terminal configuration: $shellArgs"
        }
        $demoArgs = & $launcher --wezterm --demo
        if ($LASTEXITCODE -ne 0 -or $demoArgs[0] -ne $personal -or
            $demoArgs -contains '--config-file' -or $demoArgs[-1] -ne '--demo') {
            throw "Installed --wezterm did not pass the demo to the user's terminal: $demoArgs"
        }
    } finally {
        $env:Path = $previousPath
        $env:WEZTERM_CONFIG_FILE = $previousConfig
    }
    $expected = & wsl.exe --distribution $Distribution --exec $GuestBinary --version
    if ($LASTEXITCODE -ne 0) { throw 'Original binary did not run in WSL.' }
    $installed = & $launcher --version
    if ($LASTEXITCODE -ne 0 -or "$installed" -ne "$expected") { throw 'Windows launcher did not run the installed WSL binary.' }
    Test-Doctor 0 'Windows and WSL installation is ready.'

    $settings = Get-Content -LiteralPath $settingFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Set-Content -LiteralPath $settingFile -Value '{ broken JSON' -Encoding ASCII
    Test-Doctor 1 'Windows launcher settings'
    $settings | ConvertTo-Json | Set-Content -LiteralPath $settingFile -Encoding UTF8

    $oldPortable = Join-Path $options.InstallPath 'wezterm'
    New-Item -ItemType Directory -Path $oldPortable | Out-Null
    Copy-Item -LiteralPath $terminalFixture -Destination (Join-Path $oldPortable 'wezterm.exe')
    $receipt = Join-Path $oldPortable 'forge-archive.sha256'
    Set-Content -LiteralPath $receipt -Value 'legacy test receipt' -Encoding Ascii
    & $installer @options
    if ((Get-Content -LiteralPath $receipt) -ne 'legacy test receipt') {
        throw 'Reinstallation altered terminal assets left by a previous installer.'
    }
    Test-Doctor 0 'Windows and WSL installation is ready.'
    $removeOptions = @{ InstallPath = $options.InstallPath; Yes = $true; Uninstall = $true }
    & $launcher uninstall --yes
    if ($LASTEXITCODE -ne 0) { throw 'Installed Windows uninstall command failed.' }
    & wsl.exe --distribution $Distribution --exec test ! -e $options.GuestPrefix
    if ($LASTEXITCODE -ne 0 -or (Test-Path -LiteralPath $options.InstallPath)) { throw 'Windows or WSL data survived uninstall.' }
    & $installer @removeOptions
    & $installer @options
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
