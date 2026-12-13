-- Load the installed profile using WezTerm's own Lua runtime and config builder.
local wezterm = require("wezterm")
local config = dofile(wezterm.config_dir .. "/wezterm.lua")
local flags = {}
for flag in tostring(config.window_decorations):gmatch("[A-Z_]+") do
  flags[flag] = true
end
if flags.TITLE and flags.RESIZE and flags.MACOS_FORCE_DISABLE_SHADOW
    and not flags.MACOS_FORCE_ENABLE_SHADOW then
  io.stderr:write("FORGE_MACOS_SHADOW_DISABLED\n")
end
return config
