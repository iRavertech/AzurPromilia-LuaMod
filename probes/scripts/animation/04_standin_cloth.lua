-- 问题：复制替身时保留 MagicaCloth2 的布料和碰撞组件（其余脚本照旧去掉），复制体上的头发、裙摆会不会自己做物理模拟？
-- 级别：L1（在自己的根对象下创建一个模型副本，约 5 秒后销毁；不创建游戏实体，不改原角色）
-- 参数：shot（截图路径，可选）；distance（离角色多远，默认 2.5 米）；keep（要保留的组件类型名前缀，默认 "MagicaCloth2."）；
--       keep_animator（true 时不销毁 Animator，看布料是否依赖它）；build（true 时对每个布料组件调用它自己的 BuildAndRun）
-- 可见影响：角色面前出现一个自己的复制体，左右平滑摆动并转身约 3 秒，然后消失
local ctx, args = ...
local U = CS.UnityEngine
local EM = CS.Lens.Gameplay.Modules.BigWorld.EntityManager
local keep = type(args.keep) == "string" and args.keep or "MagicaCloth2."
local distance = math.max(1, math.min(8, tonumber(args.distance) or 2.5))
local steps, out = {}, {}
out.steps = steps
local function step(name, fn)
  local ok, value = ctx.Try(fn)
  steps[#steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(value) or nil,
    error = (not ok) and tostring(value):match("^[^\n]*") or nil }
  return ok, value
end
local root
ctx.OnCleanup(function()
  if root ~= nil then pcall(function() U.Object.Destroy(root) end) end
end)

local hero = EM.ControllingHeroEntity.entity
local clone
step("instantiate under an inactive root", function()
  root = U.GameObject("AP_LuaMod_Standins")
  root:SetActive(false)
  clone = U.Object.Instantiate(hero.model.gameObject, root.transform)
  clone.name = "standin"
  return true
end)
if not clone then return out end

local function type_name(component)
  local text = tostring(component)
  return text:match("%(([^()]+)%)%s*:%s*%-?%d+$") or text:match("%(([^()]+)%)") or "?"
end
local function strip_scripts()
  local list = clone:GetComponentsInChildren(typeof(U.MonoBehaviour), true)
  local removed, kept = 0, 0
  for index = 0, list.Length - 1 do
    local component = list[index]
    if component ~= nil and not component:Equals(nil) then
      if type_name(component):sub(1, #keep) == keep then kept = kept + 1
      else U.Object.Destroy(component); removed = removed + 1 end
    end
  end
  return removed, kept
end
for pass = 1, 3 do
  step("strip scripts except " .. keep .. ", pass " .. pass, function()
    local removed, kept = strip_scripts()
    out.kept = kept
    return removed .. " removed, " .. kept .. " kept"
  end)
  ctx.Frames(1)
end
step("strip animator, colliders, rigid bodies", function()
  local kinds = args.keep_animator == true and { U.Collider, U.Rigidbody } or { U.Animator, U.Collider, U.Rigidbody }
  for _, kind in ipairs(kinds) do
    local list = clone:GetComponentsInChildren(typeof(kind), true)
    for index = 0, list.Length - 1 do U.Object.Destroy(list[index]) end
  end
  return true
end)
ctx.Frames(1)

local base
step("place and show", function()
  local transform = hero.transform
  local p, yaw = transform.position, transform.rotation.eulerAngles.y
  local radians = math.rad(yaw)
  base = { x = p.x + math.sin(radians) * distance, y = p.y, z = p.z + math.cos(radians) * distance,
    rx = math.cos(radians), rz = -math.sin(radians) }
  clone.transform.position = U.Vector3(base.x, base.y, base.z)
  clone.transform.rotation = U.Quaternion.Euler(0, yaw + 180, 0)
  root:SetActive(true)
  return true
end)

-- a few bones that only the cloth simulation would move
local watched = {}
step("find cloth bones", function()
  local wanted = type(args.words) == "table" and args.words or { "Hair", "Skirt", "Cloth" }
  local function walk(node, depth)
    if #watched >= 6 or depth > 14 then return end
    for _, word in ipairs(wanted) do
      if node.name:find(word, 1, true) and node.childCount > 0 and not node.name:find("Magica", 1, true)
        and not node.name:find("mesh_", 1, true) then
        watched[#watched + 1] = node
        break
      end
    end
    for index = 0, node.childCount - 1 do walk(node:GetChild(index), depth + 1) end
  end
  walk(clone.transform, 0)
  local names = {}
  for index, node in ipairs(watched) do names[index] = node.name end
  out.watched = names
  return #watched
end)
local function snapshot()
  local values = {}
  for index, node in ipairs(watched) do
    local r = node.localRotation
    values[index] = { r.x, r.y, r.z, r.w }
  end
  return values
end
local function difference(a, b)
  local worst = 0
  for index = 1, #a do
    local dot = math.abs(a[index][1] * b[index][1] + a[index][2] * b[index][2] + a[index][3] * b[index][3]
      + a[index][4] * b[index][4])
    worst = math.max(worst, math.deg(2 * math.acos(math.min(1, dot))))
  end
  return worst
end

ctx.Wait(1.2)                       -- let the cloth build and settle
-- what the kept cloth components say about themselves, and (args.build) an explicit build
step("cloth state", function()
  local list = clone:GetComponentsInChildren(typeof(U.MonoBehaviour), true)
  local rows = {}
  for index = 0, list.Length - 1 do
    local component = list[index]
    if type_name(component) == "MagicaCloth2.MagicaCloth" then
      local row = { object = component.gameObject.name, enabled = component.enabled,
        active = component.isActiveAndEnabled }
      for _, call in ipairs({ "IsValid", "GetTimeScale" }) do
        local ok, value = ctx.Try(function() return component[call](component) end)
        row[call] = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):sub(1, 90))
      end
      -- why a valid cloth might still not move: culled, suspended, weight zero, update mode
      local reads = {
        running = function() return component.Process:IsRunning() end,
        camera_culled = function() return component.Process:IsCameraCullingInvisible() end,
        distance_culled = function() return component.Process:IsDistanceCullingInvisible() end,
        suspended = function() return component.Process:GetSuspendCounter() end,
        skip_writing = function() return component.Process:IsSkipWriting() end,
        cloth_type = function() return tostring(component.SerializeData.clothType) end,
        update_mode = function() return tostring(component.SerializeData.updateMode) end,
        blend_weight = function() return component.SerializeData.blendWeight end,
        pose_ratio = function() return component.SerializeData.animationPoseRatio end,
        culling_mode = function() return tostring(component.SerializeData.cullingSettings.cameraCullingMode) end,
        culling_method = function() return tostring(component.SerializeData.cullingSettings.cameraCullingMethod) end,
        root_bones = function() return component.SerializeData.rootBones.Count end,
        first_root = function() return component.SerializeData.rootBones[0].name end,
        first_root_is_ours = function() return component.SerializeData.rootBones[0]:IsChildOf(clone.transform) end,
      }
      for label, read in pairs(reads) do
        local ok, value = ctx.Try(read)
        row[label] = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):sub(1, 70))
      end
      if tonumber(args.weight) then
        -- the copy inherits whatever blend weight the game had set on the original at that moment
        local ok, value = ctx.Try(function()
          component.SerializeData.blendWeight = tonumber(args.weight)
          component:SetParameterChange()
          return component.SerializeData.blendWeight
        end)
        row.weight_set = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):sub(1, 90))
      end
      if args.build == true then
        local ok, value = ctx.Try(function() return component:BuildAndRun() end)
        row.BuildAndRun = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):sub(1, 90))
      end
      rows[#rows + 1] = row
    end
  end
  out.cloth = rows
  return #rows
end)
if args.build == true then ctx.Wait(1.0) end
local still = snapshot()
ctx.Wait(0.4)
out.drift_while_still = difference(still, snapshot())
-- sway the copy smoothly (a jump could be taken for a teleport and reset the cloth):
-- simulated cloth lags behind and swings, rigid bones do not change at all
local most = 0
step("sway", function()
  local yaw = clone.transform.eulerAngles.y
  for frame = 1, 150 do
    local phase = frame / 150 * math.pi * 6
    local side = math.sin(phase) * 0.5
    clone.transform.position = U.Vector3(base.x + base.rx * side, base.y, base.z + base.rz * side)
    clone.transform.rotation = U.Quaternion.Euler(0, yaw + math.sin(phase * 0.5) * 60, 0)
    ctx.Frames(1)
    most = math.max(most, difference(still, snapshot()))
    if frame == 75 and type(args.shot) == "string" then U.ScreenCapture.CaptureScreenshot(args.shot) end
  end
  return true
end)
out.swing_while_shaken_degrees = most
out.cloth_simulates = most > 1.0
ctx.Wait(1.0)
local failed = 0
for _, row in ipairs(steps) do if not row.ok then failed = failed + 1 end end
ctx.Log("%d steps, %d failed; kept %s, swing %.1f deg", #steps, failed, tostring(out.kept), most)
out.failed = failed
return out
