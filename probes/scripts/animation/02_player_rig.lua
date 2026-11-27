-- 问题：当前操控角色的模型是怎么被驱动的（Animator / Avatar 是否人形 / 挂了哪些组件），骨架长什么样（骨骼名、层级、静止姿态）？
-- 级别：L0（只读：按名字找到模型对象后只读属性；不创建、不赋值、不调用会改状态的函数）
-- 参数：object_name（模型根对象名；不给时取 EntityManager.ControllingHeroEntity 的模型）；max_nodes（最多导出多少个节点，默认 600）；
--       max_components（每个对象最多列多少个组件，默认 24）
-- 可见影响：无
local ctx, args = ...
local N = ctx.Native
local U = CS.UnityEngine
local max_nodes = math.max(1, math.min(2000, tonumber(args.max_nodes) or 600))
local max_components = math.max(1, math.min(64, tonumber(args.max_components) or 24))

local steps = {}
local function step(name, fn)
  local ok, value = ctx.Try(fn)
  steps[#steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(value) or nil,
    error = (not ok) and tostring(value):match("^[^\n]*") or nil }
  return ok, value
end
local function finish(extra)
  local failed = 0
  for _, row in ipairs(steps) do if not row.ok then failed = failed + 1 end end
  ctx.Log("%d steps, %d failed", #steps, failed)
  local result = { steps = steps, failed = failed }
  for key, value in pairs(extra or {}) do result[key] = value end
  return result
end

-- 1. 模型根对象的名字
local name = type(args.object_name) == "string" and args.object_name or nil
local chain = {}
if not name then
  if type(N) ~= "table" then return finish({ ok = false, error = "没有原生桥，也没有给 object_name" }) end
  local ok, value = step("native: controlled hero -> model object name", function()
    local manager = N.class("Lens.Gameplay.Modules.BigWorld.EntityManager")
    -- the hero being controlled; MainPlayer is only an invisible container entity
    local handle = N.scall(manager, "get_ControllingHeroEntity")
    assert(handle ~= nil, "ControllingHeroEntity is nil (not in the world yet?)")
    local entity = N.call(handle, "get_entity")
    assert(entity ~= nil, "ControllingHeroEntity.entity is nil")
    chain.entity_class = tostring(N.name(entity))
    local model = N.get(entity, "m_model")
    assert(model ~= nil, "entity.m_model is nil")
    chain.model_class = tostring(N.name(model))
    local object = N.call(model, "get_gameObject")
    assert(object ~= nil, "model.gameObject is nil")
    return N.call(object, "get_name")
  end)
  if ok and type(value) == "string" and value ~= "" then name = value end
end
if not name then return finish({ ok = false, chain = chain, error = "没有找到模型根对象的名字" }) end

-- 2. xLua 侧拿到对象
local ok_root, root = step("GameObject.Find(" .. name .. ")", function()
  local object = U.GameObject.Find(name)
  assert(object ~= nil and not object:Equals(nil), "object not found or inactive")
  return object
end)
if not ok_root then return finish({ ok = false, chain = chain, object_name = name }) end

local function components_of(object)
  local list = {}
  local ok, all = ctx.Try(function() return object:GetComponents(typeof(U.Component)) end)
  if not ok or all == nil then return list, 0 end
  local total = all.Length
  for index = 0, math.min(total, max_components) - 1 do
    local component = all[index]
    -- tostring(Unity object) is "name (Namespace.Type)"
    local text = component ~= nil and tostring(component) or "nil"
    list[#list + 1] = text:match("%(([^()]+)%)%s*$") or text
  end
  return list, total
end

-- 3. Animator 和 Avatar
local rig = { object_name = name }
rig.root_components = components_of(root)
local animators = {}
step("animators under the model", function()
  local found = root:GetComponentsInChildren(typeof(U.Animator), true)
  rig.animator_count = found.Length
  for index = 0, math.min(found.Length, 4) - 1 do
    local animator = found[index]
    local row = { object = animator.gameObject.name, enabled = animator.enabled }
    for _, key in ipairs({ "isHuman", "hasRootMotion", "applyRootMotion", "hasBoundPlayables", "isInitialized",
      "humanScale", "layerCount", "updateMode", "cullingMode", "speed", "hasTransformHierarchy", "isOptimizable" }) do
      local ok, value = ctx.Try(function() return animator[key] end)
      row[key] = ok and ctx.SafeValue(value) or "?"
    end
    local ok_avatar, avatar = ctx.Try(function() return animator.avatar end)
    if ok_avatar and avatar ~= nil and not avatar:Equals(nil) then
      row.avatar = { name = avatar.name, isHuman = avatar.isHuman, isValid = avatar.isValid }
    else
      row.avatar = "none"
    end
    local ok_controller, controller = ctx.Try(function() return animator.runtimeAnimatorController end)
    row.controller = ok_controller and controller ~= nil and not controller:Equals(nil) and tostring(controller) or "none"
    row.components = components_of(animator.gameObject)
    animators[#animators + 1] = row
  end
  return #animators
end)
rig.animators = animators

-- 人形时：标准骨骼各对应哪个节点
if animators[1] and animators[1].isHuman == true then
  step("human bone map", function()
    local animator = root:GetComponentsInChildren(typeof(U.Animator), true)[0]
    local map = {}
    for _, bone in ipairs({ "Hips", "Spine", "Chest", "UpperChest", "Neck", "Head", "LeftShoulder", "LeftUpperArm",
      "LeftLowerArm", "LeftHand", "RightShoulder", "RightUpperArm", "RightLowerArm", "RightHand", "LeftUpperLeg",
      "LeftLowerLeg", "LeftFoot", "LeftToes", "RightUpperLeg", "RightLowerLeg", "RightFoot", "RightToes" }) do
      local ok, node = ctx.Try(function() return animator:GetBoneTransform(U.HumanBodyBones[bone]) end)
      map[bone] = ok and node ~= nil and not node:Equals(nil) and node.name or "none"
    end
    rig.human_bones = map
    return true
  end)
end

-- 4. 层级和当前局部姿态（广度优先，有上限）
step("transform hierarchy", function()
  local nodes, queue, head = {}, { { root.transform, 0 } }, 1
  local total = 0
  while head <= #queue do
    local node, parent = queue[head][1], queue[head][2]
    head = head + 1
    total = total + 1
    if #nodes < max_nodes then
      local p, r, s = node.localPosition, node.localRotation, node.localScale
      nodes[#nodes + 1] = { name = node.name, parent = parent,
        p = { p.x, p.y, p.z }, r = { r.x, r.y, r.z, r.w }, s = { s.x, s.y, s.z } }
      local index = #nodes
      for child = 0, node.childCount - 1 do queue[#queue + 1] = { node:GetChild(child), index } end
      if index % 40 == 0 then ctx.Yield() end
    end
  end
  rig.node_count = total
  rig.nodes_exported = #nodes
  rig.hierarchy_export = ctx.SafeValue(ctx.ExportJson("player_rig_hierarchy.json", { object_name = name, nodes = nodes }))
  return #nodes
end)

-- 5. 蒙皮：每个网格绑了多少骨骼、有哪些表情形变
step("skinned meshes", function()
  local renderers = root:GetComponentsInChildren(typeof(U.SkinnedMeshRenderer), true)
  rig.skinned_mesh_count = renderers.Length
  local rows, bones_used = {}, {}
  for index = 0, math.min(renderers.Length, 24) - 1 do
    local renderer = renderers[index]
    local row = { object = renderer.gameObject.name }
    local ok_bones, bones = ctx.Try(function() return renderer.bones end)
    if ok_bones and bones ~= nil then
      row.bones = bones.Length
      for bone = 0, bones.Length - 1 do
        local node = bones[bone]
        if node ~= nil and not node:Equals(nil) then bones_used[node.name] = true end
      end
    end
    local ok_mesh, mesh = ctx.Try(function() return renderer.sharedMesh end)
    if ok_mesh and mesh ~= nil and not mesh:Equals(nil) then
      row.mesh = mesh.name
      local ok_count, count = ctx.Try(function() return mesh.blendShapeCount end)
      row.blend_shapes = ok_count and count or "?"
      if ok_count and count > 0 then
        row.blend_shape_names = {}
        for shape = 0, math.min(count, 80) - 1 do
          local ok_name, shape_name = ctx.Try(function() return mesh:GetBlendShapeName(shape) end)
          row.blend_shape_names[#row.blend_shape_names + 1] = ok_name and shape_name or "?"
        end
      end
    end
    rows[#rows + 1] = row
    ctx.Yield()
  end
  local names = {}
  for bone in pairs(bones_used) do names[#names + 1] = bone end
  table.sort(names)
  rig.skinned_meshes = rows
  rig.skin_bone_count = #names
  rig.skin_bones_export = ctx.SafeValue(ctx.ExportJson("player_rig_skin_bones.json", names))
  return #rows
end)

return finish({ ok = true, chain = chain, rig = rig })
