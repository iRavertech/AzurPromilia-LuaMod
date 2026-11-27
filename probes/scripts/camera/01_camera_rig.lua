-- 问题：主相机由谁驱动（挂了哪些脚本、父节点链是什么、有没有 Cinemachine）？游戏有哪些相机/时间管理类型？Time.timeScale 现在是多少？
-- 级别：L0（只读属性和运行时类型元数据，不调用游戏函数，不改任何对象）
-- 参数：scan（按子串搜索类型名，默认见 DEFAULT_SCAN）；types（要列出成员的类型全名）；scan_limit（每个子串最多列多少个，默认 80）
-- 可见影响：无
local ctx, args = ...
local U = CS.UnityEngine
local N = ctx.Native
local out = { time = {}, main = {}, chain = {}, scan = {}, types = {} }

for label, read in pairs({
  time_scale = function() return U.Time.timeScale end,
  fixed_delta = function() return U.Time.fixedDeltaTime end,
  maximum_delta = function() return U.Time.maximumDeltaTime end,
  unscaled_delta = function() return U.Time.unscaledDeltaTime end,
  capture_framerate = function() return U.Time.captureFramerate end,
}) do
  local ok, value = ctx.Try(read)
  out.time[label] = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):match("^[^\n]*"))
end

local function components(go)
  local list = {}
  local all = go:GetComponents(typeof(U.Component))
  for index = 0, all.Length - 1 do
    local c = all[index]
    if c ~= nil then
      local kind = c:GetType()
      local row = kind.FullName
      local okb, enabled = pcall(function() return c.enabled end)
      if okb and enabled ~= nil then row = row .. (enabled and "" or " (disabled)") end
      list[#list + 1] = row
    end
  end
  return list
end

local ok, err = ctx.Try(function()
  local camera = U.Camera.main
  out.main.name = camera.name
  out.main.fov = camera.fieldOfView
  out.main.near = camera.nearClipPlane
  out.main.far = camera.farClipPlane
  local p, e = camera.transform.position, camera.transform.eulerAngles
  out.main.position = { p.x, p.y, p.z }
  out.main.euler = { e.x, e.y, e.z }
  out.main.components = components(camera.gameObject)
  local node, depth = camera.transform, 0
  while node ~= nil and depth < 12 do
    out.chain[#out.chain + 1] = { name = node.name, active = node.gameObject.activeSelf,
      components = components(node.gameObject), children = node.childCount }
    node = node.parent
    depth = depth + 1
  end
  local children = {}
  for index = 0, math.min(camera.transform.childCount, 16) - 1 do
    local child = camera.transform:GetChild(index)
    children[#children + 1] = child.name .. " " .. table.concat(components(child.gameObject), ",")
  end
  out.main.children = children
end)
if not ok then out.main_error = tostring(err):match("^[^\n]*") end

local DEFAULT_SCAN = { "CameraManager", "CameraController", "CameraMode", "CameraState", "Cinemachine", "FreeCamera",
  "FreeLook", "PhotoCamera", "PhotoMode", "TimeScale", "TimeManager", "GamePause", "PauseManager" }
local scan = type(args.scan) == "table" and args.scan or DEFAULT_SCAN
local limit = math.max(1, math.min(300, tonumber(args.scan_limit) or 80))
if type(N) == "table" and type(N.scan_types) == "function" then
  for _, text in ipairs(scan) do
    local oks, list = ctx.Try(function() return N.scan_types(text) end)
    local names = {}
    if oks and type(list) == "table" then
      for index = 1, math.min(#list, limit) do names[index] = tostring(list[index]) end
      out.scan[text] = { count = #list, first = names }
    else
      out.scan[text] = { count = 0, error = oks and "no result" or tostring(list):match("^[^\n]*") }
    end
    ctx.Yield()
  end
else
  out.scan_error = "原生桥不可用"
end

local function sorted_keys(set)
  local list = {}
  for name in pairs(set or {}) do list[#list + 1] = tostring(name) end
  table.sort(list)
  return list
end
for _, name in ipairs(type(args.types) == "table" and args.types or {}) do
  local okc, class = ctx.Try(function() return N.class(name) end)
  if okc and class ~= nil then
    local row = { methods = {}, fields = {}, properties = {} }
    local okm, methods = ctx.Try(function() return N.methods(class) end)
    for _, method in ipairs(okm and sorted_keys(methods) or {}) do
      local sigs = {}
      for argc = 0, 6 do
        local oks, text = ctx.Try(function() return N.signature(name, method, argc) end)
        if oks and type(text) == "string" and text:find("%(") then sigs[#sigs + 1] = text end
      end
      row.methods[method] = #sigs > 0 and sigs or { "?" }
    end
    local okf, fields = ctx.Try(function() return N.fields(class) end)
    if okf and type(fields) == "table" then for i = 1, #fields do row.fields[i] = tostring(fields[i]) end end
    local okp, props = ctx.Try(function() return N.props(class) end)
    row.properties = okp and sorted_keys(props) or {}
    out.types[name] = row
  else
    out.types[name] = "missing"
  end
  ctx.Yield()
end
ctx.Log("timeScale %s, main camera %s", tostring(out.time.time_scale), tostring(out.main.name))
return out
