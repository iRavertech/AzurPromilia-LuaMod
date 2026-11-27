-- 问题：(1) Application.onBeforeRender 能不能在这个客户端里接上 Lua 函数？在那里改主相机的位置，画面会不会跟着变、松手后游戏相机能不能接回？
--       (2) 已停用：TimeScaleManager.SetGlobalTimeScaleForever(0, StoryPause, …) 定格 3 秒并移除后，游戏在约 13 秒内崩溃（2026-11-27 15:52，转储在 %LOCALAPPDATA%\CrashDumps）。freeze=true 现在直接拒绝
-- 级别：L1（camera=true：seconds 秒内画面镜头比游戏相机高 lift 米，之后松手）。不传参数只读；freeze 已按 L2 处理，不再执行
-- 参数：camera（true 才改相机）；seconds（默认 3，最多 6）；lift（米，默认 2）
-- 可见影响：camera=true 时画面约 3 秒抬高 2 米再回来；角色不移动，不发请求
local ctx, args = ...
local U = CS.UnityEngine
local seconds = math.max(0.5, math.min(6, tonumber(args.seconds) or 3))
local lift = math.max(0, math.min(5, tonumber(args.lift) or 2))
local out = { read = {} }

local function enum_names(enum_type)
  local ok, list = ctx.Try(function()
    local values = {}
    local raw = CS.System.Enum.GetNames(typeof(enum_type))
    for index = 0, raw.Length - 1 do values[#values + 1] = raw[index] end
    return values
  end)
  return ok and list or ("ERR " .. tostring(list):match("^[^\n]*"))
end
local BW = CS.Lens.Gameplay.Modules.BigWorld
out.read.camp_filter = enum_names(BW.ECampTypeFilter)
out.read.entity_filter = enum_names(BW.EEntityTypeFilter)
out.read.priority = enum_names(BW.TimeScalePriority)

-- TimeManager / TimeScaleManager members are not reachable from xLua (reads give nil): use the native bridge
local N = ctx.Native
local function enum_value(enum_type, name)
  local ok, value = pcall(function() return CS.System.Convert.ToInt32(enum_type[name]) end)
  return ok and value or nil
end
local tsm = N.sget(N.class("Lens.Gameplay.Modules.BigWorld.TimeScaleManager"), "Instance")
local tm = N.sget(N.class("Lens.Gameplay.Modules.BigWorld.TimeManager"), "Instance")
out.read.time_scale_manager = tsm ~= nil and N.name(tsm) or "not reached"
out.read.time_manager = tm ~= nil and N.name(tm) or "not reached"
out.read.values = { StoryPause = enum_value(BW.TimeScalePriority, "StoryPause"),
  camp_ALL = enum_value(BW.ECampTypeFilter, "ALL"), entity_ALL = enum_value(BW.EEntityTypeFilter, "ALL") }
local function times()
  local row = { unity = U.Time.timeScale }
  if tm ~= nil then
    for _, key in ipairs({ "globalTimeScale", "localTimeScale", "pause", "serverPause" }) do
      local ok, value = pcall(N.call, tm, "get_" .. key)
      row[key] = ok and ctx.SafeValue(value) or "ERR"
    end
  end
  if tsm ~= nil then
    local ok, value = pcall(N.call, tsm, "GetGlobalTimeScaleCurveCount")
    row.curves = ok and ctx.SafeValue(value) or "ERR"
  end
  return row
end
out.read.times = times()

local function hero_position()
  local ok, value = pcall(function()
    local p = BW.EntityManager.ControllingHeroEntity.entity.transform.position
    return { p.x, p.y, p.z }
  end)
  return ok and value or nil
end

if args.camera == true then
  local camera = U.Camera.main
  local transform = camera.transform
  local frames, wrote, errors = 0, 0, 0
  local fn = function()
    frames = frames + 1
    local ok = pcall(function()
      local p = transform.position
      transform.position = U.Vector3(p.x, p.y + lift, p.z)
    end)
    if ok then wrote = wrote + 1 else errors = errors + 1 end
  end
  local joined = false
  ctx.OnCleanup(function() if joined then pcall(function() U.Application.onBeforeRender("-", fn) end) end end)
  local start_frame = U.Time.frameCount
  local p0 = transform.position
  local ok, err = pcall(function() U.Application.onBeforeRender("+", fn) end)
  joined = ok
  out.camera = { joined = ok, join_error = not ok and tostring(err):match("^[^\n]*") or nil, start = { p0.x, p0.y, p0.z } }
  if ok then
    ctx.Wait(seconds)
    local p1 = transform.position         -- read in a tick: the game camera's own value (we add on top before render)
    local left = pcall(function() U.Application.onBeforeRender("-", fn) end)
    joined = not left
    local counted = frames
    ctx.Frames(3)
    out.camera.frames_called = counted
    out.camera.frames_rendered = U.Time.frameCount - start_frame
    out.camera.writes = wrote
    out.camera.errors = errors
    out.camera.left = left
    out.camera.called_after_leave = frames - counted
    out.camera.during_tick_y = p1.y
    out.camera.after_y = transform.position.y
  end
end

if args.freeze == true then
  out.freeze = { refused = "定格让游戏崩溃过（2026-11-27 15:52），这一段不再执行" }
  ctx.Log("freeze refused")
  return out
end
if false then
  if tsm == nil then
    out.freeze = { error = "TimeScaleManager 拿不到" }
  else
    local index
    local v = out.read.values
    ctx.OnCleanup(function() if index ~= nil then pcall(N.call, tsm, "RemoveGlobalTimeScale", index) end end)
    local hero_before = hero_position()
    local ok, result = pcall(N.call, tsm, "SetGlobalTimeScaleForever", 0.0, v.StoryPause, v.camp_ALL, v.entity_ALL, false, nil)
    if ok and math.type(result) == "integer" then index = result end
    out.freeze = { set = index ~= nil, result = ctx.SafeValue(result) }
    if index ~= nil then
      ctx.Frames(3)
      out.freeze.during = times()
      ctx.Wait(seconds)
      out.freeze.during_end = times()
      local now = hero_position()
      out.freeze.hero_moved = hero_before and now and math.abs(now[1] - hero_before[1]) + math.abs(now[3] - hero_before[3]) or nil
      local removed, rerr = pcall(N.call, tsm, "RemoveGlobalTimeScale", index)
      out.freeze.removed = removed
      out.freeze.remove_result = ctx.SafeValue(rerr)
      if removed then index = nil end
      ctx.Frames(3)
      out.freeze.after = times()
      out.freeze.restored = out.freeze.after.unity == 1
    end
  end
end
ctx.Log("camera %s, freeze %s", tostring(out.camera and out.camera.joined), tostring(out.freeze and out.freeze.restored))
return out
