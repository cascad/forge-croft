@echo off
setlocal DisableDelayedExpansion
if /i "%~1"=="--build" goto build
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
