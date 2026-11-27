-- 问题：游戏的鼠标控制令牌机制（InputManager.AcquireMouseControl 等）从 xLua 侧够得到吗？MouseControlSource 有哪些取值？游戏自己的 Lua 有没有现成的别名？
-- 级别：L0（只读：枚举成员、类型可达性、全局表里的名字；不调用任何会改状态的方法）
-- 参数：无
-- 可见影响：无
local ctx, args = ...
local N = ctx.Native
local out = { globals = {}, enums = {}, lua = {} }
for key, value in pairs(_G) do
  if type(key) == "string" and (key:find("Input", 1, true) or key:find("Mouse", 1, true) or key:find("Cursor", 1, true)) then
    out.globals[#out.globals + 1] = key .. ":" .. type(value)
  end
end
table.sort(out.globals)
for _, name in ipairs({ "Lens.Framework.Managers.MouseControlSource", "Lens.Framework.Managers.RuntimeInputMode" }) do
  local ok, values = ctx.Try(function() return N.enum(N.class(name)) end)
  out.enums[name] = ok and ctx.SafeValue(values) or tostring(values):match("^[^\n]*")
end
local function try(label, fn)
  local ok, value = ctx.Try(fn)
  out.lua[label] = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):match("^[^\n]*"))
end
local IM = CS.Lens.Framework.Managers.InputManager
try("typeof(InputManager)", function() return tostring(typeof(IM)) end)
try("InputManager.GetSelfInstance", function() return type(IM.GetSelfInstance) end)
try("InputManager.Instance", function() return tostring(IM.Instance) end)
try("instance", function() return tostring(IM.GetSelfInstance()) end)
try("instance.AcquireMouseControl", function() return type(IM.GetSelfInstance().AcquireMouseControl) end)
try("instance.ReleaseMouseControl", function() return type(IM.GetSelfInstance().ReleaseMouseControl) end)
try("instance.SetCameraFollowMouse", function() return type(IM.GetSelfInstance().SetCameraFollowMouse) end)
try("static AcquireMouseControl", function() return type(IM.AcquireMouseControl) end)
try("static SetCameraFollowMouse", function() return type(IM.SetCameraFollowMouse) end)
try("MouseControlSource type", function() return tostring(typeof(CS.Lens.Framework.Managers.MouseControlSource)) end)
try("MouseControlToken type", function() return tostring(typeof(CS.Lens.Framework.Managers.MouseControlToken)) end)
try("instance.CurrentControlScheme", function() return IM.GetSelfInstance().CurrentControlScheme end)
local token_class = N.class("Lens.Framework.Managers.MouseControlToken")
if token_class then
  out.token_fields = ctx.SafeValue(N.fields(token_class))
  local methods = {}
  for name in pairs(N.methods(token_class) or {}) do methods[#methods + 1] = name end
  table.sort(methods); out.token_methods = methods
end
for _, method in ipairs({ "AcquireMouseControl", "ReleaseMouseControl", "SetCameraFollowMouse", "SetPlatformMouseControl",
  "ApplyMouseControl", "RefreshMouseControl", "GetSelfInstance", "ForceCallMouse" }) do
  out[method .. "_static"] = ctx.SafeValue((ctx.Try(function() return N.scall(N.class("System.Object"), "ToString") end)))
end
ctx.Log("%d globals", #out.globals)
return out
