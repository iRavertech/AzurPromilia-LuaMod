-- 问题：游戏怎样给角色加载模型和服装（实体上记着哪些模型/服装/预制体字段，有哪些资源加载、模型展示类型）？导演面板能否换上队伍之外的角色和别的服装？
-- 级别：L0（只读属性和运行时类型元数据，不调用游戏方法，不改任何对象）
-- 参数：scan（按子串搜索类型名，默认见 DEFAULT_SCAN）；scan_limit（每个子串最多列多少个，默认 60）；types（要列出成员的类型全名）
-- 可见影响：无
local ctx, args = ...
local U = CS.UnityEngine
local N = ctx.Native
local EM = CS.Lens.Gameplay.Modules.BigWorld.EntityManager
local out = { entity = {}, model = {}, scan = {}, types = {} }
local WORDS = { "model", "cloth", "prefab", "res", "asset", "avatar", "skin", "load", "path", "dress", "suit", "fashion", "config" }

local function short(err) return tostring(err):match("^[^\n]*") end
local function interesting(name)
  local lower = tostring(name):lower()
  for _, word in ipairs(WORDS) do if lower:find(word, 1, true) then return true end end
  return false
end
local function components(go)
  local list = {}
  local all = go:GetComponents(typeof(U.Component))
  for index = 0, all.Length - 1 do
    local c = all[index]
    if c ~= nil then list[#list + 1] = c:GetType().FullName end
  end
  return list
end
local function sorted_keys(set)
  local list = {}
  for name in pairs(set or {}) do list[#list + 1] = tostring(name) end
  table.sort(list)
  return list
end
-- members of a type whose names look related, and (for an instance) their simple values
local function members(type_name, instance)
  local row = { methods = {}, fields = {}, properties = {}, values = {} }
  local okc, class = ctx.Try(function() return N.class(type_name) end)
  if not okc or class == nil then return "missing" end
  local okm, methods = ctx.Try(function() return N.methods(class) end)
  for _, method in ipairs(okm and sorted_keys(methods) or {}) do
    if interesting(method) then row.methods[#row.methods + 1] = method end
  end
  local okf, fields = ctx.Try(function() return N.fields(class) end)
  if okf and type(fields) == "table" then
    for i = 1, #fields do if interesting(fields[i]) then row.fields[#row.fields + 1] = tostring(fields[i]) end end
  end
  local okp, props = ctx.Try(function() return N.props(class) end)
  for _, prop in ipairs(okp and sorted_keys(props) or {}) do
    if interesting(prop) then row.properties[#row.properties + 1] = prop end
  end
  if instance ~= nil then
    for _, list in ipairs({ row.fields, row.properties }) do
      for _, name in ipairs(list) do
        local field = tostring(name):match("^[%w_]+") or name
        local ok, value = ctx.Try(function() return instance[field] end)
        if ok then
          local kind = type(value)
          if kind == "string" or kind == "number" or kind == "boolean" then row.values[field] = value
          elseif value ~= nil then row.values[field] = short(tostring(value)):sub(1, 120) end
        end
      end
    end
  end
  return row
end

local entity
local ok, err = ctx.Try(function()
  entity = EM.ControllingHeroEntity.entity
  out.entity.text = tostring(entity)
  out.entity.type = entity:GetType().FullName
  local base = entity:GetType().BaseType
  out.entity.bases = {}
  for _ = 1, 6 do
    if base == nil then break end
    out.entity.bases[#out.entity.bases + 1] = base.FullName
    base = base.BaseType
  end
end)
if not ok then out.entity.error = short(err) end
if entity ~= nil then
  out.entity.members = members(out.entity.type, entity)
  for _, base in ipairs(out.entity.bases or {}) do
    if base:find("Lens", 1, true) then out.types[base] = members(base, entity) end
    ctx.Yield()
  end
  ctx.Try(function()
    local model = entity.model
    out.model.name = model.name
    out.model.type = model:GetType().FullName
    out.model.components = components(model.gameObject)
    local parent = model.transform.parent
    out.model.parent = parent and parent.name or nil
    out.model.root_components = components(model.transform.root.gameObject)
    local children = {}
    for index = 0, math.min(model.transform.childCount, 24) - 1 do
      local child = model.transform:GetChild(index)
      children[#children + 1] = child.name .. " [" .. table.concat(components(child.gameObject), ",") .. "]"
    end
    out.model.children = children
    out.model.members = members(out.model.type, model)
  end)
end

local DEFAULT_SCAN = { "HeroModel", "ModelLoader", "ModelManager", "ModelShow", "ShowModel", "UIModel", "RoleModel",
  "ResourceManager", "AssetManager", "AssetLoader", "ResLoader", "PrefabLoader", "Clothing", "Showroom", "Display" }
local scan = type(args.scan) == "table" and args.scan or DEFAULT_SCAN
local limit = math.max(1, math.min(200, tonumber(args.scan_limit) or 60))
if type(N) == "table" and type(N.scan_types) == "function" then
  for _, text in ipairs(scan) do
    local oks, list = ctx.Try(function() return N.scan_types(text) end)
    local names = {}
    if oks and type(list) == "table" then
      for index = 1, math.min(#list, limit) do names[index] = tostring(list[index]) end
      out.scan[text] = { count = #list, first = names }
    else
      out.scan[text] = { count = 0, error = oks and "no result" or short(list) }
    end
    ctx.Yield()
  end
end
for _, name in ipairs(type(args.types) == "table" and args.types or {}) do
  out.types[name] = members(name, nil)
  ctx.Yield()
end
ctx.Log("entity %s, model %s", tostring(out.entity.type), tostring(out.model.name))
return out
