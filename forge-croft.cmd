@echo off
setlocal DisableDelayedExpansion
if /i "%~1"=="--dev" goto dev
if /i "%~1"=="--build" goto build
if /i "%~1"=="--smoke" goto smoke
if /i "%~1"=="--wezterm" goto wezterm
if "%~1"=="" goto demo
if not exist "%~f1\." (
  >&2 echo Project directory does not exist.
  exit /b 2
)
wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh --windows-project "%~f1\."
exit /b %errorlevel%

:demo
wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh
exit /b %errorlevel%

:build
wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh --build
exit /b %errorlevel%

:dev
if not "%~3"=="" exit /b 2
if "%~2"=="" (
  wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh --dev
) else (
  wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh --dev --windows-project "%~f2"
)
exit /b %errorlevel%

:smoke
wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh --smoke
exit /b %errorlevel%

:wezterm
where wezterm.exe >nul 2>&1
if errorlevel 1 (
  >&2 echo Install WezTerm and add wezterm.exe to PATH.
  exit /b 1
)
if "%~2"=="" goto wezterm_demo
if not exist "%~f2\." (
  >&2 echo Project directory does not exist.
  exit /b 2
)
wezterm.exe --config-file "%~dp0forge\wezterm.lua" start --always-new-process -- wsl.exe --distribution Ubuntu --cd "%~dp0." --exec env TERM_PROGRAM=WezTerm TERM=xterm-256color COLORTERM=truecolor bash forge/croft.sh --windows-project "%~f2\."
exit /b %errorlevel%

:wezterm_demo
wezterm.exe --config-file "%~dp0forge\wezterm.lua" start --always-new-process -- wsl.exe --distribution Ubuntu --cd "%~dp0." --exec env TERM_PROGRAM=WezTerm TERM=xterm-256color COLORTERM=truecolor bash forge/croft.sh
exit /b %errorlevel%
