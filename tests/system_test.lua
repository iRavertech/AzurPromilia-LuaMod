-- Behavioural tests of the managed Lua root. Executed by run_tests.py inside a plain
-- Lua 5.3 state with a stub CS table; mimics what the native loader does (run main.lua,
-- run Mods\mods\*.lua, call LUAMOD_TICK every frame, re-run everything on F8).
local ROOT = assert(LUA_MOD_DIR)
local ROOTN = (ROOT:gsub("\\", "/"))
local failures, passed = {}, 0
local function check(name, condition, detail)
  if condition then
    passed = passed + 1
    print("  ok    " .. name)
  else
    failures[#failures + 1] = name
    print("  FAIL  " .. name .. (detail ~= nil and ("  -> " .. tostring(detail)) or ""))
  end
end
local function section(title) print("== " .. title) end
local function read(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local text = file:read("a"); file:close()
  return text
end
local function count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end

-- ---------------------------------------------------------------- stubs and fixtures
local keys_down, keys_held = {}, {}
local time = { realtimeSinceStartup = 0 }
local cs_real = { VERSION = "stub", UnityEngine = {
  Time = time,
  KeyCode = setmetatable({}, { __index = function(_, name) return name end }),
  Input = {
    GetKeyDown = function(code) return keys_down[code] == true end,
    GetKey = function(code) return keys_held[code] == true end,
    GetKeyUp = function() return false end,
  },
} }
-- Every read of CS.<x> is counted: in the real client a type access while the game's
-- LuaEnv constructor is still running breaks that type for the whole VM.
local cs_reads = 0
CS = setmetatable({}, { __index = function(_, key) cs_reads = cs_reads + 1; return cs_real[key] end })
TEST_STATE = {}
TEST_TARGET = { greet = function() return "original" end, other = function() return "other" end }
TEST_GLOBAL_FN = function() return "original" end
local original_other = TEST_TARGET.other
local initial_searchers = #package.searchers

local function tick(frames)
  for _ = 1, frames or 1 do
    time.realtimeSinceStartup = time.realtimeSinceStartup + 1 / 60
    LUAMOD_TICK()
  end
end
local function run_chunk(path)
  local chunk, err = loadfile(path)
  if not chunk then return false, err end
  return pcall(chunk)
end
-- What the native loader does on first sight of the VM and on every F8.
local function run_pack()
  local main_ok, main_result = run_chunk(ROOT .. "\\main.lua")
  local legacy_ok, legacy_error = run_chunk(ROOT .. "\\mods\\00_legacy_fixture.lua")
  return main_ok, main_result, legacy_ok, legacy_error
end
local function bootstrap() return rawget(_G, "__EXT_MANAGED_BOOTSTRAP") end
local function selection() return require("ext.activation.selection") end
local function health() return rawget(_G, "__EXT_FILE_SELECTION_HEALTH") or {} end
local function settings()
  local text = read(ROOTN .. "/data/system/config/settings/lua_enabled.json")
  return text and require("ext.utils.json").decode(text) or nil
end
local function has(list, value)
  for _, item in ipairs(list or {}) do if item == value then return true end end
  return false
end
local function apply(name, enabled)
  local ok, err = selection().SetFile(name, enabled)
  tick(15)
  return ok, err
end

-- ---------------------------------------------------------------- 1. cold start
section("cold start")
local main_ok, main_result, legacy_ok, legacy_error = run_pack()
check("main.lua runs", main_ok, main_result)
check("legacy mods/*.lua runs", legacy_ok, legacy_error)
local B = bootstrap()
check("bootstrap registered", type(B) == "table" and B == main_result)
check("managed load deferred on a cold start", B:GetStatus().phase == "waiting_for_host"
  and B:GetStatus().host_settled == false and package.loaded["ext.loader"] == nil, B:GetStatus().phase)
check("legacy API available immediately", type(LUAMOD) == "table" and type(rawget(_G, "LUAMOD_TICK")) == "function")
tick(89)
check("no CS access while the host VM is still starting", cs_reads == 0
  and B:GetStatus().phase == "waiting_for_host", cs_reads)
tick(1)
local status = B:GetStatus()
check("phase ready after the wait", status.phase == "ready" and status.initialized == true
  and status.host_settled == true, tostring(status.phase) .. " " .. tostring(status.last_error))
check("requested selection applied", status.initial_requested_applied == true, status.initial_error)
check("one searcher installed", status.searchers == 1 and #package.searchers == initial_searchers + 1)
check("generation 1", status.generation == 1)
check("LUAMOD_TICK installed", type(rawget(_G, "LUAMOD_TICK")) == "function")
check("UpdateBeat published", rawget(_G, "UpdateBeat") == B.beats.update and rawget(_G, "LateUpdateBeat") == B.beats.late)
check("health ready", health().state == "ready", health().state)
local applied = selection().Applied()
check("core modules effective", applied.effective["ext.utils.lifecycle"] and applied.effective["ext.utils.keyboard"]
  and applied.effective["ext.ui.feature_registry"] and applied.effective["ext.ui.navigation_model"]
  and applied.effective["ext.ui.options"])
check("no optional module enabled", #applied.explicit == 0)
check("dependency order", applied.order[1] == "ext.utils.lifecycle"
  and has(applied.order, "ext.ui.navigation_model"))
local saved = settings()
check("default settings file seeded", type(saved) == "table" and saved.schema_version == 2 and #saved.explicit == 0)
check("service host listening", require("ext.services.host").ListenerCount() == 1)
tick(30)
local day_log = read(ROOTN .. "/data/system/services/logs/" .. os.date("%Y-%m-%d") .. ".jsonl")
check("structured log written", day_log ~= nil and day_log:find("Lua 勾选已应用", 1, true) ~= nil)
local text_log = read(ROOTN .. "/luamod_lua.log") or ""
check("text log mirrors", text_log:find("successful loaded!", 1, true) ~= nil and text_log:find("Lua 勾选已应用", 1, true) ~= nil)
check("startup diagnostics written", read(ROOTN .. "/data/system/services/state/loader_startup.json") ~= nil
  and read(ROOTN .. "/data/system/services/state/services_startup.json") ~= nil)

-- ---------------------------------------------------------------- 2. legacy API
section("legacy LUAMOD API")
check("LUAMOD table", type(LUAMOD) == "table" and type(LUAMOD.register_tick) == "function"
  and type(LUAMOD.on_hotkey) == "function" and type(LUAMOD.log) == "function" and type(LUAMOD.cs_ready) == "function")
check("costume.cfg parsed", type(LUAMOD.cfg) == "table" and LUAMOD.cfg.costume_type ~= nil)
check("legacy mod registered its tick", #LUAMOD.ticks == 1 and TEST_STATE.legacy_runs == 1
  and (TEST_STATE.legacy_fixture_ticks or 0) >= 30, TEST_STATE.legacy_fixture_ticks)
local legacy_ticks, hotkey_hits = 0, 0
LUAMOD.register_tick(function() legacy_ticks = legacy_ticks + 1 end)
LUAMOD.on_hotkey("costume_next", function() hotkey_hits = hotkey_hits + 1 end)
tick(60)
check("legacy tick dispatched", legacy_ticks == 60, legacy_ticks)
keys_down.F7 = true; tick(1); keys_down.F7 = nil; tick(1)
check("legacy hotkey dispatched once", hotkey_hits == 1, hotkey_hits)
check("LUAMOD_TICK_COUNT maintained", (rawget(_G, "LUAMOD_TICK_COUNT") or 0) > 60)

-- ---------------------------------------------------------------- 3. enable a module
section("enable a module")
local queued, queue_error = selection().SetFile("ext.test.sample", true)
check("change queued", queued == true and selection().Pending() == true, queue_error)
tick(15)
check("queue applied", selection().Pending() == false and rawget(_G, "__EXT_LUA_MANAGER_MESSAGE") == "已应用",
  rawget(_G, "__EXT_LUA_MANAGER_MESSAGE"))
check("module and prerequisite effective", selection().IsEffective("ext.test.sample") and selection().IsEffective("ext.test.helper"))
check("module body ran once", TEST_STATE.sample_loaded == 1 and TEST_STATE.helper_value == 7, TEST_STATE.sample_loaded)
check("explicit hook active", TEST_TARGET.greet() == "hooked")
check("implicit global hook captured", TEST_GLOBAL_FN() == "replaced"
  and require("ext.utils.lifecycle").GetReport().activeHooks == 2, require("ext.utils.lifecycle").GetReport().activeHooks)
check("selection persisted", has(settings().explicit, "ext.test.sample"))
check("helper is not ticked on its own", select(1, selection().SetFile("ext.test.helper", true)) == false)
check("legacy registrations survive a managed reload", #LUAMOD.ticks == 2)
check("directory state", selection().DirectoryState("features/utilities/diagnostics/code/test_fixtures") == "mixed")

-- ---------------------------------------------------------------- 4. options
section("options")
package.loaded["ext.ui.feature_menu"] = { OptionBindings = function() return {
  sample_switch = { module = "ext.test.sample", label = "sample switch",
    get = function(m) return m.IsEnabled() end, set = function(m, v) return m.SetEnabled(v) end } } end }
local option_ok, option_error = selection().SetOption("sample_switch", true)
check("option applied", option_ok == true and package.loaded["ext.test.sample"].IsEnabled() == true, option_error)
check("option persisted", settings().options.sample_switch == true)
check("unknown option refused", select(1, selection().SetOption("nope", true)) == false)
check("presentation text", require("ext.ui.options").Presentation("sample_switch", true) == "sample switch：开")

-- ---------------------------------------------------------------- 5. F8 reload
section("F8 full reload")
local listeners_before = B:GetStatus().update_listeners
main_ok, main_result, legacy_ok = run_pack()
local B2 = bootstrap()
check("reload ok", main_ok and legacy_ok, main_result)
check("new instance, old one retired", B2 ~= B and B.retired == true and B2.generation == 2)
check("ready after reload", B2:GetStatus().phase == "ready" and health().state == "ready", B2:GetStatus().last_error)
check("searcher not duplicated", B2:GetStatus().searchers == 1 and #package.searchers == initial_searchers + 1)
check("no listener leak", B2:GetStatus().update_listeners == listeners_before and B.beats.update:Count() == 0,
  B2:GetStatus().update_listeners .. " vs " .. listeners_before)
check("module unloaded then loaded again", TEST_STATE.sample_loaded == 2 and TEST_STATE.sample_cleaned == 1)
check("hooks active again", TEST_TARGET.greet() == "hooked" and TEST_GLOBAL_FN() == "replaced")
check("legacy registry is fresh", #LUAMOD.ticks == 1)
check("beats republished", rawget(_G, "UpdateBeat") == B2.beats.update)
B = B2

-- ---------------------------------------------------------------- 6. failing module
section("failing module rolls back")
apply("ext.test.broken", true)
check("failure reported", rawget(_G, "__EXT_LUA_MANAGER_MESSAGE") == "应用失败，请查看日志", rawget(_G, "__EXT_LUA_MANAGER_MESSAGE"))
check("previous selection restored", health().state == "ready" and selection().IsEffective("ext.test.sample")
  and not selection().IsEffective("ext.test.broken"), health().state)
check("partial hook of the failed module undone", TEST_TARGET.other == original_other)
check("previous module reloaded", TEST_STATE.sample_loaded == 3 and TEST_TARGET.greet() == "hooked", TEST_STATE.sample_loaded)
check("failed choice not persisted", not has(settings().explicit, "ext.test.broken") and has(settings().explicit, "ext.test.sample"))
check("unknown module refused", select(1, selection().SetFile("ext.test.missing", true)) == false)
check("bootstrap still ready", B:GetStatus().phase == "ready" and B.last_reload.requested_applied == false)

-- ---------------------------------------------------------------- 7. disable
section("disable a module")
apply("ext.test.sample", false)
check("module no longer effective", not selection().IsEffective("ext.test.sample") and not selection().IsEffective("ext.test.helper"))
check("hooks restored", TEST_TARGET.greet() == "original" and TEST_GLOBAL_FN() == "original")
check("cleanup ran", TEST_STATE.sample_cleaned == 3, TEST_STATE.sample_cleaned)
check("module evicted", package.loaded["ext.test.sample"] == nil)
check("selection persisted empty", #settings().explicit == 0)

-- ---------------------------------------------------------------- 8. cleanup failure
section("cleanup failure -> degraded -> recovery")
apply("ext.test.sticky", true)
check("sticky enabled", selection().IsEffective("ext.test.sticky") and TEST_STATE.sticky_loaded == 1)
TEST_STATE.sticky_fail = true
apply("ext.test.sticky", false)
check("degraded state", health().state == "degraded", health().state)
check("applied selection emptied", next(rawget(_G, "__EXT_APPLIED_FILE_SELECTION").effective) == nil)
check("pending owner reported", require("ext.utils.lifecycle").GetReport().pending_cleanup_count == 1)
check("further changes refused while degraded",
  select(1, require("ext.loader"):ReloadFiles({ explicit = {}, options = {} }, false)) == false)
main_ok, main_result = run_pack()
check("F8 refused while cleanup fails", main_ok and bootstrap() == B and B.retired == false
  and tostring(B.last_error):find("reload refused", 1, true) ~= nil, B.last_error)
check("legacy registry reset on refusal", #LUAMOD.ticks == 1)
TEST_STATE.sticky_fail = false
main_ok, main_result = run_pack()
local B3 = bootstrap()
check("F8 succeeds after the cause is fixed", main_ok and B3 ~= B and B3.generation == B.generation + 1, main_result)
check("ready again", B3:GetStatus().phase == "ready" and health().state == "ready", B3:GetStatus().last_error)
check("pending cleanup completed", TEST_STATE.sticky_cleaned == 1)
check("requested (empty) selection honoured and saved", not selection().IsEffective("ext.test.sticky")
  and #settings().explicit == 0 and TEST_STATE.sticky_loaded == 1)
B = B3

-- ---------------------------------------------------------------- 9. environment feature
section("diagnostics feature")
apply("ext.diagnostics.environment", true)
check("feature enabled", selection().IsEffective("ext.diagnostics.environment")
  and selection().IsEffective("ext.foundation.lifecycle.listener"))
check("waits before probing", require("ext.diagnostics.environment").GetStatus().state == "waiting")
tick(150)
local environment = require("ext.diagnostics.environment").GetStatus()
check("probe finished", environment.state == "done" and environment.saved == true, environment.error or environment.save_error)
local report_text = read(ROOTN .. "/data/features/utilities/diagnostics/state/environment_report.json")
local report = report_text and require("ext.utils.json").decode(report_text)
check("report written", type(report) == "table" and report.types["UnityEngine.Time"].reachable == true
  and report.types["UnityEngine.UI.Text"].reachable == false and report.keyboard_available == true)
local registry = require("ext.ui.feature_registry")
check("page offered only when enabled", registry.PageAvailable("diagnostics", selection().HasAny) == true)
local rows = require("ext.ui.navigation_model").Rows(function(page) return registry.PageAvailable(page, selection().HasAny) end,
  "diagnostics", {}, nil)
check("navigation rows", #rows == 4 and rows[1].id == "system" and rows[1].branch and rows[1].open == false
  and rows[2].id == "advanced" and rows[2].open == true and rows[3].page == "probe"
  and rows[4].page == "diagnostics", #rows)
apply("ext.diagnostics.environment", false)
check("page hidden when disabled", registry.PageAvailable("diagnostics", selection().HasAny) == false)
-- four listeners stay: service host, legacy LUAMOD API, panel bridge, in-game menu
check("probe listener removed", B:GetStatus().update_listeners == 4, B:GetStatus().update_listeners)

-- ---------------------------------------------------------------- 10. dance entry
section("dance entry")
local function press(key, modifiers)
  for _, name in ipairs(modifiers or {}) do keys_held[name] = true end
  keys_down[key] = true; tick(1); keys_down[key] = nil
  for _, name in ipairs(modifiers or {}) do keys_held[name] = nil end
end
-- Stand-in for the game-specific playback adapter.
local fake = { begins = 0, ends = 0, end_pending = 0, available = true }
fake.adapter = {
  Available = function() if fake.available then return true end; return false, "fake offline" end,
  Begin = function(entry, member, options)
    fake.begins = fake.begins + 1
    fake.handle = { key = entry.key, member = member, loading = 2, updates = 0, clip = entry.declaration.clip,
      options = options }
    fake.handles = fake.handles or {}
    fake.handles[member] = fake.handle
    return fake.handle
  end,
  Update = function(handle, seconds, paused)
    handle.updates = handle.updates + 1; handle.seconds = seconds; handle.paused = paused
    if handle.loading > 0 then handle.loading = handle.loading - 1; return "loading" end
    return "playing"
  end,
  End = function(handle)
    if fake.end_pending > 0 then fake.end_pending = fake.end_pending - 1; return false, "restoring" end
    handle.ended = true; fake.ends = fake.ends + 1
    return true
  end,
}
local function dance() return require("ext.dances.dance_cast") end
local function dances() return require("ext.dances.registry") end
local function connect() return require("ext.dances.backend").Configure(fake.adapter) end
local function dance_page() return registry.PageAvailable("dance", selection().HasAny) end

check("page hidden while the entry is off", dance_page() == false)
apply("ext.dances.dance_cast", true)
check("entry and prerequisites effective", selection().IsEffective("ext.dances.dance_cast")
  and selection().IsEffective("ext.dances.registry") and selection().IsEffective("ext.dances.packages")
  and selection().IsEffective("ext.dances.backend") and selection().IsEffective("config.default.local_dances"))
check("page offered", dance_page() == true)
rows = require("ext.ui.navigation_model").Rows(function(page) return registry.PageAvailable(page, selection().HasAny) end,
  "dance", {}, nil)
check("navigation rows", #rows == 4 and rows[2].id == "dance" and rows[2].branch and rows[3].page == "dance"
  and rows[4].id == "advanced" and rows[4].open == false, #rows)
local list = dances().List()
-- The shipped tree brings its own songs; the fixtures add demo (2 entries) and second (1).
local SHIPPED = 0
for _, row in ipairs(list) do
  if not row.key:match("^demo:") and not row.key:match("^second:") then SHIPPED = SHIPPED + 1 end
end
check("entries come from song packages", #list == 3 + SHIPPED and SHIPPED >= 1
  and list[#list].key == "test_motion:sway"
  and list[1].key == "demo:main" and list[2].key == "demo:loop"
  and list[3].key == "second:only" and list[1].song_name == "Demo Song", #list)
check("invalid package reported, not listed", type(require("ext.dances.packages").Errors().badpack) == "string")
local entry_status = dance().GetStatus()
check("entry status without a backend", entry_status.entries == 3 + SHIPPED and entry_status.selected == "demo:main"
  and entry_status.state == "idle" and entry_status.backend_available == false
  and type(entry_status.backend_reason) == "string" and entry_status.hotkeys.toggle == "F5"
  and entry_status.hotkeys.next == "LeftControl+F5", entry_status.backend_reason)
press("F5")
check("play refused without a backend", dances().MemberState() == "idle" and fake.begins == 0
  and dance().GetStatus().last_message:find("舞蹈未开始", 1, true) ~= nil, dance().GetStatus().last_message)
check("bad adapter rejected", pcall(require("ext.dances.backend").Configure, { Begin = function() end }) == false)

connect()
check("backend connected", dance().GetStatus().backend_available == true)
fake.available = false
check("backend can report itself unavailable", select(1, dance().Play()) == false and fake.begins == 0)
fake.available = true
press("F5")
check("hotkey starts the selected dance", dances().MemberState() == "loading" and fake.begins == 1
  and fake.handle.clip == "demo_main" and TEST_STATE.dance_controller.loads == 1
  and TEST_STATE.dance_controller.starts == 1 and TEST_STATE.dance_controller.last_key == "demo:main", dances().MemberState())
tick(3)
check("session playing", dances().MemberState() == "playing" and dances().GetStatus().active_sessions == 1
  and dances().GetStatus().pending == 0)
tick(12)
local position = dances().GetPlayback()
check("clock advances", position.time > 0.15 and position.time < 0.25
  and math.abs(fake.handle.seconds - position.time) < 0.02, position.time)
check("pause", dance().SetPaused(true) == true)
tick(10)
check("paused dance holds its time", math.abs(dances().GetPlayback().time - position.time) < 1e-6
  and dances().MemberState() == "paused" and fake.handle.paused == true)
dance().SetPaused(false)
check("seek", dance().SeekNormalized(0.5) == true and math.abs(dances().GetPlayback().time - 0.5) < 1e-6)
tick(40)
check("dance finishes by itself", dances().MemberState() == "idle" and fake.ends == 1 and fake.handle.ended == true
  and TEST_STATE.dance_controller.stops == 1 and TEST_STATE.dance_controller.last_reason == "finished",
  dances().MemberState())
check("entry reports the end", dance().GetStatus().last_message == "舞蹈结束", dance().GetStatus().last_message)
check("song controller ticked", TEST_STATE.dance_controller.ticks > 20)

press("F5", { "LeftControl" })
check("next selects without playing", dance().GetStatus().selected == "demo:loop" and dances().MemberState() == "idle"
  and fake.begins == 1, dance().GetStatus().selected)
check("selection saved", (read(ROOTN .. "/data/features/dance/playback/state/dance_cast.json") or ""):find('"demo:loop"', 1, true) ~= nil)
press("F5", { "LeftShift" })
check("previous selects", dance().GetStatus().selected == "demo:main")
press("F5", { "LeftControl" })
press("F5")
tick(93)
local looping = dances().GetPlayback()
check("looping dance keeps playing", dances().MemberState() == "playing" and looping.loop == true
  and looping.time < 0.5 and fake.handle.key == "demo:loop", looping.time)
fake.end_pending = 2
press("F5")
check("stop waits for the backend", dances().MemberState() == "stopping" and fake.ends == 1, dances().MemberState())
check("no new dance while stopping", select(1, dance().Play("second:only")) == false and fake.begins == 2)
tick(30)
check("stop completes after retries", dances().MemberState() == "idle" and fake.ends == 2 and fake.end_pending == 0
  and dance().GetStatus().last_message == "舞蹈已停止", dance().GetStatus().last_message)

press("F5"); tick(3)
check("direct play replaces the running dance", select(1, dance().Play("second:only")) == true and fake.ends == 3
  and fake.begins == 4 and fake.handle.key == "second:only")
check("unknown dance refused", select(1, dance().Play("nope:x")) == false and fake.begins == 4)
local dance_packages = require("ext.dances.packages")
dance().Play("demo:loop"); tick(3)
local unloaded_package, package_error = dance_packages.Unload("demo")
check("package unload stops its dance", unloaded_package == true and dances().MemberState() == "idle"
  and #dances().List() == 1 + SHIPPED and TEST_STATE.dance_controller.cleaned == 1 and package.loaded["ext.dances.demo"] == nil,
  package_error)
check("entry falls back to a remaining dance", dance().GetStatus().selected == "second:only")
local loaded_package, load_error = dance_packages.Load("demo")
check("package load restores entries", loaded_package == true and #dances().List() == 3 + SHIPPED
  and TEST_STATE.dance_controller.loads == 2, load_error)
local layout_modules = require("ext.utils.paths").definition.modules
layout_modules["ext.dances.clash_package"] = { "production", "features/dance/songs/clash/code/package.lua" }
dance_packages.Refresh()
check("duplicate resource bundle refused", (dance_packages.Errors().clash or ""):find("已占用", 1, true) ~= nil
  and #dances().List() == 3 + SHIPPED, dance_packages.Errors().clash)
layout_modules["ext.dances.clash_package"] = nil

dance().Play("demo:loop"); tick(3)
local ends_before = fake.ends
main_ok, main_result = run_pack()
B = bootstrap()
check("F8 stops the dance and brings the entry back", main_ok and fake.ends == ends_before + 1
  and selection().IsEffective("ext.dances.dance_cast") and dances().MemberState() == "idle"
  and dance().GetStatus().selected == "demo:loop" and health().state == "ready", main_result)
check("adapter must be reconnected by its module after a reload", dance().GetStatus().backend_available == false)

connect()
dance().Play("demo:main"); tick(3)
ends_before = fake.ends
apply("ext.dances.dance_cast", false)
check("disabling the entry stops the dance", fake.ends == ends_before + 1 and health().state == "ready"
  and not selection().IsEffective("ext.dances.registry") and package.loaded["ext.dances.registry"] == nil, health().state)
check("dance listeners removed", B:GetStatus().update_listeners == 4, B:GetStatus().update_listeners)

apply("ext.dances.dance_cast", true)
connect()
dance().Play("demo:loop"); tick(3)
fake.end_pending = 100000
apply("ext.dances.dance_cast", false)
check("unconfirmed stop blocks the unload", health().state == "degraded"
  and require("ext.utils.lifecycle").GetReport().pending_cleanup_count == 1, health().state)
fake.end_pending = 0
ends_before = fake.ends
main_ok, main_result = run_pack()
check("F8 completes the stop, then reloads", main_ok and bootstrap() ~= B and health().state == "ready"
  and fake.ends == ends_before + 1 and not selection().IsEffective("ext.dances.dance_cast"), main_result)
B = bootstrap()

-- ---------------------------------------------------------------- 10b. choreography
section("choreography")
do
  local function offered() return require("ext.ui.feature_registry").PageAvailable("choreography", selection().HasAny) end
  local function C() return require("ext.dances.choreography") end
  local function S() return require("ext.dances.stage") end
  local function invoke(action, argument) return require("ext.ui.feature_menu").Invoke("choreography", action, argument) end
  local function describe() return require("ext.ui.feature_menu").Describe("choreography") end
  local function mode() return require("ext.dances.choreography_page").View().mode end
  local function near(a, b) return type(a) == "number" and math.abs(a - b) < 1e-6 end
  local function action_of(content, id)
    for _, action in ipairs(content.actions) do if action.id == id then return action end end
  end
  local function register_group()
    require("ext.utils.paths").definition.modules["ext.dances.group_package"] =
      { "production", "features/dance/songs/group/code/package.lua" }
    require("ext.dances.packages").Refresh()
  end
  -- Stand-in for the game-specific actor adapter.
  local troupe = { acquired = 0, released = 0, release_pending = 0, handles = {},
    anchor = { x = 10, y = 1, z = 20, yaw = 90 } }
  troupe.adapter = {
    Available = function() return true end,
    Anchor = function() return troupe.anchor end,
    Roster = function()
      return { { id = "hero:1", name = "Alice", group = "角色" }, { id = "hero:2", name = "Bob" },
        { id = "player", name = "duplicate of the built-in entry" } }
    end,
    Acquire = function(actor, placement)
      if actor == troupe.refuse then return nil, "no model" end
      troupe.acquired = troupe.acquired + 1
      local handle = { actor = actor, placement = placement, loading = actor == "player" and 0 or 2 }
      troupe.handles[actor] = handle
      return handle
    end,
    Ready = function(handle)
      if handle.broken then return false, "load failed" end
      if handle.loading > 0 then handle.loading = handle.loading - 1; return nil end
      return true
    end,
    Release = function(handle)
      if troupe.release_pending > 0 then troupe.release_pending = troupe.release_pending - 1; return false, "leaving" end
      handle.released = true; troupe.released = troupe.released + 1
      return true
    end,
  }
  local function connect_all() connect(); require("ext.dances.actors").Configure(troupe.adapter) end

  check("page hidden while off", offered() == false)
  apply("ext.dances.dance_cast", true)
  apply("ext.dances.choreography_page", true)
  check("page and prerequisites effective", offered() and selection().IsEffective("ext.dances.stage")
    and selection().IsEffective("ext.dances.choreography") and selection().IsEffective("ext.dances.actors")
    and selection().IsEffective("ext.dances.registry"))

  -- formations (pure math)
  local line = C().Layout("line", 3, 2)
  check("line formation", near(line[1].x, -2) and near(line[2].x, 0) and near(line[3].x, 2) and near(line[2].z, 0))
  local two_rows = C().Layout("rows", 5, 1)
  check("two rows", near(two_rows[1].x, -1) and near(two_rows[3].x, 1) and near(two_rows[3].z, 0)
    and near(two_rows[4].x, -0.5) and near(two_rows[5].x, 0.5) and near(two_rows[5].z, -1))
  local wedge = C().Layout("wedge", 3, 1)
  check("wedge", near(wedge[1].x, 0) and near(wedge[1].z, 0) and near(wedge[2].x, -0.8) and near(wedge[3].x, 0.8)
    and near(wedge[3].z, -0.6))
  local arc = C().Layout("arc", 3, 1)
  check("arc", near(arc[1].z, 0) and near(arc[2].z, -0.6) and near(arc[3].x, 1))
  local column = C().Layout("column", 2, 1.5)
  check("column and spacing limits", near(column[2].z, -1.5) and near(column[2].x, 0)
    and near(C().Layout("line", 2, 100)[2].x, 2.5) and #C().Layout("line", 0, 1) == 0)
  local show = C().Place({ formation = "line", spacing = 2, slots = {
    { actor = "a", part = 1, custom = false, x = 0, z = 0, facing = 0, delay = 0 },
    { actor = "b", part = 1, custom = false, x = 0, z = 0, facing = 90, delay = 0 } } }, { x = 0, y = 3, z = 0, yaw = 0 })
  check("a cast without the player performs in front of them, facing back", near(show[1].x, 1) and near(show[1].z, 4)
    and near(show[2].x, -1) and near(show[2].z, 4) and near(show[1].yaw, 180) and near(show[2].yaw, 270)
    and near(show[1].y, 3), show[1].x)

  -- building a routine through the page, before any adapter exists
  register_group()
  check("parts of a dance", S().Parts("group:all") == 3 and S().Parts("demo:main") == 1
    and S().PartNames("group:all")[2] == "Left" and S().PartNames("demo:main")[1] == "分段 1")
  check("new routine opens its editor", invoke("new") == true and mode() == "edit" and #C().List() == 1)
  local id = C().List()[1].id
  local routine = C().Get(id)
  check("new routine starts with the player and the first dance", routine.entry == "demo:main" and #routine.slots == 1
    and routine.slots[1].actor == "player" and routine.formation == "line", routine.entry)
  check("cannot perform without the game adapters", type(S().Problem(routine)) == "string"
    and action_of(describe(), "play").enabled == false and select(1, S().Play(id)) == false)
  invoke("dance")
  check("dance picker lists every entry", mode() == "pick_dance" and #describe().items == 4 + SHIPPED, #describe().items)
  check("choose a dance", invoke("choose_dance", "group:all") == true and mode() == "edit"
    and C().Get(id).entry == "group:all" and select(1, invoke("choose_dance", "group:all")) == false)
  invoke("add")
  check("outside the game the picker still offers copies of the player, and says the list is partial",
    mode() == "pick_actor" and #describe().items == 5 and describe().items[1].label == "分身 1（当前角色的复制）"
    and table.concat(describe().status, "|"):find("角色列表不完整", 1, true) ~= nil, #describe().items)
  invoke("back")

  connect_all()
  invoke("add")
  check("character picker lists the roster once", #describe().items == 2 and describe().items[1].label == "Alice（角色）"
    and describe().items[2].label == "Bob", #describe().items)
  check("add two characters", invoke("choose_actor", "hero:1") == true and invoke("add") == true
    and invoke("choose_actor", "hero:2") == true and mode() == "edit")
  routine = C().Get(id)
  check("each new dancer takes the next part", #routine.slots == 3 and routine.slots[2].part == 2
    and routine.slots[3].part == 3 and routine.slots[3].actor_name == "Bob")
  check("a character dances once", select(1, C().AddSlot(id, "hero:1", "Alice", 3)) == false
    and select(1, C().SetSlotActor(id, 3, "player", "x")) == false)
  check("unknown character refused", invoke("add") == true and select(1, invoke("choose_actor", "hero:9")) == false
    and invoke("back") == true)
  local placed = C().Place(routine, troupe.anchor)
  check("the stage is laid out around the player", near(placed[1].x, 10) and near(placed[1].z, 20)
    and near(placed[2].x, 10) and near(placed[2].z, 18.5) and near(placed[3].z, 17) and near(placed[3].yaw, 90),
    placed[2].z)

  -- one dancer
  check("open a slot", invoke("slot", "2") == true and mode() == "slot" and select(1, invoke("slot", "9")) == false)
  invoke("right"); invoke("later"); invoke("turn_right")
  invoke("part"); invoke("part"); invoke("part")
  routine = C().Get(id)
  check("nudge, delay, turn, part", routine.slots[2].custom == true and near(routine.slots[2].x, 0.25)
    and near(routine.slots[2].delay, 0.25) and near(routine.slots[2].facing, 15) and routine.slots[2].part == 2,
    routine.slots[2].x)
  check("back to the formation keeps the delay", invoke("reset") == true and C().Get(id).slots[2].custom == false
    and near(C().Get(id).slots[2].facing, 0) and near(C().Get(id).slots[2].delay, 0.25))
  check("reorder", invoke("earlier") == true and C().Get(id).slots[1].actor == "hero:1"
    and invoke("next") == true and C().Get(id).slots[1].actor == "player"
    and require("ext.dances.choreography_page").View().slot == 2)
  invoke("back")
  check("formation cycles and resets", invoke("formation") == true and C().Get(id).formation == "rows")
  for _ = 2, #C().Formations() do invoke("formation") end
  check("the formation cycle comes back round", C().Get(id).formation == "line" and #C().Formations() == 6)
  local together = C().Layout("origin", 3, 2)
  check("a dance that carries its own places starts everybody from one point", #together == 3
    and together[1].x == 0 and together[3].x == 0 and together[3].z == 0)
  invoke("wider")
  check("spacing", near(C().Get(id).spacing, 1.6) and invoke("closer") == true and near(C().Get(id).spacing, 1.5))
  check("routine saved", (read(ROOTN .. "/data/features/dance/playback/state/dance_routines.json") or "")
    :find('"hero:2"', 1, true) ~= nil)

  -- performing
  local begins, ends = fake.begins, fake.ends
  check("perform: the cast is called first", invoke("play") == true and S().GetStatus().phase == "gathering"
    and troupe.acquired == 3 and fake.begins == begins and troupe.handles["hero:1"].placement.z == 18.5)
  tick(3)
  check("sessions start once everybody is on stage", S().GetStatus().phase == "performing" and fake.begins == begins + 3
    and fake.handles["stage:2"].options.part == 2 and fake.handles["stage:2"].options.actor == troupe.handles["hero:1"]
    and fake.handles["stage:1"].options.group == fake.handles["stage:3"].options.group
    and fake.handles["stage:3"].key == "group:all", S().GetStatus().phase)
  fake.handles["stage:3"].loading = 10
  tick(5)
  check("ready dancers wait for the slow one", dances().MemberState("stage:1") == "loading"
    and dances().GetPlayback("stage:1").time == 0 and fake.handles["stage:1"].seconds == 0)
  check("no edits during the performance", select(1, invoke("formation")) == false
    and select(1, dance().Play("demo:main")) == false)
  tick(12)
  local first, third = dances().GetPlayback("stage:1"), dances().GetPlayback("stage:3")
  check("the group starts on the same tick", dances().MemberState("stage:3") == "playing" and first.time > 0
    and first.time == third.time and dances().GetPlayback("stage:2").time == 0, first.time)
  tick(24)
  first = dances().GetPlayback("stage:1")
  check("a delayed dancer follows by its delay", near(first.time - dances().GetPlayback("stage:2").time, 0.25), first.time)
  S().SetPaused(true); tick(6)
  check("pause holds everybody", near(dances().GetPlayback("stage:1").time, first.time)
    and dances().MemberState("stage:2") == "paused" and S().GetStatus().paused == true)
  S().SetPaused(false)
  tick(100)
  check("the performance ends and the cast leaves", S().GetStatus().phase == "idle" and troupe.released == 3
    and fake.ends == ends + 3 and S().GetStatus().last_message == "演出结束" and dances().MemberState("stage:2") == "idle",
    S().GetStatus().phase)

  invoke("play"); tick(10)
  troupe.release_pending = 2
  check("stop waits until the cast is gone", invoke("play") == true and S().GetStatus().phase == "clearing"
    and select(1, S().Play(id)) == false, S().GetStatus().phase)
  tick(30)
  check("stop completes after retries", S().GetStatus().phase == "idle" and troupe.released == 6
    and S().GetStatus().last_message == "演出已停止", S().GetStatus().last_message)

  invoke("play"); tick(10)
  troupe.anchor = { x = 10, y = 1, z = 21.5, yaw = 90 }
  tick(40)
  check("a small step does not end the show", S().GetStatus().phase == "performing")
  troupe.anchor = { x = 14, y = 1, z = 20, yaw = 90 }
  tick(40)
  check("walking away ends a show the player is part of", S().GetStatus().phase == "idle" and troupe.released == 9
    and S().GetStatus().last_message:find("离开", 1, true) ~= nil, S().GetStatus().last_message)
  troupe.anchor = { x = 10, y = 1, z = 20, yaw = 90 }

  troupe.refuse = "hero:2"
  begins = fake.begins
  check("a character that cannot come on cancels the show", select(1, invoke("play")) == false
    and S().GetStatus().phase == "idle" and troupe.released == 11 and fake.begins == begins, troupe.released)
  troupe.refuse = nil
  invoke("play")
  troupe.handles["hero:1"].broken = true
  tick(4)
  check("a character that fails to load cancels the show", S().GetStatus().phase == "idle" and troupe.released == 14
    and fake.begins == begins, troupe.released)

  C().SetEntry(id, "second:only")
  check("a part the dance does not have blocks the show", (S().Problem(C().Get(id)) or ""):find("分段", 1, true) ~= nil
    and action_of(describe(), "play").enabled == false, S().Problem(C().Get(id)))
  C().SetEntry(id, "group:all")

  -- list view
  invoke("back")
  check("list view", mode() == "list" and #describe().items == 1 and describe().items[1].selected == true
    and action_of(describe(), "play").enabled == true)
  check("copy and delete", invoke("copy") == true and #C().List() == 2 and C().Selected().id ~= id
    and #C().Selected().slots == 3 and invoke("delete") == true and #C().List() == 1 and C().Selected().id == id)
  local dance_pages
  for _, category in ipairs(require("ext.ui.feature_menu").Snapshot().categories) do
    if category.id == "dance" then dance_pages = category.pages end
  end
  check("both dance pages in the menu", dance_pages ~= nil and #dance_pages == 2 and dance_pages[2].id == "choreography"
    and #dance_pages[2].actions == 7 and dance_pages[2].actions[6].id == "camera"
    and dance_pages[2].actions[1].group == "编舞" and dance_pages[2].actions[7].group == "伴随")

  -- reload in the middle of a performance
  invoke("play"); tick(10)
  local released_before, ends_before = troupe.released, fake.ends
  main_ok, main_result = run_pack()
  B = bootstrap()
  check("F8 ends the performance and keeps the routine", main_ok and health().state == "ready"
    and troupe.released == released_before + 3 and fake.ends == ends_before + 3 and #C().List() == 1
    and C().Selected().id == id and mode() == "list" and S().GetStatus().phase == "idle", main_result)
  check("a routine whose dance is not loaded says so", (S().Problem(C().Get(id)) or ""):find("舞蹈包未加载", 1, true) ~= nil,
    S().Problem(C().Get(id)))
  register_group(); connect_all()
  invoke("play"); tick(10)
  troupe.release_pending = 100000
  apply("ext.dances.choreography_page", false)
  check("a cast that will not leave blocks the unload", health().state == "degraded"
    and require("ext.utils.lifecycle").GetReport().pending_cleanup_count == 1, health().state)
  troupe.release_pending = 0
  main_ok, main_result = run_pack()
  B = bootstrap()
  check("F8 completes the clearing", main_ok and health().state == "ready" and troupe.released == released_before + 6
    and S().GetStatus().phase == "idle", main_result)
  apply("ext.dances.choreography_page", false)
  check("the page can be switched off on its own", health().state == "ready" and offered() == false
    and not selection().IsEffective("ext.dances.stage") and selection().IsEffective("ext.dances.registry"), health().state)
  apply("ext.dances.dance_cast", false)
  check("choreography leaves nothing behind", package.loaded["ext.dances.stage"] == nil
    and package.loaded["ext.dances.choreography"] == nil and package.loaded["ext.dances.registry"] == nil
    and B:GetStatus().update_listeners == 4 and offered() == false, B:GetStatus().update_listeners)
  require("ext.utils.paths").definition.modules["ext.dances.group_package"] = nil
end

-- ---------------------------------------------------------------- 10c. venue finder, markers, toolkit
section("venue finder and toolkit")
do
  local function V() return require("ext.dances.venue") end
  local function invoke(page, action, argument) return require("ext.ui.feature_menu").Invoke(page, action, argument) end
  local function describe(page) return require("ext.ui.feature_menu").Describe(page) end
  local function status_text(page) return table.concat(describe(page).status, "|") end
  local function near(a, b, tolerance) return type(a) == "number" and math.abs(a - b) < (tolerance or 1e-6) end
  local function offered(page) return require("ext.ui.feature_registry").PageAvailable(page, selection().HasAny) end
  -- A slope west of x = 10, a flat terrace (height 12) east of it, nothing north of z = 50.
  local land = { hero = { x = 0, y = 10, z = 0, yaw = 0 }, scene = "Main", rays = 0 }
  land.adapter = {
    Available = function() if land.offline then return false, "not in the world" end; return true end,
    Hero = function() return land.hero end,
    Scene = function() return land.scene end,
    Ground = function(x, _, z)
      land.rays = land.rays + 1
      if land.rough then return 10 + (x + z) * 0.3 end
      if z > 50 then return nil end
      if x < 10 then return 10 + x * 0.2 end
      return 12
    end,
  }
  local screen = { opens = 0, closes = 0, last = {} }
  screen.surface = {
    Available = function() return true end,
    Open = function() screen.opens = screen.opens + 1; return { id = screen.opens } end,
    Close = function() screen.closes = screen.closes + 1; return true end,
    Update = function(_, list) screen.last = list end,
  }
  local lens = { captures = {}, ui = true }
  lens.surface = {
    Capture = function(path, scale)
      lens.captures[#lens.captures + 1] = { path = path, scale = scale, ui = lens.ui,
        panel = require("ext.ui.remote_panel").IsVisible() }
    end,
    SetGameUi = function(visible)
      if lens.fail then return false, "no camera" end
      lens.ui = visible
      return true
    end,
    Frames = function() lens.frames = (lens.frames or 0) + 2; return lens.frames end,
  }
  local function plug()
    V().Configure(land.adapter)
    require("ext.ui.world_markers").Configure(screen.surface)
    require("ext.tools.toolkit").Configure(lens.surface)
  end

  check("pages hidden while off", offered("venue") == false and offered("toolkit") == false)
  apply("ext.dances.venue_page", true)
  apply("ext.tools.toolkit", true)
  check("pages offered, the choreography page is not needed", offered("venue") and offered("toolkit")
    and selection().IsEffective("ext.dances.venue") and selection().IsEffective("ext.ui.world_markers")
    and selection().IsEffective("ext.dances.world") and selection().IsEffective("ext.dances.choreography")
    and not selection().IsEffective("ext.dances.stage"))
  check("without the game the page says why", status_text("venue"):find("暂时不可用", 1, true) ~= nil
    and select(1, invoke("venue", "save")) == false, status_text("venue"))
  plug()

  -- flatness
  check("the routine saved earlier sets the room the cast needs", V().Radius() > 2
    and select(2, V().Radius()) == require("ext.dances.choreography").Selected().name, V().Radius())
  local slope = V().Survey(land.hero, 2)
  local kind, sentence = V().Verdict(slope)
  check("a slope is rough", near(slope.range, 0.8) and slope.samples == 13 and slope.missing == 0 and kind == "rough"
    and sentence:find("不平", 1, true) ~= nil, slope.range)
  check("a terrace is flat", V().Verdict(V().Survey({ x = 20, y = 12, z = 0 }, 2)) == "flat"
    and V().Verdict(V().Survey({ x = 11, y = 12, z = 0 }, 2)) == "fair")
  local edge = V().Survey({ x = 20, y = 12, z = 49 }, 2)
  check("missing ground counts as rough", edge.missing > 0 and V().Verdict(edge) == "rough"
    and V().Verdict(V().Survey({ x = 0, y = 10, z = 80 }, 2)) == "unknown")
  local early = V().Survey(land.hero, 2, 0.25)
  check("a search sample stops early", early.stopped == true and early.rays < 13, early.rays)
  describe("venue"); tick(40)
  check("the page shows the ground under the hero", status_text("venue"):find("不平", 1, true) ~= nil
    and status_text("venue"):find("Main", 1, true) ~= nil, status_text("venue"))

  -- search
  local rays_before = land.rays
  check("search starts", invoke("venue", "search") == true and V().SearchState().state == "running"
    and describe("venue").actions[1].label == "停止搜索")
  tick(1)
  check("a few rays per frame", land.rays - rays_before <= 16 + 13, land.rays - rays_before)
  tick(120)
  local found = V().SearchState()
  check("nearest flat spot found", found.state == "found" and found.spot.distance == 12 and near(found.spot.y, 12)
    and found.spot.x >= 12 and found.spot.range <= 0.25, found.state)
  check("the result gets a guide marker", V().Guide() ~= nil and #screen.last == 1
    and screen.last[1].text:find("平地", 1, true) ~= nil and screen.last[1].text:find("12 米", 1, true) ~= nil
    and screen.opens == 1, screen.last[1] and screen.last[1].text)
  check("the page tells the direction", status_text("venue"):find("右边约 12 米", 1, true) ~= nil, status_text("venue"))
  land.hero = { x = found.spot.x, y = 12, z = found.spot.z, yaw = 0 }
  tick(20)
  check("arriving ends the guide", V().Guide() == nil and require("ext.ui.world_markers").Count() == 0
    and screen.closes == 1 and V().Status().last_message:find("已到达", 1, true) ~= nil)

  -- saved spots
  check("save the spot", invoke("venue", "save") == true and #V().Spots() == 1 and V().Spots()[1].name == "舞台 1"
    and V().Spots()[1].range <= 0.05 and V().Spots()[1].distance == 0 and V().Selected() == "v1",
    V().Spots()[1] and V().Spots()[1].range)
  check("spots saved", (read(ROOTN .. "/data/features/dance/playback/state/dance_venues.json") or "")
    :find('"舞台 1"', 1, true) ~= nil)
  land.hero = { x = 0, y = 10, z = 0, yaw = 0 }
  check("guide to a saved spot", invoke("venue", "guide") == true and V().Guide().spot == "v1")
  tick(15)
  check("guide marker shows the distance", #screen.last == 1 and screen.last[1].text:find("舞台 1", 1, true) ~= nil
    and describe("venue").actions[4].label == "停止引导", screen.last[1] and screen.last[1].text)
  check("stop the guide", invoke("venue", "guide") == true and V().Guide() == nil)

  -- stage for casts without the player, and standing on the ground
  local function slot(actor) return { actor = actor, part = 1, custom = false, x = 0, z = 0, facing = 0, delay = 0 } end
  local duo = { formation = "line", spacing = 2, slots = { slot("a"), slot("b") } }
  local free = V().Placements(duo, land.hero)
  check("without a chosen stage the cast performs in front of the hero", near(free[1].z, 4) and free[1].on_stage == false)
  check("choose the stage", invoke("venue", "stage") == true and V().StageSpot() == "v1"
    and describe("venue").actions[5].label == "取消指定舞台" and status_text("venue"):find("指定舞台：舞台 1", 1, true) ~= nil)
  local staged, stage_name = V().Placements(duo, land.hero)
  check("a cast without the player performs on the stage", stage_name == "舞台 1" and staged[1].on_stage == true
    and near(staged[1].x, found.spot.x - 1) and near(staged[2].x, found.spot.x + 1) and near(staged[1].y, 12)
    and near(staged[1].yaw, 0), staged[1].x)
  local mixed, mixed_name = V().Placements({ formation = "line", spacing = 4, slots = { slot("player"), slot("a") } }, land.hero)
  check("with the player the stage stays under the player, others stand on the ground", mixed_name == nil
    and near(mixed[1].x, 0) and near(mixed[1].y, 10) and near(mixed[2].x, 4) and near(mixed[2].y, 10.8), mixed[2].y)
  land.hero = { x = 0, y = 10, z = -100, yaw = 0 }
  check("a stage out of sight is not used", V().Stage() == nil and select(2, V().Stage()):find("太远", 1, true) ~= nil
    and status_text("venue"):find("暂不生效", 1, true) ~= nil)
  land.hero = { x = 0, y = 10, z = 0, yaw = 0 }
  land.scene = "Dungeon"
  check("spots belong to their scene", V().Stage() == nil and V().Spots()[1].here == false
    and select(1, V().GuideTo("v1")) == false and describe("venue").items[1].label:find("其他场景", 1, true) ~= nil)
  land.scene = "Main"
  check("unchoose the stage", invoke("venue", "stage") == true and V().StageSpot() == nil)

  -- nothing flat, cancelling
  land.rough = true
  invoke("venue", "search"); tick(3)
  check("cancel a search", invoke("venue", "search") == true and V().SearchState().state == "idle")
  invoke("venue", "search"); tick(400)
  check("no flat ground nearby is reported", V().SearchState().state == "none" and V().Guide() == nil
    and status_text("venue"):find("没有够大的平地", 1, true) ~= nil, V().SearchState().state)
  land.rough = false

  -- formation preview
  check("show the formation", invoke("venue", "preview") == true and V().Preview() == true)
  tick(15)
  check("formation markers follow the selected routine", #screen.last == 3 and screen.last[1].text == "1 当前角色"
    and screen.last[2].text == "2 Alice" and screen.last[3].text == "3 Bob" and near(screen.last[2].y, 10.3 + 0.1),
    #screen.last)
  check("hide the formation", invoke("venue", "preview") == true and V().Preview() == false)
  tick(15)
  check("formation markers gone", require("ext.ui.world_markers").Count() == 0)

  -- markers
  local markers = require("ext.ui.world_markers")
  markers.Set("test", { { x = 1, y = 2, z = 3, text = "a" }, { x = "bad" }, { x = 4, y = 5, z = 6 } })
  check("invalid markers are dropped", markers.Count() == 2)
  tick(1)
  markers.SetSuspended(true); tick(1)
  local closes = screen.closes
  check("suspended markers leave the screen but are kept", markers.GetStatus().open == false and markers.Count() == 2)
  markers.SetSuspended(false); tick(1)
  check("markers come back", markers.GetStatus().open == true and screen.closes == closes)
  markers.Clear("test"); tick(1)
  check("no markers, no canvas", markers.GetStatus().open == false)
  check("delete a spot", invoke("venue", "delete") == true and #V().Spots() == 0 and V().Selected() == nil)

  -- toolkit
  local tools = require("ext.tools.toolkit")
  local panel = require("ext.ui.remote_panel")
  tick(40)
  check("frame rate comes from the frame counter, not from the tick", near(tools.GetStatus().fps, 120, 6),
    tools.GetStatus().fps)
  panel.SetVisible(true)
  markers.Set("test", { { x = 1, y = 2, z = 3, text = "a" } }); tick(1)
  check("clean shot hides everything first", invoke("toolkit", "clean") == true and panel.IsVisible() == false
    and lens.ui == false and markers.GetStatus().open == false and #lens.captures == 0
    and select(1, invoke("toolkit", "shot")) == false)
  tick(3)
  local picture = lens.captures[1]
  check("the picture is taken without interface or menu", picture ~= nil and picture.ui == false and picture.panel == false
    and picture.scale == 1 and picture.path:find("data/screenshots/shot-", 1, true) ~= nil
    and picture.path:match("%.png$") ~= nil, picture and picture.path)
  tick(10)
  check("everything comes back after the shot", lens.ui == true and panel.IsVisible() == true
    and tools.GetStatus().shooting == false and tools.GetStatus().last_message:find("截图已保存", 1, true) ~= nil)
  tick(1)
  check("markers come back after the shot", markers.GetStatus().open == true)
  markers.Clear("test")
  invoke("toolkit", "shot"); tick(3)
  check("a plain shot keeps the game interface", lens.captures[2].ui == true and lens.captures[2].panel == false)
  tick(10)
  invoke("toolkit", "clean2"); tick(3)
  check("double resolution", lens.captures[3].scale == 2 and lens.captures[3].path:find("-2x.png", 1, true) ~= nil)
  tick(20)
  check("hide the game interface", invoke("toolkit", "ui") == true and lens.ui == false and tools.GameUiHidden() == true
    and describe("toolkit").actions[4].label == "显示游戏界面")
  invoke("toolkit", "clean"); tick(15)
  check("a shot does not bring a hidden interface back", lens.ui == false and #lens.captures == 4)
  check("show it again", invoke("toolkit", "ui") == true and lens.ui == true)
  lens.fail = true
  check("a failed switch is reported", select(1, invoke("toolkit", "ui")) == false and tools.GameUiHidden() == false)
  lens.fail = false
  invoke("toolkit", "clean"); tick(3)
  lens.fail = true
  tick(12)
  check("an interface that does not come back after a shot is not reported as shown", tools.GameUiHidden() == true
    and lens.ui == false and describe("toolkit").actions[4].label == "显示游戏界面"
    and tools.GetStatus().last_message:find("没有恢复", 1, true) ~= nil, tools.GetStatus().last_message)
  lens.fail = false
  check("the button brings it back", invoke("toolkit", "ui") == true and lens.ui == true and tools.GameUiHidden() == false)
  invoke("toolkit", "ui")
  panel.SetVisible(false)
  apply("ext.tools.toolkit", false)
  check("unloading the toolkit restores the game interface", lens.ui == true and health().state == "ready"
    and package.loaded["ext.tools.toolkit"] == nil)
  apply("ext.dances.venue_page", false)
  check("venue leaves nothing behind", package.loaded["ext.dances.venue"] == nil
    and package.loaded["ext.ui.world_markers"] == nil and B:GetStatus().update_listeners == 4
    and offered("venue") == false, B:GetStatus().update_listeners)
end

-- ---------------------------------------------------------------- 11. menu and panel
section("feature menu and panel bridge")
local PANEL = ROOTN .. "/data/system/interface/panel"
local function menu() return require("ext.ui.feature_menu") end
local function panel_state()
  local text = read(PANEL .. "/state.json")
  return text and require("ext.utils.json").decode(text) or nil
end
local function find_page(state, id)
  for _, category in ipairs(state and state.categories or {}) do
    for _, page in ipairs(category.pages) do if page.id == id then return page, category end end
  end
end
local function find_item(page, id)
  for _, item in ipairs(page and page.items or {}) do if item.id == id then return item end end
end
local clicks = 0
-- What the panel window does on a click: drop one command file, then wait for the result.
local function panel_click(page, action, argument, issued_at)
  clicks = clicks + 1
  local id = "click-" .. clicks
  local file = assert(io.open(PANEL .. "/command.json", "wb"))
  file:write(require("ext.utils.json").encode({ id = id, page = page, action = action, argument = argument,
    issued_at = issued_at or os.time() }))
  file:close()
  tick(8)
  return id
end

tick(40)
local published = panel_state()
check("menu state published", type(published) == "table" and published.schema_version == 1
  and published.visible == false and published.toggle_key == "Semicolon" and published.bootstrap.phase == "ready"
  and type(published.heartbeat) == "number" and published.health == "ready")
check("management pages come first", published.categories[1].id == "system"
  and find_page(published, "system_status") ~= nil and find_page(published, "lua_manager") ~= nil)
check("pages of disabled features are not offered", find_page(published, "dance") == nil
  and find_page(published, "diagnostics") == nil)
local manager = find_page(published, "lua_manager")
check("enable manager lists the selectable modules", manager.item_action == "toggle"
  and find_item(manager, "ext.dances.dance_cast").checked == false
  and find_item(manager, "ext.diagnostics.environment").label == "运行环境探测"
  and find_item(manager, "ext.test.sample") ~= nil and find_item(manager, "ext.test.helper") == nil
  and find_item(manager, "ext.utils.lifecycle") == nil)
check("empty lists are published as JSON arrays", (read(PANEL .. "/state.json") or ""):find('"actions":[]', 1, true) ~= nil)
local sequence_before = published.sequence
tick(70)
check("heartbeat keeps the state fresh", panel_state().sequence > sequence_before)

press("Semicolon")
check("the key shows the panel", panel_state().visible == true and require("ext.ui.remote_panel").IsVisible() == true)
press("Semicolon")
check("the key hides the panel", panel_state().visible == false)
local click = panel_click("__panel", "show")
check("the panel can report itself shown", panel_state().visible == true and panel_state().last_command.id == click)

click = panel_click("lua_manager", "toggle", "ext.dances.dance_cast")
check("command file consumed", read(PANEL .. "/command.json") == nil)
tick(20)
check("a click enables a module", selection().IsEffective("ext.dances.dance_cast") and health().state == "ready")
tick(40)
published = panel_state()
check("result survives the reload the click caused", published.last_command ~= nil
  and published.last_command.id == click and published.last_command.ok == true and published.visible == true)
local dance_page, dance_category = find_page(published, "dance")
check("the feature page appears", dance_page ~= nil and dance_category.id == "dance" and dance_page.caption == "舞蹈"
  and #dance_page.items == 3 + SHIPPED and dance_page.item_action == "select" and #dance_page.actions == 5
  and dance_page.actions[1].id == "toggle" and dance_page.actions[1].label == "播放"
  and dance_page.actions[4].id == "camera" and dance_page.actions[5].id == "music"
  and find_item(dance_page, "demo:loop").selected == true and find_item(dance_page, "demo:main").selected == false)
click = panel_click("dance", "select", "second:only")
check("an item click selects", dance().GetStatus().selected == "second:only" and panel_state().last_command.id == click
  and panel_state().last_command.ok == true and find_item(find_page(panel_state(), "dance"), "second:only").selected == true)
local begins_before = fake.begins
click = panel_click("dance", "toggle")
check("a refused action is reported with its reason", panel_state().last_command.id == click
  and panel_state().last_command.ok == false and tostring(panel_state().last_command.message):find("后端", 1, true) ~= nil
  and fake.begins == begins_before, panel_state().last_command.message)
connect()
click = panel_click("dance", "toggle")
tick(40)
local playing_page = find_page(panel_state(), "dance")
check("play from the panel", dances().MemberState() == "playing" and fake.begins == begins_before + 1
  and playing_page.actions[1].label == "停止" and playing_page.status[1] == "状态：播放中", playing_page.status[1])
click = panel_click("dance", "toggle")
check("stop from the panel", dances().MemberState() == "idle" and panel_state().last_command.ok == true)

begins_before = fake.begins
click = panel_click("dance", "toggle", nil, os.time() - 120)
check("a stale click is discarded", panel_state().last_command.id == click and panel_state().last_command.ok == false
  and fake.begins == begins_before and dances().MemberState() == "idle")
local garbage = assert(io.open(PANEL .. "/command.json", "wb")); garbage:write("{ not json"); garbage:close()
tick(8)
check("an unreadable command is dropped", read(PANEL .. "/command.json") == nil and panel_state().last_command.id == click)
click = panel_click("nope", "x")
check("an unknown page is refused", panel_state().last_command.id == click and panel_state().last_command.ok == false)
click = panel_click("lua_manager", "toggle", "ext.test.helper")
check("a helper module cannot be ticked from the panel", panel_state().last_command.ok == false)

local services_before = rawget(_G, "__EXT_SERVICE_RELOAD_GENERATION")
click = panel_click("system_status", "reload")
tick(20)
check("reload from the panel", rawget(_G, "__EXT_SERVICE_RELOAD_GENERATION") > services_before
  and health().state == "ready" and selection().IsEffective("ext.dances.dance_cast"))
tick(40)
local status_page = find_page(panel_state(), "system_status")
check("status page", status_page.actions[1].id == "reload" and status_page.status[1]:find("运行中", 1, true) ~= nil
  and status_page.status[2] == "模块状态：正常", status_page.status[1])

panel_click("lua_manager", "toggle", "ext.diagnostics.environment")
tick(170)
local probe_page = find_page(panel_state(), "diagnostics")
check("probe page shows its result", probe_page ~= nil and probe_page.status[1] == "状态：已完成"
  and probe_page.status[2]:find("可达类型", 1, true) ~= nil, probe_page and probe_page.status[1])
click = panel_click("diagnostics", "run")
check("probe can be run again from the panel", panel_state().last_command.id == click
  and panel_state().last_command.ok == true and tostring(panel_state().last_command.message):find("可达类型", 1, true) ~= nil)

check("a page needs a declaration", pcall(menu().RegisterPage, "undeclared", { Describe = function() return {} end }) == false)
check("one provider per page", pcall(menu().RegisterPage, "dance", { Describe = function() return {} end }) == false)
check("invoke validates its input", select(1, menu().Invoke("dance", nil)) == false
  and select(1, menu().Invoke("dance", "no-such-action")) == false)

panel_click("lua_manager", "toggle", "ext.diagnostics.environment"); tick(20)
panel_click("lua_manager", "toggle", "ext.dances.dance_cast"); tick(20)
panel_click("__panel", "hide")
tick(40)
check("back to the baseline", #selection().Applied().explicit == 0 and find_page(panel_state(), "dance") == nil
  and panel_state().visible == false and B:GetStatus().update_listeners == 4, B:GetStatus().update_listeners)

-- ---------------------------------------------------------------- 12. probe service
section("probe service")
local QUEUE = ROOTN .. "/data/system/services/probe"
local function probes() return require("ext.services.probe") end
local function decode(text) return text and require("ext.utils.json").decode(text) or nil end
local probe_serial = 0
-- What probes\probe.py does: drop one request, then read the receipt and the result.
local function submit(request, frames)
  probe_serial = probe_serial + 1
  request.schema_version = request.schema_version or 1
  request.id = request.id or ("t" .. probe_serial)
  if request.issued_at == nil then request.issued_at = os.time() end
  local file = assert(io.open(QUEUE .. "/inbox/request.json", "wb"))
  file:write(require("ext.utils.json").encode(request)); file:close()
  tick(frames or 40)
  return decode(read(QUEUE .. "/receipts/" .. request.id .. ".json")),
    decode(read(QUEUE .. "/results/" .. request.id .. ".json")), request.id
end

check("service ready", probes().Status().state == "ready" and probes().Ready() == true
  and decode(read(QUEUE .. "/status.json")).state == "ready")
local receipt, outcome = submit({ op = "status" })
check("status request", receipt.state == "completed" and outcome.result.state == "ready"
  and read(QUEUE .. "/inbox/request.json") == nil and read(QUEUE .. "/processing/active.json") == nil)
receipt, outcome = submit({ op = "list" })
check("registered tasks listed", outcome.state == "completed" and outcome.result.ui_reachability ~= nil
  and outcome.result.cs_types.handler == "cs_types")

receipt, outcome = submit({ op = "run", probe = "cs_types",
  args = { types = { "UnityEngine.Time", "UnityEngine.Nope" }, members = { ["UnityEngine.Time"] = { "realtimeSinceStartup" } } } })
check("registered task runs", outcome.state == "completed" and outcome.result.reachable == 1 and outcome.result.total == 2
  and outcome.result.types["UnityEngine.Time"].reachable == true
  and outcome.result.types["UnityEngine.Time"].members.realtimeSinceStartup.lua_type == "number"
  and outcome.result.types["UnityEngine.Nope"].reachable == false and outcome.logs[1] == "1 / 2 types reachable",
  outcome.error)
receipt, outcome = submit({ op = "run", probe = "ui_reachability" }, 60)
check("ui reachability task", outcome.state == "completed" and #outcome.result.reachable >= 3
  and #outcome.result.missing > 10 and outcome.result.statics["UnityEngine.Screen.width"].skipped ~= nil
  and outcome.frames > 3, outcome.error)
receipt, outcome = submit({ op = "run", probe = "lua_environment" })
check("lua environment task", outcome.state == "completed" and outcome.result.globals.LUAMOD_TICK == "function"
  and outcome.result.lua_version == "Lua 5.3" and #outcome.result.loaded > 10, outcome.error)

TEST_STATE.probe_cleanups = 0
receipt, outcome = submit({ op = "eval", args = { n = 3 }, source = [[
  local ctx, args = ...
  ctx.OnCleanup(function() TEST_STATE.probe_cleanups = TEST_STATE.probe_cleanups + 1 end)
  ctx.Log("n=%d", args.n)
  local frames = 0
  for _ = 1, args.n do ctx.Yield({ step = _ }); frames = frames + 1 end
  ctx.Wait(0.1)
  local ok, value = ctx.Try(function() return 6 * 7 end)
  local failed, why = ctx.Try(function() error("inner") end)
  local exported = ctx.ExportJson("extra.json", { hello = "world" })
  local cyclic = {}; cyclic.self = cyclic
  return { frames = frames, ok = ok, value = value, failed = failed, why_is_text = type(why) == "string",
    exported = exported, elapsed = ctx.Elapsed(), list = { 1, 2, 3 }, cyclic = cyclic, fn = print,
    binary = "a\255b", id = ctx.id }
]] }, 60)
check("ad-hoc probe with the whole context", outcome.state == "completed" and outcome.result.frames == 3
  and outcome.result.value == 42 and outcome.result.failed == false and outcome.result.why_is_text == true
  and outcome.logs[1] == "n=3" and outcome.frames >= 10 and outcome.result.elapsed >= 0.1
  and outcome.result.cyclic.self == "<cycle>" and outcome.result.fn:find("function", 1, true) ~= nil
  and outcome.result.binary == "a\\xFFb" and #outcome.result.list == 3 and #outcome.exports == 1, outcome.error)
check("export written, cleanup ran", decode(read(QUEUE .. "/results/" .. outcome.id .. ".extra.json")).hello == "world"
  and TEST_STATE.probe_cleanups == 1)
check("result index kept", (function()
  local index = decode(read(QUEUE .. "/results/index.json"))
  return type(index) == "table" and index.entries[#index.entries].id == outcome.id
end)())

receipt, outcome = submit({ op = "eval", source = "local ctx = ... ; ctx.Log('before'); error('probe exploded')" })
check("a failing probe is reported with its trace", outcome.state == "failed" and receipt.state == "failed"
  and outcome.error:find("probe exploded", 1, true) ~= nil and outcome.error:find("traceback", 1, true) ~= nil
  and outcome.logs[1] == "before")
receipt, outcome = submit({ op = "eval", source = "return (" })
check("a probe that does not compile is rejected", outcome.state == "rejected" and probes().Busy() == false)
receipt, outcome = submit({ op = "eval", source = "while true do end" })
check("a runaway probe is stopped, the game keeps running", outcome.state == "failed"
  and outcome.error:find("指令预算", 1, true) ~= nil and probes().Status().state == "ready", outcome.error)
receipt, outcome = submit({ op = "eval", timeout = 1, source = "local ctx = ... ; ctx.Wait(100)" }, 100)
check("timeout", outcome.state == "timeout" and probes().Busy() == false, outcome.state)
receipt, outcome = submit({ op = "run", probe = "not_registered" })
check("unregistered task rejected", outcome.state == "rejected")
receipt, outcome = submit({ op = "eval", source = "return 1", issued_at = os.time() - 600 })
check("stale request rejected", outcome.state == "rejected" and outcome.error:find("过期", 1, true) ~= nil)
local first_receipt, _, repeated_id = submit({ op = "eval", source = "TEST_STATE.probe_runs = (TEST_STATE.probe_runs or 0) + 1" })
submit({ op = "eval", id = repeated_id, source = "TEST_STATE.probe_runs = (TEST_STATE.probe_runs or 0) + 1" })
check("a repeated id never runs twice", first_receipt.state == "completed" and TEST_STATE.probe_runs == 1
  and read(QUEUE .. "/inbox/request.json") == nil)
local junk = assert(io.open(QUEUE .. "/inbox/request.json", "wb")); junk:write("][ not json"); junk:close()
tick(20)
check("an unreadable request is dropped", read(QUEUE .. "/inbox/request.json") == nil and probes().Status().state == "ready")

-- cancel through the control file
local waiting = { op = "eval", source = "local ctx = ... ; ctx.OnCleanup(function() TEST_STATE.probe_cleanups = TEST_STATE.probe_cleanups + 1 end); ctx.Wait(100)" }
receipt = submit(waiting, 20)
check("long probe is running", receipt.state == "claimed" and probes().Status().state == "running"
  and read(QUEUE .. "/processing/active.json") ~= nil)
local cancel = assert(io.open(QUEUE .. "/control/cancel.json", "wb")); cancel:write("{}"); cancel:close()
tick(5)
check("cancelled from outside", decode(read(QUEUE .. "/receipts/" .. waiting.id .. ".json")).state == "cancelled"
  and probes().Busy() == false and TEST_STATE.probe_cleanups == 2 and read(QUEUE .. "/control/cancel.json") == nil)

-- a queued selection change waits for the probe; a direct reload cancels it
waiting = { op = "eval", timeout = 2, source = "local ctx = ... ; ctx.Wait(1)" }
submit(waiting, 10)
selection().SetFile("ext.test.sample", true)
tick(20)
check("queued module change waits for the running probe", selection().Pending() == true
  and not selection().IsEffective("ext.test.sample"))
tick(80)
check("and is applied once the probe is done", selection().IsEffective("ext.test.sample")
  and decode(read(QUEUE .. "/receipts/" .. waiting.id .. ".json")).state == "completed")
waiting = { op = "eval", source = "local ctx = ... ; ctx.Wait(100)" }
submit(waiting, 10)
local reloaded, _, reload_error = require("ext.loader"):Reload()
check("a reload cancels the running probe", reloaded == true
  and decode(read(QUEUE .. "/receipts/" .. waiting.id .. ".json")).state == "cancelled"
  and probes().Status().state == "ready", reload_error)

-- a request claimed by a session that died is reported, never replayed
local orphan = assert(io.open(QUEUE .. "/processing/active.json", "wb"))
orphan:write('{"schema_version":1,"id":"orphan-1","op":"eval","source":"TEST_STATE.orphan_ran = true"}'); orphan:close()
require("ext.loader"):Reload()
tick(10)
check("interrupted request is closed, not replayed", decode(read(QUEUE .. "/receipts/orphan-1.json")).state == "interrupted"
  and TEST_STATE.orphan_ran == nil and read(QUEUE .. "/processing/active.json") == nil)

tick(40)
local probe_page = find_page(panel_state(), "probe")
check("probe page in the panel", probe_page ~= nil and probe_page.status[1] == "状态：空闲"
  and find_item(probe_page, "ui_reachability") ~= nil and probe_page.item_action == "run"
  and probe_page.actions[1].enabled == false, probe_page and probe_page.status[1])
click = panel_click("probe", "run", "lua_environment")
tick(40)
local last = probes().Status().last
check("a task can be started from the panel", panel_state().last_command.id == click and panel_state().last_command.ok == true
  and last.probe == "lua_environment" and last.state == "completed", last and last.state)
apply("ext.test.sample", false)
check("probe adds no listener of its own", B:GetStatus().update_listeners == 4 and #selection().Applied().explicit == 0)

-- ---------------------------------------------------------------- 13. in-game menu
section("in-game menu window")
local menu_layout = require("ext.ui.menu_layout")
local many = {}
for index = 1, 40 do many[index] = { id = "i" .. index, label = "Item " .. index, selected = index == 3 } end
local sample_snapshot = { categories = { { id = "c", label = "分类", pages = {
  { id = "p", label = "页面", caption = "页面标题", summary = "说明", status = { "第一行", "第二行" }, item_action = "pick",
    actions = { { id = "go", label = "执行" }, { id = "no", label = "禁用", enabled = false } }, items = many },
  { id = "q", label = "另一页", caption = "另一页", status = {}, actions = {}, items = {} } } } } }
local function region_for(hits, match)
  for _, region in ipairs(hits) do if match(region.action) then return region end end
end
local built = menu_layout.Build(sample_snapshot, { page = "p", scroll = 0 })
check("layout resolves the page and scroll range", built.page == "p" and built.visible_rows > 3
  and built.max_scroll == 40 - built.visible_rows and built.scroll == 0)
check("layout: enabled button is clickable, disabled is not",
  region_for(built.hits, function(a) return a.kind == "invoke" and a.action == "go" end) ~= nil
  and region_for(built.hits, function(a) return a.kind == "invoke" and a.action == "no" end) == nil)
local first_row = region_for(built.hits, function(a) return a.kind == "item" end)
check("layout: hit test finds the row under the point",
  menu_layout.HitTest(built.hits, first_row.x + 5, first_row.y + 5).id == "i1"
  and menu_layout.HitTest(built.hits, -50, -50) == nil
  and menu_layout.HitTest(built.hits, menu_layout.Width - 20, 15).kind == "close"
  and menu_layout.Inside(built.list, first_row.x + 5, first_row.y + 5) == true)
local scrolled = menu_layout.Build(sample_snapshot, { page = "p", scroll = 5 })
check("layout: scrolling moves the rows", region_for(scrolled.hits, function(a) return a.kind == "item" end).action.id == "i6"
  and menu_layout.Signature(scrolled.commands) ~= menu_layout.Signature(built.commands)
  and menu_layout.Build(sample_snapshot, { page = "p", scroll = 999 }).scroll == built.max_scroll)
check("layout: unknown page falls back to the first, empty menu is safe",
  menu_layout.Build(sample_snapshot, { page = "gone" }).page == "p"
  and menu_layout.Build({ categories = {} }, {}).page == nil
  and menu_layout.Signature(menu_layout.Build(sample_snapshot, { page = "p" }).commands) == menu_layout.Signature(built.commands))
check("layout: text width grows with CJK", menu_layout.TextWidth("中文", 14) > menu_layout.TextWidth("ab", 14))

-- Stand-in for the uGUI surface: records what the window draws and scripts the mouse.
local screen = { opens = 0, closes = 0, draws = 0, cursor_free = false, keeps = 0, available = true,
  pointer = { x = -1, y = -1, down = false, scroll = 0 } }
screen.surface = {
  Available = function() if screen.available then return true end; return false, "no ui here" end,
  Open = function(width, height)
    screen.opens = screen.opens + 1
    if screen.fail_open then error("open exploded") end
    return { width = width, height = height }
  end,
  Draw = function(_, commands) screen.draws = screen.draws + 1; screen.commands = commands end,
  Close = function() screen.closes = screen.closes + 1; screen.cursor_free = false; return true end,
  Pointer = function()
    local p = screen.pointer
    local down, scroll = p.down, p.scroll
    p.down = false; p.scroll = 0
    return p.x, p.y, down, scroll
  end,
  SetCursorFree = function(_, free) screen.cursor_free = free end,
  KeepCursorFree = function() screen.keeps = screen.keeps + 1 end,
}
local function ingame() return require("ext.ui.ingame_menu") end
local function attach() return ingame().Configure(screen.surface) end
local function drawn(value)
  for _, command in ipairs(screen.commands or {}) do
    if command.kind == "text" and command.text:find(value, 1, true) then return true end
  end
  return false
end
local function click_on(match)
  local region = region_for(ingame().GetStatus().hits, match)
  if not region then return false end
  screen.pointer.x = region.x + region.w / 2; screen.pointer.y = region.y + region.h / 2
  screen.pointer.down = true
  tick(1)
  return true
end

press("Semicolon"); tick(3)
check("without a usable UI the window stays closed, quietly", ingame().GetStatus().open == false
  and ingame().GetStatus().failed == true and panel_state().visible == true)
press("Semicolon"); tick(2)
check("hiding clears the failure", ingame().GetStatus().failed == false)

attach()
press("Semicolon"); tick(2)
local window = ingame().GetStatus()
check("the key opens the window", window.open == true and screen.opens == 1 and screen.draws >= 1
  and screen.cursor_free == true and window.page == "system_status", window.page)
check("navigation and page content are drawn", drawn("运行状态") and drawn("Lua 启用管理") and drawn("重载模块")
  and drawn("模块状态：正常") and drawn("按 ; 关闭"))
local draws_before = screen.draws
tick(60)
check("nothing is redrawn while nothing changes", screen.draws == draws_before and screen.keeps > 30)
check("clicking a page switches to it", click_on(function(a) return a.kind == "page" and a.page == "lua_manager" end)
  and ingame().GetStatus().page == "lua_manager" and drawn("舞蹈控制") and screen.draws > draws_before)
local dance_row = function(a) return a.kind == "item" and a.id == "ext.dances.dance_cast" end
check("first click on an item only arms it", click_on(dance_row) and ingame().GetStatus().armed == "ext.dances.dance_cast"
  and selection().Pending() == false)
tick(40)
check("an armed item expires", ingame().GetStatus().armed == nil and selection().Pending() == false)
click_on(dance_row); click_on(dance_row)
check("double click runs the item action", selection().Pending() == true
  and ingame().GetStatus().message:find("✔", 1, true) ~= nil, ingame().GetStatus().message)
local closes_before = screen.closes
tick(20)
check("the reload it caused closes the old window", selection().IsEffective("ext.dances.dance_cast")
  and screen.closes == closes_before + 1 and screen.cursor_free == false)
attach(); tick(2)
window = ingame().GetStatus()
check("the window comes back on the same page with the result", window.open == true and window.page == "lua_manager"
  and window.message:find("✔", 1, true) ~= nil and drawn("[√] 舞蹈控制"), window.page)
check("the new page is in the navigation", click_on(function(a) return a.kind == "page" and a.page == "dance" end)
  and ingame().GetStatus().page == "dance" and drawn("Demo Song / Demo Main"))
check("a button runs its action and shows why it was refused",
  click_on(function(a) return a.kind == "invoke" and a.action == "toggle" end)
  and ingame().GetStatus().message_ok == false and ingame().GetStatus().message:find("后端", 1, true) ~= nil,
  ingame().GetStatus().message)
closes_before = screen.closes
check("the close button hides everything", click_on(function(a) return a.kind == "close" end)
  and panel_state().visible == false)
tick(2)
check("window closed, cursor handed back", ingame().GetStatus().open == false and screen.closes == closes_before + 1
  and screen.cursor_free == false)

press("Semicolon"); tick(2)
closes_before = screen.closes
require("ext.loader"):Reload()
check("unloading the module removes the window", screen.closes == closes_before + 1 and screen.cursor_free == false)
press("Semicolon"); tick(2)
screen.fail_open = true
attach()
local opens_before = screen.opens
press("Semicolon"); tick(30)
check("a failing surface is tried once per request, not every frame", screen.opens == opens_before + 1
  and ingame().GetStatus().failed == true and ingame().GetStatus().open == false)
screen.fail_open = false
press("Semicolon"); tick(2)
apply("ext.dances.dance_cast", false)
check("back to the baseline", #selection().Applied().explicit == 0 and require("ext.ui.remote_panel").IsVisible() == false
  and B:GetStatus().update_listeners == 4, B:GetStatus().update_listeners)

-- ---------------------------------------------------------------- 13b. kept window
section("in-game menu: kept window, background build, hover, key edge")
do
  local stage = { opens = 0, closes = 0, draws = 0, cursor = false, pointer = { x = -1, y = -1, down = false } }
  stage.surface = {
    Available = function() return true end,
    Open = function() stage.opens = stage.opens + 1; stage.shown = true; return {} end,
    Draw = function(_, commands) stage.draws = stage.draws + 1; stage.commands = commands end,
    Close = function() stage.closes = stage.closes + 1; stage.shown = nil; return true end,
    SetShown = function(_, value) stage.shown = value end,
    Pointer = function()
      local p = stage.pointer
      local down = p.down
      p.down = false
      return p.x, p.y, down, 0
    end,
    SetCursorFree = function(_, free) stage.cursor = free end,
    KeepCursorFree = function() end,
  }
  local function window() return require("ext.ui.ingame_menu") end
  local function visible() return require("ext.ui.remote_panel").IsVisible() end
  window().Configure(stage.surface)
  tick(30)
  check("nothing is built right after load", stage.opens == 0 and window().GetStatus().built == false)
  tick(90)
  check("the window is built in the background, hidden", stage.opens == 1 and stage.shown == false and stage.draws >= 1
    and window().GetStatus().open == false and window().GetStatus().built == true and stage.cursor == false, stage.opens)
  press("Semicolon"); tick(2)
  check("showing reuses the built window and frees the cursor", stage.opens == 1 and stage.shown == true
    and window().GetStatus().open == true and stage.cursor == true)
  press("Semicolon"); tick(2)
  check("hiding keeps the window and hands the cursor back", stage.closes == 0 and stage.shown == false
    and stage.cursor == false and window().GetStatus().open == false and window().GetStatus().built == true)
  keys_held.Semicolon = true; tick(6); keys_held.Semicolon = nil; tick(2)
  check("a key held over several ticks toggles once", visible() == true and stage.shown == true)
  press("Semicolon"); tick(2)
  keys_held.Semicolon = true; keys_down.Semicolon = true; tick(1); keys_down.Semicolon = nil; tick(3)
  keys_held.Semicolon = nil; tick(2)
  check("down and held in the same press count once", visible() == true)

  local other
  for _, region in ipairs(window().GetStatus().hits) do
    if region.action.kind == "page" and region.action.page ~= window().GetStatus().page then other = region end
  end
  local draws = stage.draws
  stage.pointer.x = other.x + 5; stage.pointer.y = other.y + 5
  tick(1)
  check("hovering redraws with a highlight", stage.draws == draws + 1, stage.draws - draws)
  tick(3)
  check("a resting mouse does not redraw", stage.draws == draws + 1, stage.draws - draws)
  stage.pointer.down = true; tick(1)
  check("a click on the hovered page opens it", window().GetStatus().page == other.action.page)

  local menu = require("ext.ui.feature_menu")
  local function described(snapshot)
    local ids, deferred = {}, 0
    for _, category in ipairs(snapshot.categories) do
      for _, page in ipairs(category.pages) do
        if page.deferred then deferred = deferred + 1 else ids[#ids + 1] = page.id end
      end
    end
    return ids, deferred
  end
  local ids, deferred = described(menu.Snapshot({ current = "lua_manager" }))
  check("a renderer can ask for one page only", #ids == 1 and ids[1] == "lua_manager" and deferred >= 1, #ids)
  ids = described(menu.Snapshot({ current = false }))
  check("no page chosen yet means the first one", #ids == 1)
  ids, deferred = described(menu.Snapshot({ light = true }))
  check("labels only", #ids == 0 and deferred >= 2)
  ids, deferred = described(menu.Snapshot())
  check("the full snapshot still has everything", #ids >= 2 and deferred == 0)
  local original, during = menu.Describe, nil
  menu.Describe = function(page) during = menu.Background(); return original(page) end
  menu.Snapshot({ background = true })
  local inside = during
  menu.Snapshot()
  menu.Describe = original
  check("a page can tell a background publish from a viewer", inside == true and during == false
    and menu.Background() == false)

  press("Semicolon"); tick(2)
  require("ext.loader"):Reload()
  check("unloading removes the kept window", stage.closes == 1 and stage.shown == nil
    and require("ext.ui.remote_panel").IsVisible() == false and B:GetStatus().update_listeners == 4,
    B:GetStatus().update_listeners)
end

-- ---------------------------------------------------------------- 13b2. smooth dancers, quiet clicks
section("dancers drawn every frame; clicks on the window kept from the game")
do
  -- the frame event of a fake Unity: '+' / '-' as xLua does it for a static event
  local event = { added = 0, removed = 0, fn = nil, fail = true }
  local engine = cs_real.UnityEngine
  engine.Application = setmetatable({}, { __index = function(_, key)
    if key ~= "onBeforeRender" then return nil end
    return function(op, fn)
      if event.fail then error("This type must add to CSharpCallLua: UnityEngine.Events.UnityAction") end
      if op == "+" then event.added = event.added + 1; event.fn = fn
      elseif op == "-" and event.fn == fn then event.removed = event.removed + 1; event.fn = nil end
    end
  end })
  engine.Quaternion = function(x, y, z, w) return { x, y, z, w } end
  engine.Vector3 = function(x, y, z) return { x = x, y = y, z = z } end
  local function frame(seconds)
    time.realtimeSinceStartup = time.realtimeSinceStartup + seconds
    if event.fn then event.fn() end
  end
  -- a stand-in made of plain tables
  local motion = require("ext.dances.motion").Load(ROOTN .. "/features/dance/songs/test_motion/motion/sway.apm")
  local function dancer()
    local bones = {}
    for _, name in ipairs(motion.bones) do
      bones[name] = { localRotation = false, localPosition = { x = 0, y = motion.root_rest[2], z = 0 },
        position = { x = 0, y = 1, z = 0 } }
    end
    return { bones = bones, actor = "clone:1" }
  end
  local actors = require("ext.dances.actors")
  actors.Configure({ Available = function() return true end, Anchor = function() return { x = 0, y = 0, z = 0, yaw = 0 } end,
    Roster = function() return {} end, Acquire = function() return dancer() end, Ready = function() return true end,
    Release = function() return true end })
  local adapter = require("ext.dances.native_adapter")
  local beat = require("ext.utils.render_beat")
  local entry = { song = "test_motion", loop = true, declaration = { motion = "sway.apm" } }
  local spine = motion.bones[3]

  local slow = dancer()
  local handle = assert(adapter.Begin(entry, "a", { actor = slow }))
  check("dancer starts", adapter.Update(handle, 1.0, false) == "playing")
  local written = slow.bones[spine].localRotation
  check("without a frame callback the tick draws", written ~= false and beat.Running() == false
    and type(beat.GetStatus().reason) == "string" and adapter.FrameStatus().per_frame == false, beat.GetStatus().reason)
  adapter.End(handle)

  event.fail = false
  time.realtimeSinceStartup = time.realtimeSinceStartup + 6          -- past the retry pause
  local smooth = dancer()
  handle = assert(adapter.Begin(entry, "b", { actor = smooth }))
  check("dancer on the frame callback", adapter.Update(handle, 1.0, false) == "playing" and event.added == 1
    and beat.Running() == true and smooth.bones[spine].localRotation == false)
  frame(1 / 144)
  local first = smooth.bones[spine].localRotation
  frame(1 / 144)
  local second = smooth.bones[spine].localRotation
  check("every frame shows a new pose", first ~= false and second ~= first and second[1] ~= first[1]
    and adapter.FrameStatus().dancers == 1)
  local expected = require("ext.dances.motion").Sample(motion, 1.0 + 2 / 144, true, {})
  check("the clock runs on between two ticks", math.abs(second[1] - expected[9]) < 1e-4
    and math.abs(second[4] - expected[12]) < 1e-4, second[1] - expected[9])
  adapter.Update(handle, 3.0, true)
  frame(1 / 60); local held = smooth.bones[spine].localRotation
  frame(1 / 60)
  check("a paused dancer holds still", smooth.bones[spine].localRotation == held)
  adapter.End(handle)
  -- the panel bridge's keep-alive stays on the event, so the event stays joined
  check("the frame callback is left with the last dancer", not beat.Has("ext.dances.native_adapter")
    and adapter.FrameStatus().dancers == 0 and beat.Has("ext.ui.remote_panel.keepalive") and event.fn ~= nil)
  local listener_errors = beat.GetStatus().errors
  beat.Add("broken", function() error("boom") end)
  frame(1 / 60); frame(1 / 60)
  check("a failing frame listener is dropped once", beat.GetStatus().errors == listener_errors + 1
    and not beat.Has("broken") and event.fn ~= nil)
  -- keeping the tick alive: frames with no loader tick in between make the callback run the tick
  local panel = require("ext.ui.remote_panel")
  local driven = panel.TickStatus().driven
  for _ = 1, 25 do frame(1 / 30) end
  local status = panel.TickStatus()
  check("a stalled tick is driven from the frame callback", status.driven > driven and status.stalled == true,
    status.driven - driven)
  local runs = status.driven
  frame(1 / 300)
  check("not faster than 30 a second", panel.TickStatus().driven == runs)
  rawget(_G, "LUAMOD_TICK")()
  frame(1 / 30)
  check("the loader's own tick takes over again", panel.TickStatus().stalled == false
    and panel.TickStatus().driven == runs)
  actors.Configure(nil)

  -- the in-game window asks the game to ignore the mouse while it is over the window
  local stage = { calls = {}, blocked = false, pointer = { x = -5, y = -5, down = false } }
  local surface = {
    Available = function() return true end,
    Open = function() return {} end, Draw = function() end, Close = function() stage.blocked = false; return true end,
    SetShown = function() end, SetCursorFree = function() end, KeepCursorFree = function() end,
    Pointer = function() return stage.pointer.x, stage.pointer.y, false, 0 end,
    BlockGameInput = function(_, value)
      stage.calls[#stage.calls + 1] = value
      if stage.refuse and value then return false, "refused" end
      stage.blocked = value; return true
    end,
    ReleaseGameInput = function() stage.released = true; return true end,
  }
  local menu_window = require("ext.ui.ingame_menu")
  menu_window.Configure(surface)
  press("Semicolon"); tick(2)
  check("open, mouse outside: the game keeps its controls", menu_window.GetStatus().open == true and stage.blocked == false)
  stage.pointer.x, stage.pointer.y = 100, 100; tick(1)
  check("mouse over the window: the game's controls are off", stage.blocked == true
    and menu_window.GetStatus().game_input_blocked == true)
  tick(3)
  check("asked once, not every tick", #stage.calls == 1, #stage.calls)
  stage.pointer.x = -50; tick(1)
  check("mouse leaves: the game has them back", stage.blocked == false and #stage.calls == 2)
  stage.refuse = true; stage.pointer.x = 100; tick(4)
  check("a refusal is not asked again every tick", #stage.calls == 3 and stage.blocked == false, #stage.calls)
  stage.refuse = false; stage.pointer.x = -50; tick(1); stage.pointer.x = 100; tick(1)
  check("asked again once the mouse came back", stage.blocked == true)
  press("Semicolon"); tick(2)
  check("hiding the window gives the controls back", stage.blocked == false
    and menu_window.GetStatus().game_input_blocked == false)
  press("Semicolon"); tick(2); stage.pointer.x = 100; tick(1)
  require("ext.loader"):Reload()
  check("unloading gives the controls back", stage.blocked == false and stage.released == true)
  engine.Application, engine.Quaternion, engine.Vector3 = nil, nil, nil
end

-- ---------------------------------------------------------------- 13b3. game interface contracts
section("game interface contracts")
do
  local contracts = require("ext.services.contracts")
  contracts.Reset()
  check("nothing is resolved by loading or by asking for the status", (function()
    for _, row in ipairs(contracts.Status()) do if row.state ~= "unchecked" then return false end end
    return #contracts.Status() >= 5
  end)())
  local reads = 0
  local manager = setmetatable({ ControllingHeroEntity = "handle" }, { __index = function(_, key)
    reads = reads + 1
    if key == "GetAllLocalHeroes" then return nil end
  end })
  cs_real.Lens = { Gameplay = { Modules = { BigWorld = { EntityManager = manager } } } }
  local value, why = contracts.Resolve("hero.entities")
  check("a missing member names itself", value == nil and why:find("GetAllLocalHeroes", 1, true) ~= nil
    and why:find("hero.entities", 1, true) ~= nil, why)
  rawset(manager, "GetAllLocalHeroes", function() return {} end)
  check("a failure is not retried at once", contracts.Resolve("hero.entities") == nil)
  time.realtimeSinceStartup = time.realtimeSinceStartup + 6
  check("but later", contracts.Resolve("hero.entities") == manager)
  local before = reads
  contracts.Resolve("hero.entities")
  check("a success is kept", reads == before)
  local _, absent = contracts.Resolve("input.mouse")
  check("a missing type says which part is missing", absent:find("Framework", 1, true) ~= nil, absent)
  check("unknown names are refused", select(2, contracts.Resolve("nope")):find("未登记", 1, true) ~= nil)
  local ok, raised = pcall(contracts.Require, "input.mouse")
  check("Require raises the reason", ok == false and tostring(raised):find("input.mouse", 1, true) ~= nil)
  local states = {}
  for _, row in ipairs(contracts.Status()) do states[row.name] = row.state end
  check("the status shows what was asked", states["hero.entities"] == "ok" and states["input.mouse"] == "missing"
    and states["physics.raycast_all"] == "unchecked")
  local page = require("ext.ui.feature_menu").Describe("system_status")
  local text = table.concat(page.status or {}, "\n")
  check("the status page lists the broken interfaces", text:find("input.mouse", 1, true) ~= nil
    and text:find("游戏接口", 1, true) ~= nil, text)
  cs_real.Lens = nil
  contracts.Reset()

  -- stand-in rules (pure) and the character leases
  local policy = assert(loadfile(ROOT .. "\\features\\dance\\native\\code\\standin_policy.lua"))()
  check("component type names are read from their text",
    policy.TypeName("hair (MagicaCloth2.MagicaCloth) : 123") == "MagicaCloth2.MagicaCloth"
    and policy.TypeName("standin (Lens.Gameplay.ModelControl)") == "Lens.Gameplay.ModelControl"
    and policy.TypeName("odd") == "?")
  check("cloth scripts stay unless cloth is off", policy.KeepScript("MagicaCloth2.MagicaCapsuleCollider", {})
    and not policy.KeepScript("MagicaCloth2.MagicaCloth", { cloth = false })
    and not policy.KeepScript("Lens.Gameplay.ModelControl", {}) and policy.IsCloth("MagicaCloth2.MagicaCloth"))
  check("weapons are told apart from bones", policy.IsWeaponSocket("RightHandWeapon")
    and not policy.IsWeaponSocket("RightHand") and not policy.LooksLikeWeapon("LeftWorldWeapon")
    and policy.LooksLikeWeapon("pre_wp_bow01") and policy.LooksLikeWeapon("Weapon_Bow")
    and not policy.LooksLikeWeapon("mesh_hair") and not policy.LooksLikeWeapon("Hips"))
  check("expression overlays stay off", policy.RevealRenderer("mesh_cloth") and not policy.RevealRenderer("mesh_exp_eyel"))
  check("cloth weight is clamped or left to the game", policy.ClothWeight({ cloth_weight = 3 }) == 1
    and policy.ClothWeight({ cloth_weight = -1 }) == 0 and policy.ClothWeight({}) == nil and policy.ClothWeight(nil) == nil)

  local leases = require("ext.services.leases")
  local token = leases.Acquire(4711, "dancer")
  local refused, holder = leases.Acquire(4711, "wardrobe")
  check("a character has one driver at a time", token ~= nil and refused == nil and holder == "dancer"
    and leases.Holder(4711) == "dancer" and leases.Owns(4711, "dancer", token))
  check("only the holder gives it back", leases.Release(4711, "wardrobe", token) == false
    and leases.Release(4711, "dancer", token + 1) == false and leases.Release(4711, "dancer", token) == true
    and leases.Holder(4711) == nil)
  leases.Acquire(1, "dancer"); leases.Acquire(2, "dancer"); leases.Acquire(3, "other")
  check("an unloading module drops what it holds", leases.ReleaseAll("dancer") == 2 and leases.Holder(3) == "other")
  leases.ReleaseAll("other")
  check("bad requests are refused", leases.Acquire(nil, "x") == nil and leases.Acquire(5, "") == nil
    and leases.Count() == 0)
end

-- ---------------------------------------------------------------- 13b4. free camera
section("free camera: camera arithmetic, shared input switch, camera rig")
do
  local applied, apply_error = apply("ext.camera.free_camera", true)
  check("the free camera module loads", applied == true
    and selection().IsEffective("ext.camera.free_camera"), tostring(apply_error) .. " " .. tostring(health().message))
  local maths = require("ext.utils.camera_math")
  local function near(a, b, eps) return math.abs(a - b) < (eps or 1e-4) end
  local x, y, z, w = maths.Quat(0, 90, 0)
  check("Euler angles as Unity has them", near(x, 0) and near(y, math.sqrt(0.5)) and near(z, 0) and near(w, math.sqrt(0.5)))
  x, y, z, w = maths.Quat(30, 0, 0)
  check("pitch turns about x", near(x, math.sin(math.rad(15))) and near(w, math.cos(math.rad(15))) and near(y, 0))
  local fx, fy, fz = maths.Forward(90, 0)
  local dx, dy, dz = maths.Forward(0, 90)
  check("forward: yaw 90 looks along +x, pitch 90 looks down", near(fx, 1) and near(fz, 0) and near(dy, -1))
  local yaw, pitch = maths.LookAngles(maths.Forward(-35, 20))
  check("look angles undo forward", near(yaw, -35) and near(pitch, 20))
  local rx, rz = maths.RotateY(0, 1, 90)
  check("turning a point like yaw", near(rx, 1) and near(rz, 0) and near(maths.Wrap(190), -170) and near(maths.LerpAngle(170, -170, 0.5), 180))
  local pose = { x = 0, y = 0, z = 0, yaw = 0, pitch = 0, roll = 0, fov = 60 }
  maths.Fly(pose, { forward = 1 }, 0.1, { speed = 5 })
  check("flying forward 0.1 s at 5 m/s", near(pose.z, 0.5) and near(pose.x, 0))
  maths.Fly(pose, { right = 1, up = 1, fast = true, zoom = 1 }, 0.1, { speed = 5, zoom_speed = 30 })
  check("sideways, up, faster, zoom", near(pose.x, 2) and near(pose.y, 2) and near(pose.fov, 63))
  maths.Fly(pose, { forward = 1 }, 5, { speed = 5 })
  check("a long hitch moves at most 0.1 s", near(pose.z, 1.0))
  maths.Fly(pose, { look_y = 200 }, 0.016, {})
  check("pitch stops short of straight down", pose.pitch == 89)
  local leashed = maths.Copy(pose); leashed.x = 300
  local _, pulled = maths.Leash(leashed, { x = 0, y = 0, z = 0 }, 100)
  check("the leash pulls the view back", pulled and near(math.sqrt(leashed.x ^ 2 + leashed.y ^ 2 + leashed.z ^ 2), 100))
  local orbit = maths.Orbit({ x = 1, y = 2, z = 3 }, 45, 10, 4)
  check("orbit stands at the distance, looking at the target", near(math.sqrt((orbit.x - 1) ^ 2 + (orbit.y - 2) ^ 2 + (orbit.z - 3) ^ 2), 4)
    and near(orbit.yaw, 45))
  local spots = { { x = 0, y = 0, z = 0, yaw = 170, pitch = 0, roll = 0, fov = 40 },
    { x = 10, y = 0, z = 0, yaw = -170, pitch = 10, roll = 0, fov = 60 }, { x = 10, y = 0, z = 10, yaw = -90, pitch = 0, roll = 0, fov = 60 } }
  local start, done0 = maths.PathSample(spots, 0, 2)
  local middle = maths.PathSample(spots, 2, 2)
  local finish, done = maths.PathSample(spots, 4, 2)
  check("a path starts and ends on its spots and passes the middle one", near(start.x, 0) and not done0
    and near(middle.x, 10) and near(middle.z, 0) and near(finish.z, 10) and done)
  local turn = maths.PathSample({ spots[1], spots[2] }, 1, 2)
  check("angles take the short way", math.abs(maths.Wrap(turn.yaw - 180)) < 1e-3 and near(turn.fov, 50))

  -- the game's controls: one switch, several holders
  local block = require("ext.services.input_block")
  local game = { forbids = 0, lifts = 0, set = false, refuse_lift = false }
  block.Configure({ Forbid = function() game.forbids = game.forbids + 1; game.set = true; return 2 end,
    Lift = function(map) game.lifts = game.lifts + 1; if game.refuse_lift then return false end; game.set = false; return map == 2 end })
  block.Hold("menu"); block.Hold("camera"); block.Hold("menu")
  check("the switch is set once for every holder", game.forbids == 1 and block.Blocked() and #block.Holders() == 2)
  block.Release("menu")
  check("one holder letting go keeps it set", game.set and game.lifts == 0 and block.Held("camera"))
  game.refuse_lift = true
  local released, why = block.Release("camera")
  check("a failed lift keeps the hold", released == false and block.Held("camera") and type(why) == "string")
  game.refuse_lift = false
  check("and works the next time", block.Release("camera") == true and not game.set and not block.Blocked())
  block.Hold("x"); block.Hold("y")
  check("everything let go at once", block.ReleaseAll() == true and #block.Holders() == 0 and not game.set)

  -- the rig: a fake camera and Unity's frame event
  local event = { fn = nil }
  local engine = cs_real.UnityEngine
  engine.Application = setmetatable({}, { __index = function(_, key)
    if key ~= "onBeforeRender" then return nil end
    return function(op, fn) if op == "+" then event.fn = fn elseif op == "-" and event.fn == fn then event.fn = nil end end
  end })
  time.realtimeSinceStartup = time.realtimeSinceStartup + 6
  local camera = { game = { x = 5, y = 1, z = 5, yaw = 10, pitch = 5, roll = 0, fov = 50 }, written = {}, fov_reset = nil }
  local rig = require("ext.utils.camera_rig")
  rig.Configure({ Read = function() return maths.Copy(camera.game) end,
    Write = function(p) camera.written[#camera.written + 1] = maths.Copy(p) end,
    SetFov = function(f) camera.fov_reset = f end, DeltaTime = function() return 0.1 end })
  local seen = {}
  local token = rig.Take("ext.test.camera", function(dt, game_pose)
    seen[#seen + 1] = dt
    local p = maths.Copy(game_pose); p.y = p.y + 2; p.fov = 30; return p
  end)
  check("taking the camera", token ~= nil and event.fn ~= nil and rig.Holder() == "ext.test.camera")
  event.fn(); event.fn()
  check("every frame draws the owner's pose on top of the game's", #camera.written == 2 and camera.written[2].y == 3
    and seen[1] == 0.1)
  local refused, holder = rig.Take("ext.test.other", function() end)
  check("a second owner is told who has it", refused == nil and holder == "ext.test.camera")
  rig.Release(token)
  event.fn = event.fn
  check("letting go stops the writes and puts the lens back", not require("ext.utils.render_beat").Has("ext.utils.camera_rig")
    and camera.fov_reset == 50
    and rig.Holder() == nil)
  local quiet = rig.Take("ext.test.quiet", function() return nil end)
  event.fn()
  check("an owner may leave a frame to the game", #camera.written == 2)
  rig.Release(quiet)

  -- the free camera on top of both
  local keys = {}
  local anchor = { x = 0, y = 0, z = 0 }
  local free = require("ext.camera.free_camera")
  free.Configure({ Key = function(name) return keys[name] == true end, Mouse = function() return 0, 0, 0, false end,
    Anchor = function() return anchor end, Scene = function() return "Main" end })
  game.forbids, game.lifts = 0, 0
  check("start: the camera is taken and the game's controls are off", free.Start() == true and free.Active()
    and game.set and block.Held("ext.camera.free_camera") and rig.Holder() == "ext.camera.free_camera")
  event.fn()
  local status = free.GetStatus()
  check("it starts where the game camera is", status.pose and near(status.pose.x, 5) and near(status.pose.fov, 50))
  keys.W = true; event.fn(); keys.W = nil
  local moved = free.GetStatus().pose
  local fx2, _, fz2 = maths.Forward(10, 5)
  check("W flies forward at the chosen speed", near(moved.x, 5 + fx2 * 0.5, 1e-3) and near(moved.z, 5 + fz2 * 0.5, 1e-3)
    and camera.written[#camera.written].x == moved.x)
  keys.E = true; keys.LeftShift = true; event.fn(); keys.E = nil; keys.LeftShift = nil
  check("E rises, Shift is four times as fast", near(free.GetStatus().pose.y - moved.y, 2 + select(2, maths.Forward(10, 5)) * 0, 1e-3))
  anchor = { x = 500, y = 0, z = 0 }
  event.fn()
  check("the view stays near the character", free.GetStatus().leashed == true)
  anchor = { x = 0, y = 0, z = 0 }
  local menu = require("ext.ui.feature_menu")
  local saved = menu.Invoke("free_camera", "save")
  keys.D = true; event.fn(); event.fn(); keys.D = nil
  local saved2 = menu.Invoke("free_camera", "save")
  local page = menu.Describe("free_camera")
  check("spots are saved and listed", saved and saved2 and #page.items == 2 and page.items[2].selected
    and page.status[1]:find("自由相机：开", 1, true) ~= nil)
  check("travel through the spots", menu.Invoke("free_camera", "path") == true and free.GetStatus().mode == "path")
  for _ = 1, 40 do event.fn() end
  check("the path ends on the last spot and flying goes on", free.GetStatus().mode == "fly")
  check("orbit round the character", menu.Invoke("free_camera", "mode_orbit") == true)
  event.fn()
  local around = free.GetStatus().pose
  local distance = math.sqrt(around.x ^ 2 + (around.y - 1.2) ^ 2 + around.z ^ 2)
  keys.LeftArrow = true; event.fn(); keys.LeftArrow = nil
  local turned = free.GetStatus().pose
  check("orbit keeps its distance while turning", near(math.sqrt(turned.x ^ 2 + (turned.y - 1.2) ^ 2 + turned.z ^ 2), distance, 1e-3)
    and (turned.x ~= around.x or turned.z ~= around.z))
  check("going to a spot", menu.Invoke("free_camera", "select", page.items[1].id) == true and free.GetStatus().mode == "fly")
  check("a refusal when another feature has the camera", (function()
    free.Stop()
    local other = rig.Take("ext.test.dance", function() end)
    local ok, message = free.Start()
    rig.Release(other)
    return ok == false and tostring(message):find("ext.test.dance", 1, true) ~= nil
  end)())
  check("stop: camera and controls back", free.Active() == false and not game.set and rig.Holder() == nil
    and not require("ext.utils.render_beat").Has("ext.utils.camera_rig"))
  check("delete a spot", menu.Invoke("free_camera", "select", page.items[1].id) and menu.Invoke("free_camera", "delete") == true
    and #menu.Describe("free_camera").items == 1)
  free.Stop()
  menu.Invoke("free_camera", "select", menu.Describe("free_camera").items[1].id)
  menu.Invoke("free_camera", "delete")
  free.Stop()
  -- the window draws grouped buttons, switches that are on, and details on the right
  local layout = require("ext.ui.menu_layout")
  local built = layout.Build({ categories = { { id = "photography", label = "拍摄", pages = { { id = "p", label = "P", caption = "P",
    status = { "x" }, actions = { { id = "a", label = "开", group = "镜头", active = true }, { id = "b", label = "关", group = "镜头" },
      { id = "c", label = "存", group = "机位" } },
    items = { { id = "1", label = "机位 1", detail = "1, 2, 3" } }, item_action = "select" } } } } }, { page = "p" })
  local labels, buttons, detail = {}, {}, nil
  for index, command in ipairs(built.commands) do
    if command.kind == "text" and (command.text == "镜头" or command.text == "机位") then labels[command.text] = command end
    if command.kind == "text" and (command.text == "开" or command.text == "关" or command.text == "存") then
      buttons[command.text] = { text = command, back = built.commands[index - 1] }
    end
    if command.kind == "text" and command.text == "1, 2, 3" then detail = command end
  end
  check("each group starts a row under its label", labels["镜头"] and labels["机位"] and buttons["存"].text.y > buttons["开"].text.y
    and buttons["开"].text.y == buttons["关"].text.y and buttons["存"].text.x == buttons["开"].text.x
    and labels["机位"].y == buttons["存"].text.y)
  check("a switch that is on stands out", buttons["开"].back.color[3] ~= buttons["关"].back.color[3])
  check("item details sit on the right", detail ~= nil and detail.align == "right")
  free.Configure(nil); rig.Configure(nil); block.Configure(nil)
  apply("ext.camera.free_camera", false)
  engine.Application = nil
end

-- ---------------------------------------------------------------- 13b4b. one owner per replaced function
section("one module per replaced function")
do
  local lifecycle = require("ext.utils.lifecycle")
  local target = { run = function() return "game" end }
  local conflicts = lifecycle.GetReport().hookConflicts or 0
  local original = lifecycle.InstallHook(target, "run", function() return "a" end, "target.run", "ext.test.hook_a")
  check("the first module replaces the function", target.run() == "a" and original() == "game"
    and lifecycle.HookHolder(target, "run") == "ext.test.hook_a")
  local refused, why = pcall(lifecycle.InstallHook, target, "run", function() return "b" end, "target.run", "ext.test.hook_b")
  check("a second module is refused with the holder's name", refused == false and target.run() == "a"
    and tostring(why):find("ext.test.hook_a", 1, true) ~= nil and lifecycle.GetReport().hookConflicts == conflicts + 1)
  check("the holder may replace it again", pcall(lifecycle.InstallHook, target, "run", function() return "a2" end, "target.run",
    "ext.test.hook_a") and target.run() == "a2")
  local unloaded = lifecycle.UnloadOwners({ ["ext.test.hook_a"] = true })
  check("unloading gives the game's function back", unloaded and target.run() == "game" and lifecycle.HookHolder(target, "run") == nil)
  check("then another module may have it", pcall(lifecycle.InstallHook, target, "run", function() return "b" end, "target.run",
    "ext.test.hook_b") and target.run() == "b")
  lifecycle.UnloadOwners({ ["ext.test.hook_b"] = true })
  check("and gives it back too", target.run() == "game")
end

-- ---------------------------------------------------------------- 13b5. dance face, camera, music
section("dance: facial expressions, camera work and music")
do
  local function near(a, b, eps) return type(a) == "number" and math.abs(a - b) < (eps or 1e-4) end
  local motions = require("ext.dances.motion")
  local folder = ROOTN .. "/features/dance/songs/test_motion/motion/"
  local function write_track(name, header, rows)
    local parts = { require("ext.utils.json").encode(header), "\n" }
    for _, row in ipairs(rows) do parts[#parts + 1] = string.pack("<" .. string.rep("f", #row), table.unpack(row)) end
    local file = assert(io.open(folder .. name, "wb")); file:write(table.concat(parts)); file:close()
  end
  write_track("t.apf", { format = "apf1", fps = 30, frames = 3, shapes = { "mesh_head/talk_a", "mesh_eyebrow/eyebrow_up", "mesh_head/nope" } },
    { { 0, 10, 0 }, { 50, 20, 0 }, { 100, 30, 0 } })
  write_track("t.apc", { format = "apc1", fps = 30, frames = 3 },
    { { 0, 1, 2, 170, 0, 0, 30, 0 }, { 0, 1, 4, -170, 10, 0, 40, 0 }, { 5, 1, 4, 0, 0, 0, 50, 1 } })
  local face = assert(motions.LoadTrack(folder .. "t.apf", "apf1"))
  local camera_track = assert(motions.LoadTrack(folder .. "t.apc", "apc1"))
  local weights = motions.SampleFace(face, 0.5 / 30, {})
  check("face weights blend between frames", near(weights[1], 25) and near(weights[2], 15) and face.channels == 3)
  local pose = motions.SampleCamera(camera_track, 0.5 / 30)
  check("camera poses blend, angles the short way", near(pose.z, 3) and near(math.abs(pose.yaw), 180) and near(pose.fov, 35)
    and near(pose.pitch, 5))
  local held = motions.SampleCamera(camera_track, 1.5 / 30)
  check("a cut is not blended into", near(held.x, 0) and near(held.fov, 40))
  check("past the end the last frame holds", near(motions.SampleCamera(camera_track, 9).fov, 50))
  check("a wrong format or length is refused", motions.ParseTrack(read(folder .. "t.apc"), "apf1") == nil
    and motions.ParseTrack(read(folder .. "t.apc"):sub(1, -5), "apc1") == nil)

  -- the adapter with a stand-in that has a face, a camera and the song's music
  local event = { fn = nil }
  local engine = cs_real.UnityEngine
  engine.Application = setmetatable({}, { __index = function(_, key)
    if key ~= "onBeforeRender" then return nil end
    return function(op, fn) if op == "+" then event.fn = fn elseif op == "-" and event.fn == fn then event.fn = nil end end
  end })
  require("ext.utils.render_beat").Rejoin()          -- the panel's keep-alive is on the old fake event
  engine.Quaternion = function(x, y, z, w) return { x, y, z, w } end
  engine.Vector3 = function(x, y, z) return { x = x, y = y, z = z } end
  engine.SkinnedMeshRenderer = "SkinnedMeshRenderer"
  local had_typeof = rawget(_G, "typeof")
  typeof = function(value) return value end
  time.realtimeSinceStartup = time.realtimeSinceStartup + 6
  local motion = motions.Load(folder .. "sway.apm")
  local function renderer(name, shapes)
    return { name = name, weights = {}, sharedMesh = { GetBlendShapeIndex = function(_, shape) return shapes[shape] or -1 end },
      SetBlendShapeWeight = function(self, index, value) self.weights[index] = value end }
  end
  local head, brow = renderer("mesh_head", { talk_a = 4 }), renderer("mesh_eyebrow", { eyebrow_up = 1 })
  local function dancer()
    local bones = {}
    for _, name in ipairs(motion.bones) do
      bones[name] = { localRotation = false, localPosition = { x = 0, y = motion.root_rest[2], z = 0 }, position = { x = 10, y = 1, z = 0 } }
    end
    local model = { transform = { position = { x = 10, y = 0, z = 0 }, eulerAngles = { y = 90 } } }
    function model:GetComponentsInChildren() return { Length = 2, [0] = head, [1] = brow } end
    return { bones = bones, actor = "clone:1", model = model }
  end
  local actors = require("ext.dances.actors")
  actors.Configure({ Available = function() return true end, Anchor = function() return { x = 10, y = 0, z = 0, yaw = 90 } end,
    Roster = function() return {} end, Acquire = function() return dancer() end, Ready = function() return true end,
    Release = function() return true end })
  local camera = { written = {} }
  local rig = require("ext.utils.camera_rig")
  rig.Configure({ Read = function() return { x = 0, y = 5, z = 0, yaw = 0, pitch = 0, roll = 0, fov = 60 } end,
    Write = function(p) camera.written[#camera.written + 1] = p end, SetFov = function() end, DeltaTime = function() return 1 / 60 end })
  local sound = { loads = 0, plays = {}, seeks = {}, pauses = {}, stops = 0, time = 0 }
  local media = require("ext.dances.dance_media")
  media.Configure({
    Load = function(path) sound.loads = sound.loads + 1; sound.path = path; return "clip" end,
    Play = function(clip, seconds, volume) sound.plays[#sound.plays + 1] = { clip = clip, at = seconds, volume = volume }; sound.time = seconds; return { id = 1 } end,
    Time = function() return sound.time end,
    Seek = function(_, seconds) sound.seeks[#sound.seeks + 1] = seconds; sound.time = seconds end,
    Pause = function(_, paused) sound.pauses[#sound.pauses + 1] = paused end,
    Stop = function() sound.stops = sound.stops + 1 end,
  })
  media.SetCamera(true); media.SetMusic(true)
  local adapter = require("ext.dances.native_adapter")
  local entry = { song = "test_motion", loop = false,
    declaration = { motion = "sway.apm", face = "t.apf", camera = "t.apc", music = "song.apa" } }
  local actor = dancer()
  local handle = assert(adapter.Begin(entry, "lead", { actor = actor }))
  check("the dancer starts and leads the song", adapter.Update(handle, 0, false) == "playing" and media.IsLead(handle)
    and media.GetStatus().camera_track == true)
  check("the song's camera takes the view", rig.Holder() == "ext.dances.dance_media" and media.GetStatus().camera_active)
  check("the music is loaded and started at the dance time", sound.loads == 1 and #sound.plays == 1 and sound.plays[1].at == 0
    and sound.path:find("/data/features/dance/playback/music/song.apa", 1, true) ~= nil and near(sound.plays[1].volume, 0.8))
  local second = assert(adapter.Begin(entry, "second", { actor = dancer() }))
  adapter.Update(second, 0, false)
  check("a second dancer does not lead", not media.IsLead(second) and sound.loads == 1)
  event.fn()
  check("the face follows the track", near(head.weights[4], 0, 1) and brow.weights[1] ~= nil)
  local shot = camera.written[#camera.written]
  -- stage at (10, 0, 0) facing yaw 90: the track's +z is the world's +x
  check("the camera stands in the stage's space", shot and near(shot.x, 12, 0.05) and near(shot.z, 0, 0.05) and near(shot.y, 1, 0.05)
    and near(((shot.yaw - 260) % 360 + 360) % 360, 0, 0.5))
  adapter.Update(handle, 1 / 30, false)
  event.fn()
  check("one frame later the face has moved", near(head.weights[4], 50, 5))
  sound.time = 0.02
  adapter.Update(handle, 2.0, false)
  check("music that drifted is put back in step", sound.seeks[#sound.seeks] == 2.0)
  local seeks = #sound.seeks
  sound.time = 2.05
  adapter.Update(handle, 2.0 + 1 / 60, false)
  check("small differences are left alone", #sound.seeks == seeks)
  adapter.Update(handle, 2.1, true)
  check("pausing the dance pauses the music", sound.pauses[#sound.pauses] == true)
  adapter.Update(handle, 2.1, false)
  check("and resumes it", sound.pauses[#sound.pauses] == false)
  media.SetCamera(false)
  check("switching the camera off gives the view back at once", rig.Holder() == nil)
  media.SetCamera(true)
  adapter.Update(handle, 2.2, false)
  check("and on again takes it", rig.Holder() == "ext.dances.dance_media")
  adapter.End(second)
  check("the second dancer leaving changes nothing", rig.Holder() == "ext.dances.dance_media" and sound.stops == 0)
  adapter.End(handle)
  check("the lead leaving ends camera and music", rig.Holder() == nil and sound.stops == 1 and not media.GetStatus().lead)
  -- something else holds the camera: the dance plays without taking it
  local other = rig.Take("ext.test.free", function() end)
  local third = assert(adapter.Begin(entry, "third", { actor = dancer() }))
  adapter.Update(third, 0, false)
  check("the free camera keeps the view", rig.Holder() == "ext.test.free" and media.GetStatus().camera_refused == "ext.test.free")
  adapter.End(third); rig.Release(other)
  -- no music file: one notice, the dance goes on
  media.Configure({ Load = function() return nil, "音乐文件打不开" end, Play = function() error("not reached") end,
    Time = function() return 0 end, Seek = function() end, Pause = function() end, Stop = function() end })
  local fourth = assert(adapter.Begin(entry, "fourth", { actor = dancer() }))
  check("without its music the dance still plays", adapter.Update(fourth, 0, false) == "playing"
    and media.GetStatus().music_state == "failed")
  adapter.End(fourth)
  media.Configure(nil); rig.Configure(nil); actors.Configure(nil)
  typeof = had_typeof
  engine.Application, engine.Quaternion, engine.Vector3, engine.SkinnedMeshRenderer = nil, nil, nil, nil
end

-- ---------------------------------------------------------------- 13c. motion files
section("motion files")
do
  local motions = assert(loadfile(ROOT .. "\\features\\dance\\native\\code\\motion.lua"))()
  local function near(a, b, tolerance) return math.abs(a - b) < (tolerance or 1e-5) end
  local sway, sway_error = motions.Load(ROOTN .. "/features/dance/songs/test_motion/motion/sway.apm")
  check("the shipped test motion loads", sway ~= nil and sway.frames == 240 and sway.fps == 30 and #sway.bones == 22
    and sway.bones[1] == "Hips" and sway.root_index == 1 and sway.stride == 12 + 16 * 22 and near(sway.duration, 8),
    sway_error)
  local pose = motions.Sample(sway, 0, true, {})
  local length = math.sqrt(pose[1] ^ 2 + pose[2] ^ 2 + pose[3] ^ 2 + pose[4] ^ 2)
  check("a pose is unit rotations and a root position", near(length, 1, 1e-3) and #pose == 88
    and near(pose.py, sway.root_rest[2], 1e-3) and near(pose.px, sway.root_rest[1], 0.05))
  local first = { pose[25], pose[26], pose[27], pose[28] }
  local wrapped = motions.Sample(sway, 8, true, {})
  check("a looping motion comes back to its first frame", near(wrapped[25], first[1]) and near(wrapped[28], first[4])
    and near(wrapped.py, pose.py))
  local clamped = motions.Sample(sway, 99, false, {})
  local last = motions.Sample(sway, 239 / 30, false, {})
  check("a motion that does not loop holds its last frame", near(clamped[29], last[29]) and near(clamped.py, last.py))
  local a, b = motions.Sample(sway, 30 / 30, true, {}), motions.Sample(sway, 31 / 30, true, {})
  local middle = motions.Sample(sway, 30.5 / 30, true, {})
  check("frames are blended", near(middle.py, (a.py + b.py) / 2, 1e-5)
    and math.abs(middle[29] - (a[29] + b[29]) / 2) < 1e-3)
  local header = '{"format":"apm1","fps":30,"frames":2,"bones":["A"],"root":"A","root_rest":[0,1,0]}\n'
  local body = string.pack("<fff ffff", 0, 1, 0, 0, 0, 0, 1) .. string.pack("<fff ffff", 0, 2, 0, 0, 0, 0, -1)
  local tiny = motions.Parse(header .. body)
  local half = motions.Sample(tiny, 0.5 / 30, false, {})
  check("blending takes the short way round", tiny ~= nil and near(half.py, 1.5) and near(math.abs(half[4]), 1))
  check("damaged files are refused with a reason", select(1, motions.Parse(header .. body:sub(1, -2))) == nil
    and select(2, motions.Parse(header .. body:sub(1, -2))):find("长度", 1, true) ~= nil
    and select(1, motions.Parse("not a motion")) == nil and select(1, motions.Parse('{"format":"x"}\n')) == nil
    and select(1, motions.Load(ROOTN .. "/features/dance/songs/test_motion/motion/missing.apm")) == nil)
end

-- ---------------------------------------------------------------- 14. services
section("paths, storage, json, logs, keyboard")
local paths = require("ext.utils.paths")
check("runtime/logs prefix", paths.Resolve("runtime/logs/x.jsonl") == ROOTN .. "/data/system/services/logs/x.jsonl")
check("runtime/settings prefix", paths.Resolve("runtime/settings/a.json") == ROOTN .. "/data/system/config/settings/a.json")
check("runtime routed by feature keyword", paths.Resolve("runtime/environment_report.json")
  == ROOTN .. "/data/features/utilities/diagnostics/state/environment_report.json")
check("runtime default area", paths.Resolve("runtime/foo.json") == ROOTN .. "/data/system/services/state/foo.json")
check("module path by legacy file name", paths.Resolve("ext/loader.lua") == ROOTN .. "/system/bootstrap/code/loader.lua")
check("absolute root path normalized", paths.Resolve(ROOT .. "\\system\\x.txt") == ROOTN .. "/system/x.txt")
check("resolve is idempotent", paths.Resolve(paths.Resolve("runtime/foo.json")) == paths.Resolve("runtime/foo.json"))
check("runtime escape refused", pcall(paths.Resolve, "runtime/../x") == false)
check("existing directory", paths.EnsureDirectory("runtime/logs") == true)
local made, make_error = paths.EnsureDirectory(ROOTN .. "/data/system/services/state/never/created")
check("missing directory reported, not thrown", made == false and type(make_error) == "string")
check("unregistered directory refused", select(1, paths.EnsureDirectory(ROOTN .. "/elsewhere/x")) == false)

local storage = require("ext.services.storage")
local document = storage.Path("runtime/test_document.json")
check("json write", storage.WriteJson(document, { a = 1, list = { "x", "y" }, nested = { ok = true } }) == true)
check("json overwrite", storage.WriteJson(document, { a = 2, text = "引号\"和\n换行" }) == true)
local loaded = storage.ReadJson(document)
check("json read back", type(loaded) == "table" and loaded.a == 2 and loaded.text == "引号\"和\n换行" and loaded.list == nil)
check("no temporary file left", read(document .. ".tmp-1") == nil and read(document .. ".tmp-2") == nil)
check("read limit enforced", select(1, storage.Read(document, 4)) == nil)
check("path escape refused", pcall(storage.Path, "../x") == false and pcall(storage.Path, "C:/x") == false)

local json = require("ext.utils.json")
local round = json.decode(json.encode({ n = 1.5, i = 42, t = true, f = false, s = "a\tb\\c/d", arr = { 1, 2, 3 },
  empty_array = json.array({}), empty_object = {}, deep = { { k = "v" } } }))
check("json round trip", round.n == 1.5 and round.i == 42 and round.t == true and round.f == false
  and round.s == "a\tb\\c/d" and #round.arr == 3 and round.deep[1].k == "v")
check("json empty array kept", json.encode(round.empty_array) == "[]" and json.encode(round.empty_object) == "{}")
check("json sorted keys", json.encode({ b = 1, a = 2 }) == '{"a":2,"b":1}')
check("json unicode escapes", json.decode('"\\u4e2d\\ud83d\\ude00"') == "中😀")
check("json null and numbers", json.decode('{"a":null,"b":-1.5e2,"c":[]}').b == -150)
check("json rejects garbage", pcall(json.decode, '{"a":1,}') == false and pcall(json.decode, '[1 2]') == false
  and pcall(json.decode, '{"a":1} x') == false and pcall(json.decode, "") == false)
check("json rejects cycles", (function() local t = {}; t.self = t; return pcall(json.encode, t) end)() == false)

local logs = require("ext.services.logs")
local before = logs.Status()
for _ = 1, 5 do logs.Append("info", "test", "state", "same message") end
for index = 1, 40 do logs.Append("info", "test", "burst", "message " .. index) end
check("log flush", logs.Flush() == true)
local after = logs.Status()
check("identical records coalesced", after.suppressed - before.suppressed >= 4, after.suppressed - before.suppressed)
check("burst summarized, not dropped silently", after.accepted - before.accepted < 45 and after.pending == 0)
local recent = logs.Recent(200)
local storm = false
for _, record in ipairs(recent) do if record.phase == "storm_summary" then storm = true end end
check("storm summary recorded", storm)
check("secrets redacted", (function()
  logs.Append("error", "test", "secret", "token", "access_token=abc123 Bearer xyz.123"); logs.Flush()
  local last = logs.Recent(1)[1]
  return last.details:find("abc123", 1, true) == nil and last.details:find("xyz.123", 1, true) == nil
end)())
local operation = logs.BeginOperation("test")
logs.Append("info", "test", "op", "inside operation"); logs.Flush()
check("operation correlation", logs.Recent(1)[1].operation_id == operation.id)
logs.EndOperation(operation)

local keyboard = require("ext.utils.keyboard")
keys_down.F3 = true
check("keyboard polling", keyboard.Available() and keyboard.GetKeyDown(keyboard.KeyCode.F3) == true
  and keyboard.GetKeyDown(keyboard.KeyCode.F5) == false and keyboard.GetChordDown(keyboard.KeyCode.F3, {}) == true)
keys_down.F3 = nil

local resolver = require("ext.foundation.activation.resolver")
local cyclic = { core = {}, entries = { a = { requires = { "b" } }, b = { requires = { "a" } },
  page = { requires = {}, ui_requires = { "late" } }, late = { requires = {} }, old = { retired = true } } }
check("dependency cycle detected", select(1, resolver.Resolve(cyclic, { "a" })) == nil)
local lazy = resolver.Resolve(cyclic, { "page", "old" })
check("page prerequisite enabled but not loaded eagerly", lazy.effective.late == true and not has(lazy.order, "late")
  and lazy.effective.old == nil and #lazy.explicit == 1)
check("option types validated", select(1, resolver.Resolve(cyclic, {}, { x = "yes" })) == nil)

local listener_module = require("ext.foundation.lifecycle.listener")
local slot_module = require("ext.foundation.lifecycle.slot")
local lifecycle = require("ext.utils.lifecycle")
local fired, cell = 0, "original"
local owned = listener_module.New(B.beats.update, function() fired = fired + 1 end,
  function(stop) lifecycle.AddCleanup(stop, "test listener", "test.owner") end)
local slot = slot_module.New(lifecycle, "test.owner", function() return cell end, function(value) cell = value end)
slot.Use("replacement")
tick(3)
check("owned listener and slot active", fired == 3 and cell == "replacement" and owned.active)
local unloaded, unload_error = lifecycle.UnloadOwners({ ["test.owner"] = true })
tick(3)
check("owner-scoped unload", unloaded == true and fired == 3 and cell == "original", unload_error)

-- ---------------------------------------------------------------- 15. shutdown
section("shutdown leaves nothing behind")
local stopped, stop_error = B:Shutdown()
check("shutdown confirmed", stopped == true, stop_error)
local leftovers = {}
for name in pairs(package.loaded) do
  if type(name) == "string" and (name:sub(1, 4) == "ext." or name:sub(1, 7) == "config.") then leftovers[#leftovers + 1] = name end
end
check("no managed module left", #leftovers == 0, table.concat(leftovers, ","))
check("searcher removed", #package.searchers == initial_searchers)
local globals = {}
for _, name in ipairs({ "__EXT_MANAGED_BOOTSTRAP", "__EXT_LUA_ROOT", "__EXT_LAYOUT", "__EXT_APPLIED_FILE_SELECTION",
  "__EXT_FILE_SELECTION_HEALTH", "__EXT_RELOADING", "__EXT_PANEL_SESSION", "__EXT_INGAME_MENU_SESSION", "LUAMOD",
  "LUAMOD_TICK", "UpdateBeat",
  "LateUpdateBeat" }) do
  if rawget(_G, name) ~= nil then globals[#globals + 1] = name end
end
check("globals released", #globals == 0, table.concat(globals, ","))
check("beats empty", B.beats.update:Count() == 0 and B.beats.late:Count() == 0)
check("fixtures untouched", TEST_TARGET.greet() == "original" and TEST_GLOBAL_FN() == "original")
main_ok, main_result = run_pack()
check("cold start waits again after shutdown", main_ok and bootstrap():GetStatus().phase == "waiting_for_host", main_result)
main_ok, main_result = run_pack()
check("F8 during the wait keeps waiting", main_ok and bootstrap():GetStatus().phase == "waiting_for_host"
  and bootstrap().generation == 2 and package.loaded["ext.loader"] == nil, main_result)
tick(90)
check("cold start completes after the wait", bootstrap():GetStatus().phase == "ready"
  and bootstrap():GetStatus().update_listeners == 4, bootstrap():GetStatus().last_error)
tick(5)   -- leaves a fresh panel state behind for the panel self test

print(string.format("-- %d passed, %d failed", passed, #failures))
TEST_FAILED = #failures > 0
