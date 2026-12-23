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
            # Run the actual cmd menu with an isolated WSL stub. The stub
            # leaves the same files the updater and the builder create.
            foreach ($case in @(
                @{ Key = '0'; Expected = '' }
                @{ Key = '2'; Expected = '--update-wezterm|--build|--wezterm' }
                @{ Key = '1'; Expected = '--shell' }
                @{ Key = '3'; Expected = '--wezterm .' }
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

    function Test-WezTermSetup {
        # Exercise the real ZIP import and installer without a network or GUI.
        $source = Join-Path $fixture 'download'
        $app = Join-Path $source 'WezTerm-windows-test'
        New-Item -ItemType Directory -Force -Path $app | Out-Null
        $build = Join-Path $fixture 'mock.ps1'
        @'
param([string]$Out)
Add-Type -OutputAssembly $Out -OutputType ConsoleApplication -TypeDefinition @"
[assembly: System.Reflection.AssemblyInformationalVersion("1.22.250204002")]
public class TestTerminal {
    public static void Main(string[] args) {
        if (System.IO.Path.GetFileName(System.Reflection.Assembly.GetExecutingAssembly().Location) == "wsl.exe") {
            int script = System.Array.IndexOf(args, "forge/croft.sh");
            string action = args[script + 1];
            string file = action == "--build" ? ".forge/bin/croft" :
                action == "--update-wezterm" ? ".forge/wezterm/forge-archive.sha256" : null;
            if (file != null) {
                System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(file));
                System.IO.File.WriteAllText(file, "fixture");
            }
            System.Console.WriteLine("stub wsl " + System.String.Join(" ", args, script + 1, args.Length - script - 1));
        } else if (args.Length != 0 && args[0] == "--config-file") {
            System.Console.WriteLine(System.String.Join("\n", args));
        } else {
            System.Console.WriteLine("WezTerm fixture");
        }
    }
}
"@
'@ | Set-Content -LiteralPath $build -Encoding Ascii
        $exe = Join-Path $app 'wezterm.exe'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $build $exe
        if ($LASTEXITCODE -ne 0) { throw 'Could not build the WezTerm test fixture.' }
        Test-CheckoutMenu $exe
        foreach ($name in 'OpenConsole.exe','conpty.dll','wezterm-gui.exe','wezterm-mux-server.exe') {
            Copy-Item -LiteralPath $exe -Destination (Join-Path $app $name)
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $mockArchive = Join-Path $fixture 'bundle.zip'
        [IO.Compression.ZipFile]::CreateFromDirectory($source, $mockArchive)
        $log = Join-Path $fixture 'download.log'
        $badHash = $false
        function Invoke-WebRequest {
            param($Uri, [switch]$UseBasicParsing, $OutFile)
            Add-Content -LiteralPath $log -Value $Uri
            if ($Uri -like '*/WezTerm-windows-nightly.zip.sha256') {
                $hash = if ($badHash) { '0' * 64 } else { (Get-FileHash -LiteralPath $mockArchive).Hash }
                Set-Content -LiteralPath $OutFile -Value $hash -Encoding Ascii
            } elseif ($Uri -like '*/WezTerm-windows-nightly.zip') {
                Copy-Item -LiteralPath $mockArchive -Destination $OutFile
            } else { throw "Unexpected download: $Uri" }
        }
        function Get-Command {
            [CmdletBinding()]
            param([string]$Name)
            if ($Name -ne 'wezterm.exe') { Microsoft.PowerShell.Core\Get-Command @PSBoundParameters }
        }
        $originalProgramFiles = $env:ProgramFiles
        try {
            $env:ProgramFiles = Join-Path $fixture 'Program Files'
            & $installer @options -Check
            if ((Test-Path -LiteralPath $options.InstallPath) -or (Test-Path -LiteralPath $log)) {
                throw 'Check performed an installation.'
            }
            & $installer @options -SkipWezTerm
            if (Test-Path -LiteralPath $log) { throw '-SkipWezTerm downloaded an archive.' }
            & $installer @options
            & $installer @options
            if (@(Get-Content -LiteralPath $log).Count -ne 2) {
                throw 'Windows setup should install WezTerm once and reuse it on reinstall.'
            }
            $badHash = $true
            try {
                & $installer @options -InstallWezTerm
                throw 'Accepted an invalid WezTerm checksum.'
            } catch {
                if ($_.Exception.Message -notlike '*WezTerm SHA256 mismatch*') { throw }
            }
            Test-Doctor 0 'ConPTY 1.22.250204002'
            $badHash = $false
            $component = Join-Path $options.InstallPath 'wezterm\conpty.dll'
            Remove-Item -LiteralPath $component
            Test-Doctor 1 'Portable WezTerm needs a working ConPTY pair'
            & $installer @options
            if (-not (Test-Path -LiteralPath $component)) { throw 'Reinstall did not repair ConPTY.' }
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
    $shellArgs = & $launcher --shell $fixture
    if ($LASTEXITCODE -ne 0 -or ($shellArgs -join '|') -ne
        "--config-file|$($settings.wezterm)|start|--always-new-process|--|wsl.exe|--distribution|$Distribution|--cd|$fixture") {
        throw "The installed Windows launcher did not open a shell with the Forge profile: $shellArgs"
    }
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
