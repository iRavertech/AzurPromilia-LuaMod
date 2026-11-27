-- 问题：做游戏内窗口需要的类型（uGUI、TMP、输入、光标等）和静态成员，在这个客户端里能不能用？
-- 级别：L0（只读：只查类型、读几个静态成员，不创建也不修改任何东西）
-- 参数：无
-- 可见影响：无
local TYPES = {
  -- objects and layout
  "UnityEngine.Object", "UnityEngine.GameObject", "UnityEngine.Transform", "UnityEngine.RectTransform",
  "UnityEngine.Component", "UnityEngine.Vector2", "UnityEngine.Vector3", "UnityEngine.Color", "UnityEngine.Rect",
  -- canvas and graphics
  "UnityEngine.Canvas", "UnityEngine.CanvasGroup", "UnityEngine.RenderMode", "UnityEngine.Font",
  "UnityEngine.Resources", "UnityEngine.Sprite", "UnityEngine.Texture2D",
  "UnityEngine.UI.CanvasScaler", "UnityEngine.UI.GraphicRaycaster", "UnityEngine.UI.Graphic",
  "UnityEngine.UI.Image", "UnityEngine.UI.RawImage", "UnityEngine.UI.Text", "UnityEngine.UI.Button",
  "UnityEngine.UI.Toggle", "UnityEngine.UI.InputField", "UnityEngine.UI.ScrollRect", "UnityEngine.UI.Mask",
  "UnityEngine.UI.RectMask2D", "UnityEngine.UI.LayoutElement", "UnityEngine.UI.VerticalLayoutGroup",
  "TMPro.TextMeshProUGUI", "TMPro.TMP_FontAsset", "TMPro.TMP_Text",
  -- input and events
  "UnityEngine.Input", "UnityEngine.KeyCode", "UnityEngine.Cursor", "UnityEngine.CursorLockMode",
  "UnityEngine.EventSystems.EventSystem", "UnityEngine.Events.UnityAction",
  "UnityEngine.InputSystem.Mouse", "UnityEngine.InputSystem.Keyboard",
  -- immediate mode
  "UnityEngine.GUI", "UnityEngine.GUILayout", "UnityEngine.GUIStyle", "UnityEngine.GUIContent",
  -- environment
  "UnityEngine.Screen", "UnityEngine.Time", "UnityEngine.Application", "UnityEngine.Camera",
  "System.Type", "System.Array", "System.IO.File", "System.IO.Directory",
}
-- Static reads that tell whether a reachable type is actually usable.
local STATICS = {
  { "UnityEngine.Screen", "width" }, { "UnityEngine.Screen", "height" }, { "UnityEngine.Screen", "fullScreen" },
  { "UnityEngine.Time", "frameCount" }, { "UnityEngine.Application", "unityVersion" },
  { "UnityEngine.Application", "isFocused" }, { "UnityEngine.Input", "mousePosition" },
  { "UnityEngine.Cursor", "lockState" }, { "UnityEngine.Cursor", "visible" },
  { "UnityEngine.EventSystems.EventSystem", "current" }, { "UnityEngine.Camera", "main" },
}
local XLUA = { "hotfix", "private_accessible", "cast", "import_type", "import_generic_type", "access",
  "load_assembly", "getmetatable", "setmetatable", "metatable_operation", "tofunction", "release" }

return function(ctx)
  local report = { types = {}, statics = {}, reachable = {}, missing = {} }
  for index, name in ipairs(TYPES) do
    local _, info = ctx.Lookup(name)
    report.types[name] = info
    local bucket = info.reachable and report.reachable or report.missing
    bucket[#bucket + 1] = name
    if index % 12 == 0 then ctx.Yield({ stage = "types", done = index, total = #TYPES }) end
  end
  for _, pair in ipairs(STATICS) do
    local type_name, member = pair[1], pair[2]
    local key = type_name .. "." .. member
    if report.types[type_name] and report.types[type_name].reachable then
      local value = ctx.Lookup(type_name)
      local ok, got = ctx.Try(function() return value[member] end)
      report.statics[key] = ok and { lua_type = type(got), text = ctx.SafeValue(got) } or { error = got }
    else
      report.statics[key] = { skipped = "type not reachable" }
    end
  end
  ctx.Yield({ stage = "helpers" })
  report.typeof = type(rawget(_G, "typeof"))
  local xlua_table = rawget(_G, "xlua")
  report.xlua = {}
  if type(xlua_table) == "table" then
    for _, name in ipairs(XLUA) do report.xlua[name] = type(xlua_table[name]) end
  end
  report.native_bridge = {}
  if type(ctx.Native) == "table" then
    for name, value in pairs(ctx.Native) do
      if type(name) == "string" then report.native_bridge[name] = type(value) end
    end
  end
  ctx.Log("%d reachable, %d missing", #report.reachable, #report.missing)
  return report
end
