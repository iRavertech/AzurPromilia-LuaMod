-- 问题：给 UI 图片设一个颜色值，屏幕上实际显示成多少？（用来确定颜色换算方式和暗部可用的亮度）
-- 级别：L1（创建两个对比用的画布 AP_LuaMod_Calibration1 / 2，结束时销毁）
-- 参数：screenshot（截图保存的绝对路径）；values（可选，要测的灰度值列表，0–1，最多约 40 个）
-- 可见影响：左上角出现几行灰色色块约 1 秒
--
-- 色块位置固定（x = 100 + 50 * 序号，y 见各行），从截图里按坐标读回像素即可。
--   row A  raw value                         row B  Color.linear
--   row C  raw value, canvas.vertexColorAlwaysGammaSpace = true (when that property exists)
--   row D  Color.gamma
local ctx, args = ...
local UE = CS.UnityEngine
local VALUES = { 0.05, 0.10, 0.15, 0.20, 0.30, 0.40, 0.50, 0.60, 0.80, 1.00 }
if type(args.values) == "table" and #args.values > 0 then VALUES = args.values end   -- at most ~40 fit on screen
local roots, report = {}, { values = VALUES, rows = {} }
ctx.OnCleanup(function() for _, root in ipairs(roots) do pcall(function() UE.Object.Destroy(root) end) end end)

local function canvas(name, order)
  local root = UE.GameObject(name); root.layer = 5
  local component = root:AddComponent(typeof(UE.Canvas))
  component.renderMode = UE.RenderMode.ScreenSpaceOverlay; component.sortingOrder = order
  root:AddComponent(typeof(UE.UI.CanvasScaler))
  UE.Object.DontDestroyOnLoad(root)
  roots[#roots + 1] = root
  return root, component
end
local function swatch(parent, x, y, color)
  local go = UE.GameObject("swatch"); go.layer = 5
  go:AddComponent(typeof(UE.RectTransform))
  go.transform:SetParent(parent.transform, false)
  local rect = go:GetComponent(typeof(UE.RectTransform))
  rect.anchorMin = UE.Vector2(0, 1); rect.anchorMax = UE.Vector2(0, 1); rect.pivot = UE.Vector2(0, 1)
  rect.anchoredPosition = UE.Vector2(x, -y); rect.sizeDelta = UE.Vector2(40, 40)
  local image = go:AddComponent(typeof(UE.UI.Image))
  image.color = color; image.raycastTarget = false
end
local function row(parent, y, label, make)
  for index, value in ipairs(VALUES) do swatch(parent, 100 + (index - 1) * 50, y, make(value)) end
  report.rows[#report.rows + 1] = { label = label, y = y }
end

local first = canvas("AP_LuaMod_Calibration1", 30001)
-- a white backing strip so alpha / blending cannot influence the reading
swatch(first, 90, 90, UE.Color(1, 1, 1, 1))
row(first, 100, "A raw", function(v) return UE.Color(v, v, v, 1) end)
row(first, 150, "B linear", function(v) return UE.Color(v, v, v, 1).linear end)
row(first, 250, "D gamma", function(v) return UE.Color(v, v, v, 1).gamma end)

local second, component = canvas("AP_LuaMod_Calibration2", 30002)
local ok, value = ctx.Try(function()
  component.vertexColorAlwaysGammaSpace = true
  return component.vertexColorAlwaysGammaSpace
end)
report.vertex_gamma_flag = ok and { settable = true, value = value } or { settable = false, error = tostring(value):match("^[^\n]*") }
row(second, 200, "C raw + vertexColorAlwaysGammaSpace", function(v) return UE.Color(v, v, v, 1) end)

ok, value = ctx.Try(function() return tostring(first:GetComponent(typeof(UE.Canvas)).vertexColorAlwaysGammaSpace) end)
report.default_flag = ok and value or tostring(value):match("^[^\n]*")
ctx.Wait(0.4)
if type(args.screenshot) == "string" then UE.ScreenCapture.CaptureScreenshot(args.screenshot) end
ctx.Wait(0.7)
return report
