-- 问题：当前操控角色的模型对象下面有哪些可见部件（渲染器）？武器挂在哪里、叫什么名字？
-- 级别：L0（只读，不改任何对象）
-- 参数：all（true 时列出全部渲染器，默认只列出武器挂点下面的和名字像武器的，外加总数）
-- 可见影响：无
local ctx, args = ...
local U = CS.UnityEngine
local EM = CS.Lens.Gameplay.Modules.BigWorld.EntityManager
local hero = EM.ControllingHeroEntity.entity
local model = hero.model.gameObject
local out = { model = model.name, root_children = {}, sockets = {}, renderers = {}, weaponish = {} }

local function path(node)
  local parts = {}
  while node ~= nil and node ~= model.transform do
    table.insert(parts, 1, node.name)
    node = node.parent
  end
  return table.concat(parts, "/")
end
local function weaponish(name)
  local lower = name:lower()
  return lower:find("weapon", 1, true) ~= nil or lower:match("^pre_wp") ~= nil or lower:match("^wp_") ~= nil
    or lower:match("^mesh_wp") ~= nil
end
for index = 0, model.transform.childCount - 1 do
  local child = model.transform:GetChild(index)
  out.root_children[#out.root_children + 1] = child.name .. (child.gameObject.activeSelf and "" or " (inactive)")
end
local nodes = model:GetComponentsInChildren(typeof(U.Transform), true)
out.nodes = nodes.Length
for index = 0, nodes.Length - 1 do
  local node = nodes[index]
  if node.name:match("Weapon$") then
    local kids = {}
    for child = 0, node.childCount - 1 do kids[#kids + 1] = node:GetChild(child).name end
    out.sockets[path(node)] = kids
  elseif weaponish(node.name) then
    out.weaponish[#out.weaponish + 1] = path(node)
  end
end
local renderers = model:GetComponentsInChildren(typeof(U.Renderer), true)
out.renderer_count = renderers.Length
for index = 0, renderers.Length - 1 do
  local renderer = renderers[index]
  local where = path(renderer.transform)
  local lower = where:lower()
  if args.all == true or lower:find("weapon", 1, true) or lower:find("wp", 1, true) then
    out.renderers[#out.renderers + 1] = { path = where, enabled = renderer.enabled,
      active = renderer.gameObject.activeInHierarchy, kind = tostring(renderer:GetType().Name) }
  end
end
ctx.Log("%s: %d nodes, %d renderers, %d weapon-like renderers", out.model, out.nodes, out.renderer_count,
  #out.renderers)
return out
