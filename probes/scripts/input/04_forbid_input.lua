-- 问题：游戏的 InputManager.ForbidInput(true, 原因, 输入表) 能不能让游戏暂时不响应鼠标点击（攻击）和按键，ForbidInput(false, …) 能不能完整还原？
-- 级别：L1（apply=true 时按"RuntimeDebugWindow"原因关掉游戏操作 seconds 秒，结束时解除并确认该原因已清除；不传 apply 只读）
-- 参数：apply（true 才真的关，默认只读）；seconds（关多久，默认 3，最多 10）；map（输入表类型名，默认用当前输入表）
-- 可见影响：apply=true 时约 3 秒内角色不响应点击和按键（这时点左键应当不会攻击），之后恢复
local ctx, args = ...
local IM = CS.Lens.Framework.Managers.InputManager
local REASON = "RuntimeDebugWindow"
local seconds = math.max(0.5, math.min(10, tonumber(args.seconds) or 3))
local out = {}

local function names(enum_type)
  local ok, list = ctx.Try(function()
    local values = {}
    local raw = CS.System.Enum.GetNames(typeof(enum_type))
    for index = 0, raw.Length - 1 do values[#values + 1] = raw[index] end
    return values
  end)
  return ok and list or ("ERR " .. tostring(list):sub(1, 120))
end
out.map_types = names(CS.Lens.Framework.Managers.EInputMapType)
local reason = IM.EForbidInputReason[REASON]

-- which actions exist and whether they are enabled: the attack ones are the interesting ones
local function actions()
  local ok, value = ctx.Try(function()
    local rows = {}
    local input = IM.PlayerInput
    local asset = input.actions
    local maps = asset.actionMaps
    for m = 0, maps.Count - 1 do
      local map = maps[m]
      local list = map.actions
      local enabled_count, attack = 0, {}
      for a = 0, list.Count - 1 do
        local action = list[a]
        if action.enabled then enabled_count = enabled_count + 1 end
        local name = action.name
        if name:find("Attack") or name:find("Move") or name:find("Jump") then attack[name] = action.enabled end
      end
      rows[map.name] = { enabled = map.enabled, actions = list.Count, enabled_actions = enabled_count, watched = attack }
    end
    return rows
  end)
  return ok and value or ("ERR " .. tostring(value):sub(1, 160))
end
local function state()
  local row = {}
  for label, read in pairs({
    map_name = function() return IM.GetCurrentInputMapName() end,
    map_type = function() return tostring(IM.GetCurrentInputMapType()) end,
    forbid = function() return IM.IsForbid() end,
    input_system_forbid = function() return IM.IsInputSystemForbid() end,
    our_reason = function() return IM.GetForbidInput(reason) end,
    reasons = function()
      local list, set = {}, IM.GetForbidReason()
      local e = set:GetEnumerator()
      while e:MoveNext() do list[#list + 1] = tostring(e.Current) end
      return list
    end,
  }) do
    local ok, value = ctx.Try(read)
    -- (not "ok and value or err": a real false would read as an error)
    if ok then row[label] = ctx.SafeValue(value) else row[label] = "ERR " .. tostring(value):sub(1, 100) end
  end
  row.actions = actions()
  return row
end
out.before = state()
if args.apply ~= true then
  ctx.Log("read only: map %s, forbid %s", tostring(out.before.map_name), tostring(out.before.forbid))
  return out
end

local map
local forbidden = false
ctx.OnCleanup(function()
  if forbidden then
    pcall(IM.ForbidInput, false, reason, map)
    if IM.GetForbidInput(reason) then pcall(IM.ForceCleanForbidInput, reason) end
  end
end)
if type(args.map) == "string" then map = CS.Lens.Framework.Managers.EInputMapType[args.map]
else map = IM.GetCurrentInputMapType() end
out.map_used = tostring(map)
forbidden = true
IM.ForbidInput(true, reason, map)
ctx.Frames(2)
out.during = state()
ctx.Wait(seconds)
out.during_end = state()
IM.ForbidInput(false, reason, map)
ctx.Frames(2)
out.lifted = state()
if out.lifted.our_reason == true then
  IM.ForceCleanForbidInput(reason)
  ctx.Frames(1)
  out.force_cleaned = state()
end
forbidden = IM.GetForbidInput(reason) == true
out.restored = not forbidden
ctx.Log("map %s: forbid %s -> %s -> %s; restored %s", out.map_used, tostring(out.before.forbid),
  tostring(out.during.forbid), tostring(out.lifted.forbid), tostring(out.restored))
return out
