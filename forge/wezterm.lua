local wezterm = require("wezterm")
local act = wezterm.action
local config = wezterm.config_builder()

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

local function croft_shifted_letter(letter, fallback)
  return wezterm.action_callback(function(window, pane)
    local action = fallback
    if pane:get_user_vars().FORGE_CROFT == "1" then
      action = act.SendString(("\27[%d;6u"):format(letter:byte()))
    end
    window:perform_action(action, pane)
  end)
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
  { key = "phys:E", mods = "CTRL", action = act.SendKey { key = "e", mods = "CTRL" } },
  { key = "phys:T", mods = "CTRL", action = act.SendKey { key = "t", mods = "CTRL" } },
  { key = "phys:C", mods = "CTRL|SHIFT", action = act.CopyTo "Clipboard" },
  { key = "phys:X", mods = "CTRL|SHIFT", action = act.ActivateCopyMode },
}

return config
