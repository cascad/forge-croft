# Профиль WezTerm для Forge Croft

Профиль рассчитан на обычный запуск WezTerm из меню или Dock. Установите WezTerm отдельно и выполните команды из корня клона Forge Croft. Если в каталоге назначения уже есть `wezterm.lua` или `fonts/`, сначала сохраните их копию.

## macOS и Linux

```bash
wezterm_config="${XDG_CONFIG_HOME:-$HOME/.config}/wezterm"
mkdir -p "$wezterm_config/fonts"
cp forge/wezterm/wezterm.lua "$wezterm_config/wezterm.lua"
cp forge/wezterm/fonts/* "$wezterm_config/fonts/"
```

## Windows и WSL

Выполните в Windows PowerShell. Если Croft работает в WSL, настройки всё равно читает Windows-версия WezTerm.

```powershell
$configHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $env:USERPROFILE '.config' }
$weztermConfig = Join-Path $configHome 'wezterm'
$weztermFonts = Join-Path $weztermConfig 'fonts'
New-Item -ItemType Directory -Force -Path $weztermFonts | Out-Null
Copy-Item -LiteralPath 'forge/wezterm/wezterm.lua' -Destination $weztermConfig -Force
Copy-Item -LiteralPath 'forge/wezterm/fonts/codicon.ttf', 'forge/wezterm/fonts/LICENSE-codicon.txt' -Destination $weztermFonts -Force
```

## Проверка и обновление

Перезапустите WezTerm обычным способом. Вкладки будут внизу. Нажмите `Ctrl+;`, отпустите сочетание и нажмите `v`, чтобы открыть панель справа.

Если задаёте `XDG_CONFIG_HOME`, эта переменная должна быть доступна самому WezTerm при запуске. Если применяется другой профиль, проверьте `--config-file` в свойствах ярлыка, переменную `WEZTERM_CONFIG_FILE` и, на Windows, наличие `wezterm.lua` рядом с `wezterm.exe`. У них приоритет над каталогом `.config`. [Порядок поиска конфига](https://wezterm.org/config/files.html#configuration-files)

Для разовой проверки без копирования выполните из корня клона `wezterm --config-file forge/wezterm/wezterm.lua start --always-new-process`. На Windows используйте `wezterm.exe`, а на Mac без `wezterm` в `PATH` — `/Applications/WezTerm.app/Contents/MacOS/wezterm`.

Профиль использует CaskaydiaCove Nerd Font, если он установлен, и включает шрифт значков Codicon из соседней папки `fonts/`. Чтобы забрать изменения после `git pull`, повторите копирование. [Клавиши и настройки окна](../README.md#опциональный-профиль-wezterm)
