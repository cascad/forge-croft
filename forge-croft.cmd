@echo off
setlocal DisableDelayedExpansion
if "%~1"=="" goto menu
for %%F in (--dev --shell --wezterm) do if /i "%~1"=="%%F" (
  if not "%~3"=="" exit /b 2
  if "%~2"=="" (
    wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh %%F
  ) else (
    wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh %%F --windows-project "%~f2"
  )
  goto done
)
for %%F in (--build --smoke --doctor --update-wezterm) do if /i "%~1"=="%%F" (
  wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh %%F
  goto done
)
if /i "%~1"=="--demo" (
  wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh
  goto done
)
if not exist "%~f1\." (
  >&2 echo Project directory does not exist.
  exit /b 2
)
wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh --windows-project "%~f1\."
:done
exit /b %errorlevel%

:menu
echo.
echo    FORGE CROFT    /    Ubuntu + WezTerm
echo.
echo    1   Open WSL shell in this checkout
echo    2   Open Croft demo
echo    3   Open this repository in Croft
echo.
echo    4   Rebuild Croft
echo    5   Update portable WezTerm
echo    6   Run doctor
echo    7   Run smoke tests
echo    0   Exit
echo.
choice /c 12345670 /n /m "   Select [1-7, 0] "
set "item=%errorlevel%"
if %item% geq 8 exit /b 0
if %item% leq 0 exit /b 0
if %item% leq 3 (
  if not exist "%~dp0.forge\wezterm\forge-archive.sha256" (
    echo Installing portable WezTerm in .forge ...
    call :run --update-wezterm
    if errorlevel 1 goto failed
  )
  if not "%item%"=="1" if not exist "%~dp0.forge\bin\croft" (
    call :run --build
    if errorlevel 1 goto failed
  )
  if "%item%"=="1" call :run --shell
  if "%item%"=="2" call :run --wezterm
  if "%item%"=="3" call :run --wezterm .
  if errorlevel 1 goto failed
  exit /b 0
)
if "%item%"=="4" call :run --build
if "%item%"=="5" call :run --update-wezterm
if "%item%"=="6" call :run --doctor
if "%item%"=="7" call :run --smoke
goto menu

:run
wsl.exe --distribution Ubuntu --cd "%~dp0." --exec bash forge/croft.sh %*
exit /b %errorlevel%

:failed
echo Launch failed. See the message above.
goto menu
