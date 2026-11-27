-- 问题：文字（旧版 Text 和 TMP，含中文）能不能显示？鼠标位置能不能读？解锁光标后游戏会不会抢回去？
-- 级别：L1（创建根对象 AP_LuaMod_WriteProbe2 和一个系统字体，解锁光标；结束时全部销毁并还原）
-- 参数：screenshot（可选，截图保存的绝对路径）
-- 可见影响：左上角出现一个测试面板约 1.5 秒，期间鼠标指针可见
local ctx, args = ...
local UE = CS.UnityEngine
local report = { steps = {}, cursor = {}, fonts = {} }
local root, os_font
local function step(name, fn)
  local ok, a, b = ctx.Try(fn)
  report.steps[#report.steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(a) or nil,
    extra = ok and ctx.SafeValue(b) or nil, error = (not ok) and tostring(a):match("^[^\n]*") or nil }
  return ok, a, b
end
local saved_lock, saved_visible
ctx.OnCleanup(function()
  if saved_lock ~= nil then pcall(function() UE.Cursor.lockState = saved_lock; UE.Cursor.visible = saved_visible end) end
  if root ~= nil then pcall(function() UE.Object.Destroy(root) end) end
  -- a font made with CreateDynamicFontFromOSFont is not part of the scene: destroy it too
  if os_font ~= nil then pcall(function() UE.Object.Destroy(os_font) end) end
end)

local function rect_of(go, x, y, w, h)
  local rect = go:GetComponent(typeof(UE.RectTransform))
  rect.anchorMin = UE.Vector2(0, 1); rect.anchorMax = UE.Vector2(0, 1); rect.pivot = UE.Vector2(0, 1)
  rect.anchoredPosition = UE.Vector2(x, -y); rect.sizeDelta = UE.Vector2(w, h)
  return rect
end
local function child(name, parent, x, y, w, h)
  local go = UE.GameObject(name)
  go.layer = 5
  go:AddComponent(typeof(UE.RectTransform))
  go.transform:SetParent(parent.transform, false)
  rect_of(go, x, y, w, h)
  return go
end

step("canvas", function()
  root = UE.GameObject("AP_LuaMod_WriteProbe2"); root.layer = 5
  local canvas = root:AddComponent(typeof(UE.Canvas))
  canvas.renderMode = UE.RenderMode.ScreenSpaceOverlay; canvas.sortingOrder = 30000
  root:AddComponent(typeof(UE.UI.CanvasScaler))
  UE.Object.DontDestroyOnLoad(root)
  return tostring(canvas.pixelRect), canvas.scaleFactor
end)
if root == nil then return report end

local panel
step("panel image", function()
  panel = child("Panel", root, 60, 60, 620, 330)
  local image = panel:AddComponent(typeof(UE.UI.Image))
  image.color = UE.Color(0.08, 0.10, 0.14, 0.92)
  return true
end)

-- legacy UI.Text with an OS font
step("Font.CreateDynamicFontFromOSFont", function()
  os_font = UE.Font.CreateDynamicFontFromOSFont("Microsoft YaHei", 22)
  return tostring(os_font), os_font ~= nil and os_font.name
end)
local function legacy_text(name, y, font, content)
  local go = child(name, panel, 16, y, 580, 40)
  local text = go:AddComponent(typeof(UE.UI.Text))
  text.font = font; text.fontSize = 22; text.color = UE.Color(1, 1, 1, 1)
  text.text = content
  return text
end
local text_os
step("legacy Text + OS font", function()
  text_os = legacy_text("TextOS", 14, os_font, "1 Legacy Text 旧版文字 OS 字体 123")
  return text_os.preferredWidth, text_os.preferredHeight
end)
local builtin
step("Resources.GetBuiltinResource(LegacyRuntime.ttf)", function()
  builtin = UE.Resources.GetBuiltinResource(typeof(UE.Font), "LegacyRuntime.ttf")
  return tostring(builtin)
end)
step("legacy Text + builtin font", function()
  local text = legacy_text("TextBuiltin", 64, builtin, "2 Legacy Text 内置字体 builtin 123")
  return text.preferredWidth, text.preferredHeight
end)

-- TextMeshPro with one of the game's own font assets
local font_assets
step("FindObjectsOfTypeAll(TMP_FontAsset)", function()
  font_assets = UE.Resources.FindObjectsOfTypeAll(typeof(CS.TMPro.TMP_FontAsset))
  local count = font_assets.Length
  for index = 0, math.min(count, 24) - 1 do
    local asset = font_assets[index]
    report.fonts[#report.fonts + 1] = { name = asset.name, mode = tostring(asset.atlasPopulationMode) }
  end
  return count
end)
local tmp_rows = {}
step("TextMeshProUGUI with each of the first 3 font assets", function()
  local made = 0
  for index = 0, math.min(font_assets.Length, 3) - 1 do
    local asset = font_assets[index]
    local go = child("TMP" .. index, panel, 16, 118 + index * 46, 580, 42)
    local tmp = go:AddComponent(typeof(CS.TMPro.TextMeshProUGUI))
    tmp.font = asset; tmp.fontSize = 24; tmp.color = UE.Color(1, 0.92, 0.6, 1)
    tmp.text = (3 + index) .. " TMP 文字测试 " .. asset.name
    tmp_rows[#tmp_rows + 1] = { font = asset.name, component = tmp }
    made = made + 1
  end
  return made
end)
ctx.Frames(3)
step("TMP preferred sizes", function()
  local sizes = {}
  for _, row in ipairs(tmp_rows) do sizes[#sizes + 1] = { font = row.font, width = row.component.preferredWidth, height = row.component.preferredHeight } end
  return sizes
end)
step("legacy preferred sizes after layout", function() return text_os.preferredWidth, text_os.preferredHeight end)

-- mouse + cursor
step("mouse (cursor still as the game left it)", function()
  local p = UE.Input.mousePosition
  return { x = p.x, y = p.y, down = UE.Input.GetMouseButton(0), lock = tostring(UE.Cursor.lockState), visible = UE.Cursor.visible }
end)
step("unlock cursor", function()
  saved_lock = UE.Cursor.lockState; saved_visible = UE.Cursor.visible
  UE.Cursor.lockState = UE.CursorLockMode.None; UE.Cursor.visible = true
  return tostring(UE.Cursor.lockState), UE.Cursor.visible
end)
for frame = 1, 30 do
  ctx.Frames(1)
  local ok, lock, visible, x, y = ctx.Try(function()
    local p = UE.Input.mousePosition
    return tostring(UE.Cursor.lockState), UE.Cursor.visible, p.x, p.y
  end)
  if frame <= 4 or frame % 10 == 0 then
    report.cursor[#report.cursor + 1] = { frame = frame, ok = ok, lock = lock, visible = visible, x = x, y = y }
  end
  if frame == 12 and type(args.screenshot) == "string" then
    step("ScreenCapture.CaptureScreenshot", function() UE.ScreenCapture.CaptureScreenshot(args.screenshot); return args.screenshot end)
  end
end
ctx.Wait(0.6)
step("restore cursor", function()
  UE.Cursor.lockState = saved_lock; UE.Cursor.visible = saved_visible
  local lock, visible = tostring(UE.Cursor.lockState), UE.Cursor.visible
  saved_lock = nil
  return lock, visible
end)
step("destroy", function() UE.Object.Destroy(root); root = nil; return true end)
local failed = 0
for _, entry in ipairs(report.steps) do if not entry.ok then failed = failed + 1 end end
report.failed = failed
ctx.Log("%d steps, %d failed, %d font assets", #report.steps, failed, font_assets and font_assets.Length or -1)
return report
