local wezterm = require("wezterm")
local act = wezterm.action
local config = wezterm.config_builder()

-- A window shadow can stall redraws on macOS Tahoe (wezterm/wezterm#7275).
local macos = wezterm.target_triple:find("apple-darwin", 1, true) ~= nil
if macos then
  config.window_decorations = "TITLE|RESIZE|MACOS_FORCE_DISABLE_SHADOW"
end

-- WezTerm's bundled Nerd Font lacks some newer Codicons used by Croft.
config.font_dirs = { "fonts" }
config.font = wezterm.font_with_fallback {
  "JetBrains Mono",
  "Noto Color Emoji",
  "Symbols Nerd Font Mono",
  "codicon",
}

-- Keep Win32 input through ConPTY and forward the chords Croft needs as CSI-u.
config.enable_kitty_keyboard = false
config.allow_win32_input_mode = true
config.bypass_mouse_reporting_modifiers = "SHIFT"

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

config.keys = {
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
    action = wezterm.action_callback(function(window, pane)
      local action = act.CopyTo "Clipboard"
      if pane:get_user_vars().FORGE_CROFT == "1"
          and (window:get_selection_text_for_pane(pane) or "") == "" then
        action = croft_csi_u("c")
      end
      window:perform_action(action, pane)
    end),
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
end

return config
