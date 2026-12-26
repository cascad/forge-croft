-- Isolated checks for the optional profile. The driver also loads it with the
-- real WezTerm config builder to validate action names and key codes.
return function(profile, test_home)
  local wezterm = require("wezterm")
  local handlers = {}
  local actions = setmetatable({}, {
    __index = function(_, name)
      return function(value) return { name = name, value = value } end
    end,
  })
  local fake = setmetatable({
    action = actions,
    action_callback = function(callback) return callback end,
    target_triple = "aarch64-apple-darwin",
    home_dir = test_home,
    config_builder = function() return {} end,
    on = function(event, callback) handlers[event] = callback end,
    gui = {
      screens = function() return { active = { x = 1920, y = 0, width = 1280, height = 900 } } end,
      default_key_tables = function()
        return { copy_mode = {
          { key = "mapped:j", mods = "NONE", action = "down" },
          { key = "$", mods = "NONE", action = "end" },
        } }
      end,
    },
  }, { __index = wezterm })

  package.loaded.wezterm = fake
  local cfg = dofile(profile)
  assert(cfg.window_decorations == "TITLE|RESIZE|MACOS_FORCE_DISABLE_SHADOW")
  fake.target_triple = "x86_64-pc-windows-msvc"
  assert(dofile(profile).window_decorations == "TITLE|RESIZE")
  package.loaded.wezterm = wezterm

  local function binding(keys, key, mods)
    for _, item in ipairs(keys) do
      if item.key == key and (item.mods or "NONE") == mods then return item.action end
    end
    error("missing " .. mods .. " " .. key)
  end

  local window = {
    window_id = function() return 1 end,
    get_dimensions = function() return { pixel_width = 1000, pixel_height = 650 } end,
    effective_config = function() return { font_size = 14 } end,
    get_config_overrides = function(self) return self.overrides end,
    set_config_overrides = function(self, overrides) self.overrides = overrides end,
    set_inner_size = function(self, w, h) self.size = { w, h } end,
    set_position = function(self, x, y) self.position = { x, y } end,
    toast_notification = function() end,
    get_selection_text_for_pane = function(self) return self.selection end,
    perform_action = function(self, action, pane)
      if type(action) == "function" then return action(self, pane) end
      self.sent = action
    end,
  }
  local pane = { get_user_vars = function(self) return self.vars or {} end }
  local save = binding(cfg.keys, "phys:S", "CTRL|SHIFT")
  handlers["window-config-reloaded"](window, pane)
  assert(window.size[1] == 793 and window.size[2] == 648)
  save(window, pane)
  local state = assert(io.open(test_home .. "/.wezterm_forge_window.json", "r"))
  local saved = wezterm.json_parse(state:read("*a"))
  state:close()
  assert(saved.w == 1000 and saved.h == 650 and saved.font_size == 14)
  window.overrides = nil
  handlers["window-config-reloaded"](window, pane)
  assert(window.size[1] == 1000 and window.size[2] == 650)
  assert(window.position[1] == 2060 and window.position[2] == 125)
  window.position = { 7, 9 }
  handlers["window-config-reloaded"](window, pane)
  assert(window.position[1] == 7, "reloading must preserve the window position")

  local suggest = binding(cfg.keys, "phys:Space", "CTRL")
  suggest(window, pane)
  assert(window.sent.name == "SendKey")
  pane.vars = { FORGE_CROFT = "1" }
  suggest(window, pane)
  assert(window.sent.name == "SendString" and window.sent.value == "\27[32;5u")
  save(window, pane)
  assert(window.sent.value == "\27[115;6u", "Croft must receive Save As")
  local copy = binding(cfg.keys, "phys:C", "CTRL|SHIFT")
  window.selection = "selected in terminal"
  copy(window, pane)
  assert(window.sent.name == "CopyTextTo" and window.sent.value.text == window.selection)
  assert(binding(cfg.key_tables.copy_mode, "phys:J", "NONE") == "down")
  assert(binding(cfg.key_tables.copy_mode, "phys:4", "SHIFT") == "end")
end
