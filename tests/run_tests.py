"""Offline tests for the managed Lua root (LuaMod/Mods).

The game's own Lua 5.3 runtime (xlua.dll) is loaded into this Python process as a plain
library. The game is not started, injected or modified. The Lua root is copied to a
temporary folder first, so the source tree is never written to.

usage:  python LuaMod/tests/run_tests.py [path-to-xlua.dll] [--static]   (--static: syntax, ids, probe headers, registry only)
"""
import ctypes
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
LUAMOD = HERE.parent
MODS = LUAMOD / "Mods"
PLUGINS = LUAMOD.parent / "AzurPromilia_Game" / "AzurPromilia_Data" / "Plugins" / "x86_64"
MAX_SUBDIRECTORIES = 8

FIXTURE_DIR = "features/utilities/diagnostics/code/test_fixtures"
SONGS = "features/dance/songs"
# module ID -> (path under the Lua root, source)
FIXTURES = {
    "ext.dances.demo_package": (f"{SONGS}/demo/code/package.lua", """
return { id = "demo", name = "Demo Song", order = 1, controller = "ext.dances.demo", bundle = "demo_bundle",
  actions = {
    { id = "main", name = "Demo Main", duration = 1.0, clip = "demo_main" },
    { id = "loop", name = "Demo Loop", duration = 0.5, loop = true },
  } }
"""),
    "ext.dances.demo": (f"{SONGS}/demo/code/demo.lua", """
local lifecycle = require("ext.utils.lifecycle")
local seen = TEST_STATE.dance_controller or { loads = 0, starts = 0, ticks = 0, stops = 0, cleaned = 0 }
TEST_STATE.dance_controller = seen
seen.loads = seen.loads + 1
lifecycle.AddCleanup(function() seen.cleaned = seen.cleaned + 1; return true end, "demo controller cleanup")
local M = {}
function M.OnStart(session) seen.starts = seen.starts + 1; seen.last_key = session.key end
function M.Tick(session, seconds) seen.ticks = seen.ticks + 1; seen.last_seconds = seconds end
function M.OnStop(session, reason) seen.stops = seen.stops + 1; seen.last_reason = reason end
return M
"""),
    "ext.dances.second_package": (f"{SONGS}/second/code/package.lua", """
return { id = "second", name = "Second Song", order = 2,
  actions = { { id = "only", name = "Second Only", duration = 2.0 } } }
"""),
    "ext.dances.badpack_package": (f"{SONGS}/badpack/code/package.lua", """
return { id = "badpack", name = "Bad", actions = { { id = "Not A Token", name = "x", duration = 1 } } }
"""),
    "ext.test.helper": (f"{FIXTURE_DIR}/helper.lua", "return { value = 7 }\n"),
    "ext.test.sample": (f"{FIXTURE_DIR}/sample.lua", """
local lifecycle = require("ext.utils.lifecycle")
local helper = require("ext.test.helper")
TEST_STATE.sample_loaded = (TEST_STATE.sample_loaded or 0) + 1
TEST_STATE.helper_value = helper.value
lifecycle.InstallHook(TEST_TARGET, "greet", function() return "hooked" end, "TEST_TARGET.greet")
TEST_GLOBAL_FN = function() return "replaced" end
lifecycle.AddCleanup(function()
  TEST_STATE.sample_cleaned = (TEST_STATE.sample_cleaned or 0) + 1
  return true
end, "sample cleanup")
local M = { enabled = false }
function M.IsEnabled() return M.enabled end
function M.SetEnabled(value) M.enabled = value == true; return true end
return M
"""),
    "ext.test.broken": (f"{FIXTURE_DIR}/broken.lua", """
local lifecycle = require("ext.utils.lifecycle")
lifecycle.InstallHook(TEST_TARGET, "other", function() return "broken hook" end, "TEST_TARGET.other")
error("boom from broken fixture")
"""),
    "ext.test.sticky": (f"{FIXTURE_DIR}/sticky.lua", """
local lifecycle = require("ext.utils.lifecycle")
TEST_STATE.sticky_loaded = (TEST_STATE.sticky_loaded or 0) + 1
lifecycle.AddCleanup(function()
  if TEST_STATE.sticky_fail then error("sticky cleanup refuses") end
  TEST_STATE.sticky_cleaned = (TEST_STATE.sticky_cleaned or 0) + 1
  return true
end, "sticky cleanup")
return {}
"""),
}
# Written to disk but not registered in layout.lua; the Lua test registers it at runtime.
UNREGISTERED = {
    f"{SONGS}/clash/code/package.lua": """
return { id = "clash", name = "Clash", order = 9, bundle = "demo_bundle",
  actions = { { id = "a", name = "a", duration = 1 } } }
""",
    f"{SONGS}/group/code/package.lua": """
return { id = "group", name = "Group Song", order = 3,
  actions = { { id = "all", name = "Group All", duration = 1.0,
    parts = { { name = "Center", clip = "g1" }, { name = "Left", clip = "g2" }, { name = "Right", clip = "g3" } } } } }
""",
}
LEGACY_FIXTURE = """
local log = LUAMOD.log
TEST_STATE.legacy_runs = (TEST_STATE.legacy_runs or 0) + 1
LUAMOD.register_tick(function() TEST_STATE.legacy_fixture_ticks = (TEST_STATE.legacy_fixture_ticks or 0) + 1 end)
log("legacy fixture ready in %s", LUA_MOD_DIR)
"""
CATALOG = {
    "ext.test.helper": '{ core = false, selectable = false, requires = {} }',
    "ext.test.sample": '{ core = false, selectable = true, label = "sample", requires = { "ext.utils.lifecycle", "ext.test.helper" } }',
    "ext.test.broken": '{ core = false, selectable = true, label = "broken", requires = { "ext.utils.lifecycle" } }',
    "ext.test.sticky": '{ core = false, selectable = true, label = "sticky", requires = { "ext.utils.lifecycle" } }',
}


def find_dll() -> pathlib.Path:
    given = [arg for arg in sys.argv[1:] if not arg.startswith("--")]
    if given:
        return pathlib.Path(given[0])
    # With the proxy installed, xlua.dll is the forwarder and xlua_orig.dll the real one.
    for name in ("xlua_orig.dll", "xlua.dll"):
        candidate = PLUGINS / name
        if candidate.exists():
            return candidate
    raise SystemExit(f"xlua.dll not found under {PLUGINS}; pass its path as the first argument")


class Lua:
    def __init__(self, dll_path: pathlib.Path):
        dll = ctypes.CDLL(str(dll_path))
        dll.luaL_newstate.restype = ctypes.c_void_p
        dll.luaL_openlibs.argtypes = [ctypes.c_void_p]
        dll.luaL_loadbufferx.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t,
                                         ctypes.c_char_p, ctypes.c_char_p]
        dll.luaL_loadbufferx.restype = ctypes.c_int
        dll.lua_pcallk.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int,
                                   ctypes.c_ssize_t, ctypes.c_void_p]
        dll.lua_pcallk.restype = ctypes.c_int
        dll.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
        dll.lua_tolstring.restype = ctypes.c_char_p
        dll.lua_settop.argtypes = [ctypes.c_void_p, ctypes.c_int]
        self.dll = dll
        self.state = dll.luaL_newstate()
        dll.luaL_openlibs(self.state)

    def _error(self) -> str:
        raw = self.dll.lua_tolstring(self.state, -1, None)
        self.dll.lua_settop(self.state, 0)
        return raw.decode("utf-8", "replace") if raw else "?"

    def compile(self, source: bytes, name: str):
        """Returns None when the chunk compiles, else the error text. Never runs it."""
        if self.dll.luaL_loadbufferx(self.state, source, len(source), name.encode(), None) != 0:
            return self._error()
        self.dll.lua_settop(self.state, 0)
        return None

    def run(self, source: str, name: str):
        data = source.encode("utf-8")
        if self.dll.luaL_loadbufferx(self.state, data, len(data), name.encode(), None) != 0:
            return self._error()
        if self.dll.lua_pcallk(self.state, 0, 0, 0, 0, None) != 0:
            return self._error()
        return None


def static_checks(lua: Lua) -> list:
    problems = []
    for path in sorted(MODS.rglob("*.lua")):
        error = lua.compile(path.read_bytes(), "@" + path.relative_to(MODS).as_posix())
        if error:
            problems.append(f"syntax: {error}")
    layout = (MODS / "system/storage/layout.lua").read_text(encoding="utf-8")
    modules = dict(re.findall(r'\["([\w.]+)"\]=\{"production","([^"]+)"\}', layout))
    if not modules:
        problems.append("layout: no modules parsed")
    for name, relative in modules.items():
        if not (MODS / relative).is_file():
            problems.append(f"layout: {name} -> missing file {relative}")
    catalog = (MODS / "system/loading/config/lua_catalog.lua").read_text(encoding="utf-8")
    entries = re.findall(r'\["([\w.]+)"\]\s*=\s*\{', catalog)
    for name in entries:
        if name not in modules:
            problems.append(f"catalog: {name} is not registered in layout.lua")
    defaults = (MODS / "system/config/config/defaults/selection.lua").read_text(encoding="utf-8")
    for name in re.findall(r'"((?:ext|config)\.[\w.]+)"', defaults):
        if name not in entries:
            problems.append(f"default selection: {name} is not in lua_catalog.lua")
    registered = {relative for relative in modules.values()}
    for path in sorted(MODS.rglob("*.lua")):
        relative = path.relative_to(MODS).as_posix()
        managed = relative.startswith(("system/", "features/"))
        # probe tasks are loaded by file name from the probe registry, not by module ID
        task = "/probes/" in relative
        # module manifests are build-time data for tools/registry/build_registry.py
        manifest = relative.startswith("features/") and relative.endswith("/module.lua")
        if managed and not task and not manifest and relative not in registered \
                and relative != "system/storage/layout.lua" and relative != "system/bootstrap/code/legacy_luamod.lua":
            problems.append(f"layout: {relative} has no module ID")
    # the generated "features" blocks of the registries must match the manifests
    try:
        sys.path.insert(0, str(LUAMOD / "tools" / "registry"))
        import build_registry
        runner = build_registry.Runner.__new__(build_registry.Runner)
        runner.lua = lua
        problems += [f"registry: {problem}" for problem in build_registry.check(runner)]
    except SystemExit as refusal:
        problems.append(f"registry: {refusal}")
    probes = MODS / "features/utilities/diagnostics"
    registry = (probes / "config/defaults/probes.lua").read_text(encoding="utf-8")
    handlers = re.findall(r'handler="([\w-]+)"', registry)
    if not handlers:
        problems.append("probe registry: no tasks parsed")
    for handler in handlers:
        if not (probes / "probes" / f"{handler}.lua").is_file():
            problems.append(f"probe registry: handler file missing for {handler}")
    # probes/PROBE_RULES.md: every probe compiles and starts with the four header items
    scripts = sorted((LUAMOD / "probes" / "scripts").rglob("*.lua")) if (LUAMOD / "probes" / "scripts").is_dir() else []
    for path in [*sorted((probes / "probes").glob("*.lua")), *scripts]:
        relative = path.relative_to(LUAMOD).as_posix()
        source = path.read_bytes()
        if path in scripts:
            error = lua.compile(source, "@" + relative)
            if error:
                problems.append(f"syntax: {error}")
        head = b"\n".join(source.splitlines()[:8]).decode("utf-8", "replace")
        missing = [item for item in ("问题", "级别", "参数", "可见影响") if f"-- {item}：" not in head]
        if missing:
            problems.append(f"probe header: {relative} lacks {'、'.join(missing)}")
        level = re.search(r"-- 级别：(L\d)", head)
        if level and level.group(1) not in ("L0", "L1"):
            problems.append(f"probe header: {relative} declares {level.group(1)}; only L0 and L1 may be probes")
    for directory in [MODS, *[p for p in MODS.rglob("*") if p.is_dir()]]:
        count = sum(1 for child in directory.iterdir() if child.is_dir())
        if count > MAX_SUBDIRECTORIES:
            problems.append(f"directory limit: {directory.relative_to(MODS.parent)} has {count} subdirectories")
    return problems


def prepare_root(work: pathlib.Path) -> pathlib.Path:
    root = work / "Mods"
    shutil.copytree(MODS, root)
    # The native loader runs every Mods\mods\*.lua after main.lua; the tests use one
    # fixture written against the legacy LUAMOD API instead of whatever is parked there.
    legacy = root / "mods"
    legacy.mkdir(exist_ok=True)
    for name in list(legacy.glob("*.lua")):
        name.unlink()
    (legacy / "00_legacy_fixture.lua").write_text(LEGACY_FIXTURE, encoding="utf-8")
    # optional config of the legacy API (LUAMOD.cfg); the framework itself ships none
    (root / "costume.cfg").write_text("# test fixture\ncostume_type = Test.Type\nenabled = 0\n", encoding="utf-8")
    # The tests start from an empty selection whatever the shipped default is.
    (root / "system/config/config/defaults/selection.lua").write_text(
        "return { explicit = {}, options = {} }\n", encoding="utf-8")
    # The dance tests drive the entry through its optional hotkeys (none are shipped).
    (root / "features/dance/playback/config/defaults/local_dances.lua").write_text("""
return { hotkeys = { toggle = { key = "F5" },
    next = { key = "F5", modifiers = { "LeftControl" } },
    previous = { key = "F5", modifiers = { "LeftShift" } } },
  load_timeout = 15.0, stop_retry_interval = 0.1 }
""", encoding="utf-8")
    layout_path = root / "system/storage/layout.lua"
    layout = layout_path.read_text(encoding="utf-8")
    catalog_path = root / "system/loading/config/lua_catalog.lua"
    catalog = catalog_path.read_text(encoding="utf-8")
    layout_lines, catalog_lines = [], []
    for relative, source in UNREGISTERED.items():
        target = root / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source, encoding="utf-8")
    for module, (relative, source) in FIXTURES.items():
        target = root / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source, encoding="utf-8")
        layout_lines.append(f'  ["{module}"]={{"production","{relative}"}},\n')
        if module in CATALOG:
            catalog_lines.append(f'    ["{module}"] = {CATALOG[module]},\n')
    marker = '["modules"]={\n'
    assert marker in layout, "layout marker not found"
    layout_path.write_text(layout.replace(marker, marker + "".join(layout_lines), 1), encoding="utf-8")
    marker = "  entries = {\n"
    assert marker in catalog, "catalog marker not found"
    catalog_path.write_text(catalog.replace(marker, marker + "".join(catalog_lines), 1), encoding="utf-8")
    return root


def lua_string(value) -> str:
    return "[==[" + str(value) + "]==]"


# The tree exactly as shipped (default selection, no fixtures): must cold-start, and the
# dance entry must answer its hotkey even though there is no song package and no backend.
SHIPPED_SMOKE = """
local pressed = {}
local time = { realtimeSinceStartup = 0 }
CS = { UnityEngine = { Time = time,
  KeyCode = setmetatable({}, { __index = function(_, name) return name end }),
  Input = { GetKeyDown = function(code) return pressed[code] == true end,
            GetKey = function() return false end, GetKeyUp = function() return false end } } }
local function tick(frames)
  for _ = 1, frames do time.realtimeSinceStartup = time.realtimeSinceStartup + 1 / 60; LUAMOD_TICK() end
end
local bootstrap = assert(loadfile(LUA_MOD_DIR .. "\\\\main.lua"))()
assert(bootstrap:GetStatus().phase == "waiting_for_host", "a cold start must not load inside the host constructor")
tick(95)
local status = bootstrap:GetStatus()
assert(status.phase == "ready" and status.initial_requested_applied == true, tostring(status.last_error))
tick(30)
local selection = require("ext.activation.selection")
assert(selection.IsEffective("ext.dances.dance_cast"), "the dance entry is not enabled by default")
local cast = require("ext.dances.dance_cast")
local before = cast.GetStatus()
assert(before.entries >= 1 and type(before.selected) == "string", "the shipped dances are not listed")
assert(before.state == "idle" and before.backend_available == false)
assert(next(before.hotkeys) == nil, "no dance hotkey may be bound by default")
pressed.F5 = true; tick(1); pressed.F5 = nil; tick(5)
assert(cast.GetStatus().last_message == before.last_message, "F5 must do nothing by default")
local menu = require("ext.ui.feature_menu")
local ok, message = menu.Invoke("dance", "toggle")
assert(ok == false and tostring(message):find("后端", 1, true), tostring(message))
local panel = require("ext.ui.remote_panel")
assert(panel.IsVisible() == false)
pressed.Semicolon = true; tick(1); pressed.Semicolon = nil
assert(panel.IsVisible() == true, "the ; key must show the panel")
local state = io.open(LUA_MOD_DIR .. "\\\\data\\\\system\\\\interface\\\\panel\\\\state.json", "rb")
assert(state, "panel state was not published"); state:close()
assert(bootstrap:Shutdown() == true)
"""


PANEL = LUAMOD / "panel" / "panel.ps1"


def panel_selftest(root: pathlib.Path):
    """Runs the real panel script (no window is shown) against the state the Lua tests left behind."""
    if PANEL.read_bytes()[:3] != b"\xef\xbb\xbf":
        return "panel.ps1 lost its UTF-8 BOM (Windows PowerShell would misread the Chinese text)"
    command = root / "data/system/interface/panel/command.json"
    if command.exists():
        command.unlink()
    result = subprocess.run(
        ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File", str(PANEL),
         "-ModsDir", str(root), "-SelfTest"],
        capture_output=True, text=True, timeout=120)
    output = (result.stdout + result.stderr).strip()
    if result.returncode != 0 or "SELFTEST OK" not in output:
        return f"exit {result.returncode}: {output[-600:]}"
    if not command.exists():
        return "self test reported success but wrote no command.json"
    sent = json.loads(command.read_text(encoding="utf-8"))
    for key in ("id", "page", "action", "issued_at"):
        if key not in sent:
            return f"command.json has no '{key}': {sent}"
    return None


def shipped_smoke(dll_path: pathlib.Path, work: pathlib.Path):
    root = work / "shipped" / "Mods"
    shutil.copytree(MODS, root)
    return Lua(dll_path).run(f"LUA_MOD_DIR = {lua_string(root)}\nprint = function() end\n" + SHIPPED_SMOKE, "=shipped_smoke")


def main() -> int:
    # test output contains characters a legacy console code page cannot print
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    dll_path = find_dll()
    print(f"lua runtime : {dll_path}")
    problems = static_checks(Lua(dll_path))
    count = len(list(MODS.rglob("*.lua")))
    print(f"static      : {count} lua files, {len(problems)} problem(s)")
    for problem in problems:
        print("  FAIL  " + problem)
    if "--static" in sys.argv:
        # syntax, module ids, probe headers and the registry blocks only: seconds, not a minute
        print("RESULT: " + ("FAILED" if problems else "PASSED") + " (static checks only)")
        return 1 if problems else 0

    with tempfile.TemporaryDirectory(prefix="ap_luamod_test_") as temporary:
        work = pathlib.Path(temporary)
        root = prepare_root(work)
        output = work / "test_output.txt"
        driver = f"""
LUA_MOD_DIR = {lua_string(root)}
TEST_OUTPUT = {lua_string(output)}
local sink = assert(io.open(TEST_OUTPUT, "w"))
print = function(...)
  local parts = table.pack(...)
  for index = 1, parts.n do parts[index] = tostring(parts[index]) end
  sink:write(table.concat(parts, "\\t"), "\\n"); sink:flush()
end
local ok, err = xpcall(dofile, debug.traceback, {lua_string(HERE / "system_test.lua")})
if not ok then print("TEST DRIVER ERROR: " .. tostring(err)) end
sink:close()
if not ok or TEST_FAILED then error("tests failed", 0) end
"""
        error = Lua(dll_path).run(driver, "=driver")
        if output.exists():
            print(output.read_text(encoding="utf-8", errors="replace"), end="")
        if error and error != "tests failed":
            print("driver error: " + error)
        panel_error = panel_selftest(root)
        print("panel       : " + ("window builds from the published state and sends a command" if panel_error is None
                                  else "FAIL  " + panel_error))
        smoke_error = shipped_smoke(dll_path, work)
        print("shipped     : " + ("cold start with the default selection ok" if smoke_error is None
                                  else "FAIL  " + smoke_error))
    failed = bool(problems) or error is not None or smoke_error is not None or panel_error is not None
    print("RESULT: " + ("FAILED" if failed else "PASSED"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
