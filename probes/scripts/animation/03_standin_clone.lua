-- 问题：把当前角色的模型对象复制一份、去掉全部游戏脚本后，能不能作为一个纯展示的本地替身站在场景里？手动改它的骨骼旋转会不会生效？
-- 级别：L1（在自己的根对象下创建一个模型副本，约 4 秒后销毁；不创建游戏实体，不改原角色）
-- 参数：shot_before / shot_after（两张截图的保存路径，可选）；distance（替身离角色多远，默认 2.5 米）；
--       seconds（显示多久，默认 3，最多 8）；team（true 时改为只列出队伍里的角色，不创建任何东西）
-- 可见影响：角色面前出现一个自己的复制体，举起一只手臂，约 4 秒后消失
local ctx, args = ...
local U = CS.UnityEngine
local EM = CS.Lens.Gameplay.Modules.BigWorld.EntityManager
local steps = {}
local function step(name, fn)
  local ok, value = ctx.Try(fn)
  steps[#steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(value) or nil,
    error = (not ok) and tostring(value):match("^[^\n]*") or nil }
  return ok, value
end
local out = { steps = steps }

-- 队伍里的角色（只读）
step("team heroes", function()
  local list = EM.GetAllLocalHeroes()
  local rows = {}
  for index = 0, list.Count - 1 do
    local entity = list[index].entity
    local row = { text = tostring(entity) }
    local ok_model, model = ctx.Try(function() return entity.model end)
    if ok_model and model ~= nil and not model:Equals(nil) then
      row.model = model.gameObject.name
      row.active = model.gameObject.activeInHierarchy
      local p = model.transform.position
      row.position = string.format("(%.1f, %.1f, %.1f)", p.x, p.y, p.z)
    else
      row.model = "none"
    end
    rows[#rows + 1] = row
  end
  out.team = rows
  return #rows
end)
if args.team == true then return out end

local seconds = math.max(0.5, math.min(8, tonumber(args.seconds) or 3))
local distance = math.max(1, math.min(8, tonumber(args.distance) or 2.5))
local root
ctx.OnCleanup(function()
  if root ~= nil then pcall(function() U.Object.Destroy(root) end) end
end)

local hero = EM.ControllingHeroEntity.entity
local source = hero.model.gameObject
local clone
step("instantiate under an inactive root", function()
  root = U.GameObject("AP_LuaMod_Standins")
  root:SetActive(false)            -- nothing on the copy wakes up while it is being stripped
  clone = U.Object.Instantiate(source, root.transform)
  clone.name = "standin"
  return clone.name
end)
if not clone then return out end

-- 去掉所有脚本、物理和动画驱动，只留骨架和蒙皮
local function strip(kind, label)
  local removed, kept = 0, {}
  local ok, list = ctx.Try(function() return clone:GetComponentsInChildren(typeof(kind), true) end)
  if not ok then return "ERR " .. tostring(list):match("^[^\n]*") end
  for index = 0, list.Length - 1 do
    local component = list[index]
    if component ~= nil and not component:Equals(nil) then
      local destroyed = pcall(function() U.Object.Destroy(component) end)
      if destroyed then removed = removed + 1 else kept[#kept + 1] = tostring(component) end
    end
  end
  return string.format("%s: %d of %d", label, removed, list.Length)
end
for pass = 1, 3 do
  step("strip scripts, pass " .. pass, function() return strip(U.MonoBehaviour, "MonoBehaviour") end)
  ctx.Frames(1)
end
step("strip animator", function() return strip(U.Animator, "Animator") end)
step("strip colliders", function() return strip(U.Collider, "Collider") end)
step("strip rigidbodies", function() return strip(U.Rigidbody, "Rigidbody") end)
ctx.Frames(1)
step("what is left", function()
  local left = clone:GetComponentsInChildren(typeof(U.Component), true)
  local kinds = {}
  for index = 0, left.Length - 1 do
    local name = tostring(left[index]):match("%(([^()]+)%)%s*$") or "?"
    kinds[name] = (kinds[name] or 0) + 1
  end
  out.left = kinds
  return left.Length
end)

step("place and show", function()
  local transform = hero.transform
  local p, yaw = transform.position, transform.rotation.eulerAngles.y
  local radians = math.rad(yaw)
  clone.transform.position = U.Vector3(p.x + math.sin(radians) * distance, p.y, p.z + math.cos(radians) * distance)
  clone.transform.rotation = U.Quaternion.Euler(0, yaw + 180, 0)
  root:SetActive(true)
  return true
end)
ctx.Wait(0.6)
step("renderers", function()
  local renderers = clone:GetComponentsInChildren(typeof(U.SkinnedMeshRenderer), true)
  local visible = 0
  for index = 0, renderers.Length - 1 do
    if renderers[index].enabled and renderers[index].gameObject.activeInHierarchy then visible = visible + 1 end
  end
  return string.format("%d skinned meshes, %d shown", renderers.Length, visible)
end)
if type(args.shot_before) == "string" then U.ScreenCapture.CaptureScreenshot(args.shot_before); ctx.Wait(0.4) end

-- 手动转一根骨骼，看姿态会不会留住
local function find(node, name)
  if node.name == name then return node end
  for index = 0, node.childCount - 1 do
    local found = find(node:GetChild(index), name)
    if found then return found end
  end
end
local arm
step("turn the left arm", function()
  arm = find(clone.transform, "LeftArm")
  assert(arm ~= nil, "no bone named LeftArm")
  local before = arm.localRotation
  out.arm_before = string.format("(%.3f, %.3f, %.3f, %.3f)", before.x, before.y, before.z, before.w)
  -- 绕模型的前后轴把上臂向上抬
  arm.rotation = U.Quaternion.AngleAxis(-70, clone.transform.forward) * arm.rotation
  return true
end)
ctx.Wait(0.5)
step("the pose stays", function()
  local now = arm.localRotation
  out.arm_after = string.format("(%.3f, %.3f, %.3f, %.3f)", now.x, now.y, now.z, now.w)
  return out.arm_after ~= out.arm_before
end)
if type(args.shot_after) == "string" then U.ScreenCapture.CaptureScreenshot(args.shot_after); ctx.Wait(0.4) end
ctx.Wait(seconds)
local failed = 0
for _, row in ipairs(steps) do if not row.ok then failed = failed + 1 end end
ctx.Log("%d steps, %d failed", #steps, failed)
out.failed = failed
return out
