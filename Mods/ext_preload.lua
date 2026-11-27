-- Managed bootstrap of the AzurPromilia Lua root.
-- System-level port of StarResonanceTools' ext_preload.lua (tolua) to this client
-- (xLua + injected loader). Kept: single owner, owned module searcher, layout-resolved
-- module IDs, transactional load with a verified core-only fallback, confirmed cleanup.
-- Dropped: authorization, cloud updates, multi-root switching, hot core handoff.
--
-- Re-entry: the native loader re-runs main.lua on F8. A second execution retires the
-- previous instance through its own Shutdown (confirmed cleanup) and then starts fresh,
-- so edits to this file take effect on F8 as well.
local GLOBAL = "__EXT_MANAGED_BOOTSTRAP"
local OWNER = "AzurPromiliaTools.managed_bootstrap.v1"
local VERSION = "2.0.0"

local function normalize(path)
  return (tostring(path or ""):gsub("^\239\187\191", ""):gsub("\\", "/"):gsub("^%s+", ""):gsub("%s+$", ""):gsub("/+$", ""))
end
local function find_root()
  local value = rawget(_G, "LUA_MOD_DIR")
  assert(type(value) == "string" and value ~= "", "LUA_MOD_DIR was not provided by the loader")
  return normalize(value)
end
local initial_root = find_root()

-- Plain text sink that works before (and without) the log service.
local function text_log(level, message)
  local line = "[" .. tostring(level) .. "] " .. tostring(message)
  pcall(print, "[luamod] " .. line)
  local file = io.open(initial_root .. "/luamod_lua.log", "a")
  if file then
    pcall(function() file:write(os.date("[%H:%M:%S] "), line, "\n") end)
    pcall(file.close, file)
  end
end
local function report_error(message) text_log("error", "[ExtBootstrap] " .. tostring(message)) end

local function read_file(path)
  local file = assert(io.open(path, "rb"))
  local text = file:read("a"); file:close()
  return text
end
local function copy(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}; if seen[value] then return seen[value] end
  local result = {}; seen[value] = result
  for key, item in pairs(value) do result[key] = copy(item, seen) end
  return result
end

-- ---------------------------------------------------------------- previous instance
local generation = 1
local handoff
local existing = rawget(_G, GLOBAL)
if existing ~= nil then
  assert(type(existing) == "table" and existing.owner == OWNER,
    "managed bootstrap owner mismatch; initialization refused")
  local ok, stopped, reason = xpcall(function() return existing:Shutdown() end, debug.traceback)
  if not ok or stopped ~= true then
    existing.last_error = "reload refused; previous cleanup is unconfirmed: " .. tostring(ok and reason or stopped)
    report_error(existing.last_error)
    -- The native loader re-runs Mods\mods\*.lua right after this file either way.
    if type(existing.legacy) == "table" and type(existing.legacy.Reset) == "function" then
      pcall(existing.legacy.Reset)
    end
    return existing
  end
  generation = (tonumber(existing.generation) or 1) + 1
  -- Selection that was requested when a cleanup failed; applied now that it is confirmed.
  handoff = existing.handoff_snapshot
end
assert(rawget(_G, "__EXT_LUA_ROOT") == nil, "unmanaged Lua initialization detected; restart the client")
for name in pairs(package.loaded) do
  assert(type(name) ~= "string" or name:sub(1, 4) ~= "ext.",
    "unmanaged ext modules detected; restart the client")
end

-- ---------------------------------------------------------------- beats
-- tolua-compatible Beat (CreateListener / AddListener / RemoveListener), driven by the
-- loader's LUAMOD_TICK. Listeners may add or remove listeners while being dispatched.
local function new_beat(name)
  local beat = { name = name, listeners = {}, count = 0, dirty = false }
  function beat:CreateListener(callback, target)
    assert(type(callback) == "function", "beat listener must be a function")
    return { callback = callback, target = target, beat = self, active = false }
  end
  function beat:AddListener(handle)
    if type(handle) ~= "table" or handle.beat ~= self or handle.active then return false end
    handle.active = true
    self.listeners[#self.listeners + 1] = handle
    self.count = self.count + 1
    return true
  end
  function beat:RemoveListener(handle)
    if type(handle) ~= "table" or handle.beat ~= self then return false end
    if handle.active then
      handle.active = false
      self.count = self.count - 1
      self.dirty = true
    end
    return true
  end
  function beat:Count() return self.count end
  function beat:Dispatch()
    local list = self.listeners
    for index = 1, #list do
      local handle = list[index]
      if handle.active then
        local ok, err
        if handle.target ~= nil then ok, err = xpcall(handle.callback, debug.traceback, handle.target)
        else ok, err = xpcall(handle.callback, debug.traceback) end
        if not ok then
          local now = os.time()
          if not handle.reported_at or now - handle.reported_at >= 10 then
            handle.reported_at = now
            report_error(self.name .. " listener failed: " .. tostring(err))
          end
        end
      end
    end
    if self.dirty then
      local kept = {}
      for _, handle in ipairs(self.listeners) do if handle.active then kept[#kept + 1] = handle end end
      self.listeners = kept; self.dirty = false
    end
  end
  return beat
end

-- ---------------------------------------------------------------- instance
local M = { owner = OWNER, version = VERSION, root = initial_root, generation = generation,
  phase = "prepared", initialized = false, transitioning = false, retired = false,
  owned_modules = {}, frame = 0 }
M.beats = { update = new_beat("UpdateBeat"), late = new_beat("LateUpdateBeat") }
M.TextLog = text_log

local REQUIRED = { "ext.loader", "ext.utils.lifecycle", "ext.utils.keyboard", "ext.utils.beat",
  "ext.activation.selection", "ext.services.host", "config.default.lua_catalog" }
local ROOT_GLOBALS = { "__EXT_ACTIVE_PROFILE", "__EXT_APPLIED_FILE_SELECTION",
  "__EXT_LOADING_FILE_SELECTION", "__EXT_LUA_MANAGER_DRAFT", "__EXT_LUA_MANAGER_MESSAGE",
  "__EXT_FILE_SELECTION_HEALTH", "__EXT_RELOADING", "__EXT_SERVICE_RELOAD_STATUS",
  "__EXT_PANEL_SESSION", "__EXT_INGAME_MENU_SESSION" }

local layout
local function initialize_layout(current)
  local definition = assert(load(read_file(current .. "/system/storage/layout.lua"),
    "@system/storage/layout.lua", "t", {}))()
  rawset(_G, "__EXT_LAYOUT", nil)
  return assert(load(read_file(current .. "/system/storage/code/paths.lua"),
    "@system/storage/code/paths.lua", "t"))().Initialize(current, definition)
end
local function validate_root(root)
  assert(root:match("^[A-Za-z]:/"), "Lua root must be an absolute local Windows path")
  assert(not root:match("/%.[%.]?/") and not root:match("/%.[%.]?$"), "relative root segments refused")
  local definition = layout.definition
  assert(type(definition) == "table" and definition.schema_version == 2, "Lua layout format is not supported")
  for _, required in ipairs(REQUIRED) do
    local name, visited = required, {}
    while definition.aliases[name] do
      assert(not visited[name], "layout alias cycle: " .. name)
      visited[name] = true; name = definition.aliases[name]
    end
    local entry = assert(definition.modules[name], "required module missing from layout: " .. name)
    assert(entry[1] == "production", "required module must belong to the Lua root: " .. name)
    local file = assert(io.open(root .. "/" .. entry[2], "rb"), "incomplete Lua root: " .. entry[2])
    file:close()
  end
end

-- Only names this root resolved are ever cleared; `config.*` modules of the game itself
-- (should it have any) are left alone.
local function owned(name)
  return type(name) == "string" and (name:sub(1, 4) == "ext." or name:sub(1, 12) == "ext_private."
    or M.owned_modules[name] == true)
end
function M:Owns(name) return owned(name) end
local function clear_packages()
  local names = {}
  for name in pairs(package.loaded) do if owned(name) then names[#names + 1] = name end end
  for _, name in ipairs(names) do package.loaded[name] = nil end
  M.owned_modules = {}
end
local function clear_root_globals()
  for _, name in ipairs(ROOT_GLOBALS) do rawset(_G, name, nil) end
end

local function searcher_count()
  local count = 0
  for _, searcher in ipairs(package.searchers) do if searcher == M.searcher then count = count + 1 end end
  return count
end
local function remove_searcher()
  for index = #package.searchers, 1, -1 do
    if package.searchers[index] == M.searcher then table.remove(package.searchers, index) end
  end
end
local function install_searcher()
  remove_searcher(); table.insert(package.searchers, 2, M.searcher)
end
M.searcher = function(name)
  local managed = name:sub(1, 4) == "ext." or name:sub(1, 12) == "ext_private."
  local config = name:sub(1, 7) == "config."
  if not managed and not config then return end
  local filename, alias = layout.Module(name)
  if alias then
    return function()
      if config then M.owned_modules[name] = true end
      return require(alias)
    end, "@alias:" .. name
  end
  if not filename then
    if config then return "\n\tno entry '" .. name .. "' in the managed Lua layout" end
    error("module absent from active Lua layout: " .. name)
  end
  return function(module_name, path)
    local text = read_file(path)
    if config then M.owned_modules[module_name] = true end
    local relative = path:sub(1, #M.root + 1) == M.root .. "/" and path:sub(#M.root + 2) or path
    return assert(load(text, "@" .. relative, "bt"))()
  end, filename
end

-- ---------------------------------------------------------------- tick and globals
local PUBLISHED = { UpdateBeat = "update", LateUpdateBeat = "late" }
local published = {}
local function publish_beats()
  for name, key in pairs(PUBLISHED) do
    if rawget(_G, name) == nil then
      rawset(_G, name, M.beats[key]); published[name] = M.beats[key]
    end
  end
end
local function unpublish_beats()
  for name, value in pairs(published) do
    if rawget(_G, name) == value then rawset(_G, name, nil) end
  end
  published = {}
end
local function install_tick()
  -- Not re-entrant: the tick may also be driven from Unity's per-frame callback when the
  -- loader stops calling it (ext.ui.remote_panel keeps it alive), and a game call made from
  -- inside a tick can land in the loader, which would start a second one.
  M.tick_guard = true
  M.tick = function()
    if rawget(_G, GLOBAL) ~= M or M.retired or M.ticking then return end
    M.ticking = true
    M.frame = M.frame + 1
    local ok, err = pcall(function()
      M.beats.update:Dispatch()
      M.beats.late:Dispatch()
    end)
    M.ticking = false
    if not ok then error(err, 0) end
  end
  rawset(_G, "LUAMOD_TICK", M.tick)
end
local function remove_tick()
  if rawget(_G, "LUAMOD_TICK") == M.tick then rawset(_G, "LUAMOD_TICK", nil) end
end

-- Bootstrap-owned so Mods\mods\*.lua registrations survive managed same-root reloads.
local function install_legacy()
  local ok, err = xpcall(function()
    local relative = "system/bootstrap/code/legacy_luamod.lua"
    local factory = assert(load(read_file(M.root .. "/" .. relative), "@" .. relative, "t"))()
    M.legacy = factory.Install({ root = M.root, beat = M.beats.update, log = text_log, version = VERSION })
  end, debug.traceback)
  if not ok then report_error("legacy LUAMOD API unavailable: " .. tostring(err)) end
end
local function remove_legacy()
  if not M.legacy then return end
  assert(M.legacy.Remove() ~= false, "legacy listener removal not confirmed")
  M.legacy = nil
end

-- ---------------------------------------------------------------- load / stop
local function load_current(snapshot, persist)
  M.phase = "loading"
  M.last_reload = nil
  require("ext.services.host").Start()
  local runtime_loader = require("ext.loader"); M.runtime_loader = runtime_loader
  local ok, report, err
  if snapshot then ok, report, err = runtime_loader:ReloadFiles(copy(snapshot), persist == true)
  else ok, report, err = runtime_loader:Reload() end
  local outcome = { requested_applied = ok ~= false, runtime_available = ok ~= false }
  if ok == false then
    local allowed_core
    local selection = package.loaded["ext.activation.selection"]
    if type(selection) == "table" and type(selection.Resolve) == "function" then
      local protected, blank = pcall(selection.Resolve, {}, {})
      if protected and type(blank) == "table" and type(blank.effective) == "table" then allowed_core = blank.effective end
    end
    local lifecycle = package.loaded["ext.utils.lifecycle"]
    local verified, active_report = false, nil
    if type(lifecycle) == "table" and type(lifecycle.Verify) == "function" and type(lifecycle.GetReport) == "function" then
      local protected, value = pcall(lifecycle.Verify)
      verified = protected and value == true
      local reported, value2 = pcall(lifecycle.GetReport)
      if reported then active_report = value2 end
    end
    outcome = require("ext.foundation.loading.outcome").Evaluate({
      requested_applied = false, report = report, active_report = active_report, verified = verified,
      health = rawget(_G, "__EXT_FILE_SELECTION_HEALTH"), selection = rawget(_G, "__EXT_APPLIED_FILE_SELECTION"),
      root = normalize(rawget(_G, "__EXT_LUA_ROOT")), expected_root = M.root, error = err, allowed_core = allowed_core })
  end
  M.load_outcome = outcome
  assert(outcome.runtime_available, err or "Lua loader reported failure")
  M.last_error = nil
  if not outcome.requested_applied then
    M.last_error = tostring(err or "requested selection failed; verified core-only fallback retained")
    report_error("requested selection failed; verified core-only fallback retained: " .. M.last_error)
  end
  M.initialized = true; M.phase = "ready"
  if outcome.requested_applied then
    text_log("info", string.format("successful loaded! (bootstrap %s, generation %d)", VERSION, M.generation))
  end
end
local function stop_current()
  if M.runtime_loader then
    local unloaded, reason = M.runtime_loader:Unload()
    if unloaded == false then error(reason or "Lua root unload reported failure") end
  end
  local host = package.loaded["ext.services.host"]
  if host then
    assert(type(host.Stop) == "function", "service host has no root-exit Stop")
    local stopped, stop_error = host.Stop()
    assert(stopped ~= false, stop_error or "service stop reported failure")
    if type(host.ListenerCount) == "function" then assert(host.ListenerCount() == 0, "service host listener remained") end
  end
  M.runtime_loader = nil
  M.initialized = false
  clear_packages(); clear_root_globals(); remove_searcher()
  return true
end

function M:GetStatus()
  return { root = self.root, generation = self.generation, version = VERSION, phase = self.phase,
    initialized = self.initialized, retired = self.retired, searchers = searcher_count(),
    update_listeners = self.beats.update:Count(), late_listeners = self.beats.late:Count(),
    frame = self.frame, legacy_installed = self.legacy ~= nil, last_error = self.last_error,
    host_settled = self.host_settled == true,
    initial_requested_applied = self.load_outcome and self.load_outcome.requested_applied,
    initial_runtime_available = self.load_outcome and self.load_outcome.runtime_available,
    initial_recovery = self.load_outcome and self.load_outcome.recovery,
    initial_error = self.load_outcome and self.load_outcome.error }
end

-- Retires this instance. Nothing is released until every owned cleanup is confirmed;
-- on failure the instance stays registered so its pending owners remain reachable and
-- the next F8 retries.
function M:Shutdown()
  if self.retired then return true end
  self.transitioning = true
  local previous_phase = self.phase
  self.phase = "stopping"
  local ok, stopped, reason = xpcall(function()
    local health = rawget(_G, "__EXT_FILE_SELECTION_HEALTH")
    if self.runtime_loader and type(health) == "table" and health.state == "degraded" then
      local cleaned, _, why = self.runtime_loader:RetryCleanup()
      if not cleaned then return false, why or "previous cleanup is still pending" end
      self.handoff_snapshot = copy(health.recovery_snapshot)
    end
    return stop_current()
  end, debug.traceback)
  if not ok or stopped ~= true then
    self.transitioning = false
    self.phase = previous_phase == "ready" and "cleanup_failed" or previous_phase
    self.last_error = tostring(ok and reason or stopped)
    return false, self.last_error
  end
  local released, release_error = xpcall(function()
    if self.starter then
      assert(self.beats.update:RemoveListener(self.starter) ~= false, "start listener removal not confirmed")
      self.starter = nil
    end
    remove_legacy(); remove_tick(); unpublish_beats()
  end, debug.traceback)
  if not released then
    self.transitioning = false; self.phase = "cleanup_failed"; self.last_error = tostring(release_error)
    return false, self.last_error
  end
  rawset(_G, "__EXT_LAYOUT", nil); rawset(_G, "__EXT_LUA_ROOT", nil); rawset(_G, GLOBAL, nil)
  self.retired = true; self.transitioning = false; self.phase = "retired"
  return true
end

-- ---------------------------------------------------------------- start
-- The native loader runs this file as soon as the `CS` global exists, which is INSIDE
-- the game's `new XLua.LuaEnv()` (its built-in "Init" chunk), before xLua has registered
-- the generated type wrappers. Any CS.<type> access in that window makes xLua bind the
-- type through its (stripped) reflection path and remember that broken binding for the
-- whole VM - the game's own Lua then finds an empty type. So on a cold start nothing
-- but plain Lua runs here, and the managed load waits START_TICKS loader ticks (the
-- loader ticks at most every 16 ms, so that is about 1.5 s after the VM appeared).
local START_TICKS = 90
local function start()
  local ok, err = xpcall(function()
    local valid = type(handoff) == "table" and type(handoff.explicit) == "table"
    return load_current(valid and handoff or nil, valid)
  end, debug.traceback)
  if ok then return true end
  local protected, stopped, reason = xpcall(stop_current, debug.traceback)
  local cleaned = protected and stopped == true
  local cleanup_error = protected and reason or stopped
  install_searcher()
  M.initialized = false; M.phase = "cold_init_failed"
  M.last_cleanup_confirmed = cleaned
  M.last_error = tostring(err) .. (cleaned and "" or "\ncleanup failed: " .. tostring(cleanup_error))
  report_error("cold initialization failed: " .. M.last_error)
  return false, M.last_error
end

rawset(_G, GLOBAL, M); rawset(_G, "__EXT_LUA_ROOT", initial_root)
publish_beats(); install_tick(); install_legacy()

layout = initialize_layout(initial_root)
validate_root(initial_root)
install_searcher()

-- An F8 reload of a running instance happens long after the VM was built: load now.
-- A cold start (or a reload of an instance that never got to load) waits.
if existing ~= nil and existing.host_settled == true then
  M.host_settled = true
  local started, start_error = start()
  if not started then error(start_error, 0) end
else
  M.phase = "waiting_for_host"
  local scheduled_frame = M.frame
  M.starter = M.beats.update:CreateListener(function()
    if M.frame - scheduled_frame < START_TICKS then return end
    M.beats.update:RemoveListener(M.starter); M.starter = nil
    M.host_settled = true
    start()
  end, nil)
  M.beats.update:AddListener(M.starter)
  text_log("info", string.format("bootstrap %s waiting %d ticks for the host VM to finish starting", VERSION, START_TICKS))
end
return M
