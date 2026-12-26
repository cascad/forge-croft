-- Optional WezTerm profile adapted from forge-nvim/wezterm.lua.
-- Select this file in WezTerm to use it. Forge Croft never activates it.
local wezterm = require("wezterm")
local act = wezterm.action
local config = wezterm.config_builder()
local macos = wezterm.target_triple:find("apple-darwin", 1, true) ~= nil

config.color_scheme = "Catppuccin Mocha"
config.font_dirs = { "fonts" }
config.font = wezterm.font_with_fallback {
    "CaskaydiaCove NF", "CaskaydiaCove Nerd Font", "JetBrains Mono",
    "Noto Color Emoji", "Symbols Nerd Font Mono", "codicon",
}
config.warn_about_missing_glyphs = false
config.line_height = 1.05
config.window_padding = { left = 6, right = 14, top = 4, bottom = 4 }
config.window_decorations = macos and "TITLE|RESIZE|MACOS_FORCE_DISABLE_SHADOW" or "TITLE|RESIZE"
config.scrollback_lines = 10000
config.enable_scroll_bar = true
config.audible_bell = "Disabled"
config.use_fancy_tab_bar = false
config.tab_bar_at_bottom = true
config.tab_max_width = 24
config.inactive_pane_hsb = { saturation = 0.85, brightness = 0.75 }
config.default_cursor_style = "BlinkingBlock"
config.cursor_blink_rate = 500
config.adjust_window_size_when_changing_font_size = false

-- Explicit forwarding below works through Windows ConPTY without requiring Kitty input.
config.enable_kitty_keyboard = false
config.allow_win32_input_mode = true
config.bypass_mouse_reporting_modifiers = "SHIFT"

-- Reuse the saved geometry and font of the daily profile.
local window_state_file = wezterm.home_dir .. "/.wezterm_forge_window.json"

local DEFAULT_FONT_SIZE = 12.0

local function read_saved_size()
    local f = io.open(window_state_file, "r")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    local ok, t = pcall(wezterm.json_parse, data)
    if ok and type(t) == "table" and tonumber(t.w) and tonumber(t.h)
        and tonumber(t.w) >= 1 and tonumber(t.h) >= 1 then
        return {
            w = math.floor(tonumber(t.w)),
            h = math.floor(tonumber(t.h)),
            -- В файлах, сохранённых до добавления шрифта, поля нет — nil.
            font_size = tonumber(t.font_size),
        }
    end
    return nil
end

local function write_window_state(t)
    local f = io.open(window_state_file, "w")
    if not f then return false end
    f:write(wezterm.json_encode(t))
    f:close()
    return true
end

config.font_size = (read_saved_size() or {}).font_size or DEFAULT_FONT_SIZE

local function change_font_size(factor)
    return wezterm.action_callback(function(window, _pane)
        local overrides = window:get_config_overrides() or {}
        if factor then
            overrides.font_size = window:effective_config().font_size * factor
            window:set_config_overrides(overrides)
            return
        end
        local saved = read_saved_size()
        overrides.font_size = saved and saved.font_size or DEFAULT_FONT_SIZE
        window:set_config_overrides(overrides)
        overrides.font_size = nil
        window:set_config_overrides(overrides)
    end)
end

local WINDOW_FRACTION_W = 0.62
local WINDOW_FRACTION_H = 0.72
local FALLBACK_W, FALLBACK_H = 1500, 950

local save_window_size = wezterm.action_callback(function(window, _pane)
    local dims = window:get_dimensions()
    local t = {
        w = dims.pixel_width,
        h = dims.pixel_height,
        font_size = window:effective_config().font_size,
    }
    if write_window_state(t) then
        window:toast_notification("WezTerm",
            ("Сохранено окно %d×%d со шрифтом %.1f")
                :format(t.w, t.h, t.font_size),
            nil, 3000)
    else
        window:toast_notification("WezTerm", "Не удалось записать состояние окна", nil, 3000)
    end
end)

-- состояния и активного экрана (nil — сведений об экране нет).
-- положение оставляем ОС.
local function new_window_geometry(saved, screen)
    if not screen then
        return { w = saved and saved.w or FALLBACK_W, h = saved and saved.h or FALLBACK_H }
    end
    local g
    if saved then
        g = { w = saved.w, h = saved.h }
    else
        g = {
            w = math.max(1, math.floor(screen.width * WINDOW_FRACTION_W)),
            h = math.max(1, math.floor(screen.height * WINDOW_FRACTION_H)),
        }
    end
    g.w, g.h = math.min(g.w, screen.width), math.min(g.h, screen.height)
    g.x = screen.x + math.floor((screen.width - g.w) / 2)
    g.y = screen.y + math.floor((screen.height - g.h) / 2)
    return g
end

-- A new window has no overrides. An empty table marks it as initialized
-- so a config reload does not move a window the user has already placed.
local function accept_window(window)
    local id = window:window_id()
    local ok, err = pcall(function()
        local screens_ok, screens = pcall(wezterm.gui.screens)
        if not screens_ok then
            wezterm.log_warn(("принять окно %s: нет сведений об экране: %s"):format(id, tostring(screens)))
        end
        local g = new_window_geometry(read_saved_size(), screens_ok and screens.active or nil)
        window:set_inner_size(g.w, g.h)
        if g.x then window:set_position(g.x, g.y) end
    end)
    if not ok then
        wezterm.log_warn(("принять окно %s: %s"):format(id, tostring(err)))
    end
    window:set_config_overrides({})
end

local function on_window_config_reloaded(window, _pane)
    if window:get_config_overrides() == nil then
        accept_window(window)
    end
end

local function croft_csi_u(letter, modifier)
  return act.SendString(("\27[%d;%du"):format(letter:byte(), modifier or 6))
end

local function croft_key(croft_action, fallback)
  return wezterm.action_callback(function(window, pane)
    local action = fallback
    if pane:get_user_vars().FORGE_CROFT == "1" then
      action = croft_action
    end
    window:perform_action(action, pane)
  end)
end

local function croft_shifted_letter(letter, fallback)
  return croft_key(croft_csi_u(letter), fallback)
end

local function copy_selection(modifier)
  return wezterm.action_callback(function(window, pane)
    local selection = window:get_selection_text_for_pane(pane)
    if selection and selection ~= "" then
      window:perform_action(act.CopyTextTo { text = selection, destination = "Clipboard" }, pane)
    elseif modifier and pane:get_user_vars().FORGE_CROFT == "1" then
      window:perform_action(croft_csi_u("c", modifier), pane)
    end
  end)
end

config.keys = {
  {
    key = "phys:Semicolon",
    mods = "CTRL",
    action = act.ActivateKeyTable { name = "forge_panes", timeout_milliseconds = 2000 },
  },
  {
    key = "phys:T",
    mods = "CTRL|SHIFT",
    action = croft_shifted_letter("t", act.SpawnTab "CurrentPaneDomain"),
  },
  {
    key = "phys:P",
    mods = "CTRL|SHIFT",
    action = croft_shifted_letter("p", act.ActivateCommandPalette),
  },
  {
    key = "phys:M",
    mods = "CTRL|SHIFT",
    action = croft_shifted_letter("m", act.SendKey { key = "m", mods = "CTRL|SHIFT" }),
  },
  {
    key = "phys:D",
    mods = "CTRL|SHIFT",
    action = croft_shifted_letter("d", act.SendKey { key = "d", mods = "CTRL|SHIFT" }),
  },
  { key = "phys:E", mods = "CTRL", action = act.SendKey { key = "e", mods = "CTRL" } },
  { key = "phys:T", mods = "CTRL", action = act.SendKey { key = "t", mods = "CTRL" } },
  { key = "phys:Space", mods = "CTRL", action = croft_key(croft_csi_u(" ", 5), act.SendKey { key = "Space", mods = "CTRL" }) },
  { key = "phys:U", mods = "CTRL", action = croft_key(croft_csi_u("u", 5), act.SendKey { key = "u", mods = "CTRL" }) },
  { key = "phys:D", mods = "CTRL", action = croft_key(croft_csi_u("d", 5), act.SendKey { key = "d", mods = "CTRL" }) },
  {
    key = "phys:C",
    mods = "CTRL|SHIFT",
    action = copy_selection(6),
  },
  {
    key = "phys:Y",
    mods = "CTRL|SHIFT",
    action = croft_shifted_letter("y", act.SendKey { key = "y", mods = "CTRL|SHIFT" }),
  },
  { key = "PageUp", mods = "ALT", action = croft_key(act.SendString "\27[5;3~", act.SendKey { key = "PageUp", mods = "ALT" }) },
  { key = "PageDown", mods = "ALT", action = croft_key(act.SendString "\27[6;3~", act.SendKey { key = "PageDown", mods = "ALT" }) },
  { key = "phys:J", mods = "ALT", action = croft_key(croft_csi_u("j", 3), act.SendKey { key = "j", mods = "ALT" }) },
  { key = "phys:V", mods = "CTRL|SHIFT", action = act.PasteFrom "Clipboard" },
  { key = "phys:X", mods = "CTRL|SHIFT", action = act.ActivateCopyMode },
  { key = "phys:S", mods = "CTRL|SHIFT", action = croft_key(croft_csi_u("s", 6), save_window_size) },
}

-- A legacy Alt+[ is just ESC [, the start of a CSI sequence. Send a complete
-- key event for both directions, independent of the current keyboard layout.
local function bind_brackets(mods, modifier)
  for physical, char in pairs { LeftBracket = "[", RightBracket = "]" } do
    table.insert(config.keys, {
      key = "phys:" .. physical,
      mods = mods,
      action = croft_key(croft_csi_u(char, modifier), act.SendKey { key = char, mods = mods }),
    })
  end
end

bind_brackets("ALT", 3)
if macos then
  bind_brackets("CMD", 9)
  table.insert(config.keys, { key = "phys:S", mods = "CMD|SHIFT", action = croft_key(croft_csi_u("s", 10), save_window_size) })
  table.insert(config.keys, { key = "phys:C", mods = "CMD", action = copy_selection(9) })
  table.insert(config.keys, {
    key = "phys:Z",
    mods = "CMD",
    action = croft_key(croft_csi_u("z", 9), act.SendKey { key = "z", mods = "CMD" }),
  })
end

-- WezTerm's default pane-focus chords are editor selection keys in Croft.
for _, arrow in ipairs {
  { "LeftArrow", "Left", "D" },
  { "DownArrow", "Down", "B" },
  { "UpArrow", "Up", "A" },
  { "RightArrow", "Right", "C" },
} do
  table.insert(config.keys, {
    key = arrow[1],
    mods = "CTRL|SHIFT",
    action = croft_key(act.SendString("\027[1;6" .. arrow[3]), act.ActivatePaneDirection(arrow[2])),
  })
end

config.key_tables = {
  forge_panes = {
    { key = "phys:V", action = act.SplitPane { direction = "Right" } },
    { key = "phys:S", action = act.SplitPane { direction = "Down" } },
    { key = "phys:H", action = act.ActivatePaneDirection "Left" },
    { key = "phys:J", action = act.ActivatePaneDirection "Down" },
    { key = "phys:K", action = act.ActivatePaneDirection "Up" },
    { key = "phys:L", action = act.ActivatePaneDirection "Right" },
    { key = "LeftArrow", action = act.ActivatePaneDirection "Left" },
    { key = "DownArrow", action = act.ActivatePaneDirection "Down" },
    { key = "UpArrow", action = act.ActivatePaneDirection "Up" },
    { key = "RightArrow", action = act.ActivatePaneDirection "Right" },
    { key = "phys:N", action = act.SpawnTab "CurrentPaneDomain" },
    {
      key = "phys:T",
      action = wezterm.action_callback(function(_, pane) pane:move_to_new_tab() end),
    },
    {
      key = "phys:W",
      action = wezterm.action_callback(function(_, pane) pane:move_to_new_window() end),
    },
    { key = "phys:R", action = act.ActivateKeyTable { name = "forge_resize", replace_current = true } },
    { key = "phys:S", mods = "SHIFT", action = act.Multiple { act.PopKeyTable, save_window_size } },
    { key = "Escape", action = act.PopKeyTable },
  },
  forge_resize = {
    { key = "Escape", action = act.PopKeyTable },
    { key = "Enter", action = act.PopKeyTable },
  },
}

for _, direction in ipairs {
  { "H", "Left" }, { "J", "Down" }, { "K", "Up" }, { "L", "Right" },
} do
  for _, key in ipairs({ "phys:" .. direction[1], direction[2] .. "Arrow" }) do
    table.insert(config.key_tables.forge_resize, {
      key = key, action = act.AdjustPaneSize { direction[2], 3 },
    })
  end
end

for _, mods in ipairs(macos and { "CTRL", "CMD" } or { "CTRL" }) do
  table.insert(config.keys, { key = "phys:Equal", mods = mods, action = change_font_size(1.1) })
  table.insert(config.keys, { key = "phys:Minus", mods = mods, action = change_font_size(1 / 1.1) })
  table.insert(config.keys, { key = "phys:0", mods = mods, action = change_font_size(nil) })
end

-- Copy Mode commands follow key positions. Search text stays layout-dependent.
local ok, defaults = pcall(function() return wezterm.gui.default_key_tables() end)
if ok and defaults and defaults.copy_mode then
  local copy_mode = {}
  local punctuation = { ["$"] = "phys:4", ["^"] = "phys:6" }
  for _, binding in ipairs(defaults.copy_mode) do
    local symbol = binding.key:gsub("^mapped:", "")
    local key, mods = binding.key, binding.mods or "NONE"
    local shift = symbol:match("^%u$") or punctuation[symbol]
    if symbol:match("^[A-Za-z0-9]$") then
      key = "phys:" .. symbol:upper()
    elseif punctuation[symbol] then
      key = punctuation[symbol]
    end
    if shift and not mods:find("SHIFT", 1, true) then
      mods = mods == "NONE" and "SHIFT" or (mods .. "|SHIFT")
    end
    if not ((key == "phys:Y" and mods == "NONE")
        or (key == "phys:N" and (mods == "NONE" or mods == "SHIFT"))
        or (symbol == "/" and mods == "NONE")) then
      table.insert(copy_mode, { key = key, mods = mods, action = binding.action })
    end
  end
  table.insert(copy_mode, {
    key = "phys:Y",
    action = act.Multiple { copy_selection(), act.CopyMode "Close" },
  })
  table.insert(copy_mode, { key = "phys:Slash", action = act.Search { CaseInSensitiveString = "" } })
  table.insert(copy_mode, { key = "phys:N", action = act.CopyMode "NextMatch" })
  table.insert(copy_mode, { key = "phys:N", mods = "SHIFT", action = act.CopyMode "PriorMatch" })
  config.key_tables.copy_mode = copy_mode
end

if ok and defaults and defaults.search_mode then
  for _, binding in ipairs(defaults.search_mode) do
    local key = binding.key:gsub("^mapped:", "")
    if (key == "Enter" or key == "Return" or key == "\r")
        and (binding.mods or "NONE") == "NONE" then
      binding.action = act.CopyMode "AcceptPattern"
    end
  end
  config.key_tables.search_mode = defaults.search_mode
end

wezterm.on("window-config-reloaded", on_window_config_reloaded)
return config
