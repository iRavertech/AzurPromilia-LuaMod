-- 问题：不经过原生桥，xLua 侧能不能直接从 EntityManager 拿到当前操控角色的位置、朝向和模型对象？各条路径哪条通？
-- 级别：L0（只读属性）
-- 参数：无
-- 可见影响：无
local ctx, args = ...
local steps = {}
local function step(name, fn)
  local ok, value = ctx.Try(fn)
  steps[#steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(value) or nil,
    error = (not ok) and tostring(value):match("^[^\n]*") or nil }
  return ok, value
end
local function vec(v) return string.format("(%.3f, %.3f, %.3f)", v.x, v.y, v.z) end

local EM = CS.Lens.Gameplay.Modules.BigWorld.EntityManager
local _, handle = step("EntityManager.ControllingHeroEntity", function() return EM.ControllingHeroEntity end)
local _, entity = step("handle.entity", function() return handle.entity end)
step("handle:IsValid()", function() return handle:IsValid() end)
step("tostring(entity)", function() return tostring(entity) end)
local _, transform = step("entity.transform", function() return entity.transform end)
step("entity.transform.position", function() return vec(transform.position) end)
step("entity.transform.rotation.eulerAngles", function() return vec(transform.rotation.eulerAngles) end)
step("entity.transform.forward", function() return vec(transform.forward) end)
for _, key in ipairs({ "id", "entityId", "configId", "uuid", "name", "entityType", "isDead", "IsVisible", "visible" }) do
  step("entity." .. key, function() return entity[key] end)
end
local _, model = step("entity.model", function() return entity.model end)
step("entity.model.gameObject.name", function() return model.gameObject.name end)
step("entity.model.transform.position", function() return vec(model.transform.position) end)
step("entity.gameObject", function() return entity.gameObject.name end)
step("EntityManager.GetRoot().name", function() return EM.GetRoot().name end)
step("EntityManager.MainPlayer.entity", function() return tostring(EM.MainPlayer.entity) end)
step("#GetAllLocalHeroes", function() return EM.GetAllLocalHeroes().Count end)
step("Camera.main yaw", function() return CS.UnityEngine.Camera.main.transform.eulerAngles.y end)
step("C_GameUtil global", function() return type(rawget(_G, "C_GameUtil")) end)
step("C_EntityManager global", function() return type(rawget(_G, "C_EntityManager")) end)

local failed = 0
for _, row in ipairs(steps) do if not row.ok then failed = failed + 1 end end
ctx.Log("%d steps, %d failed", #steps, failed)
return { steps = steps, failed = failed }
