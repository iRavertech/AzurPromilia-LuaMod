-- 问题：世界空间的 uGUI 画布能不能在场景里画出地面标记（平铺的色块 + 立着的文字），会不会被主相机渲染？
-- 级别：L1（创建一个根对象，约 2 秒后销毁；新建的字体一并销毁）
-- 参数：shot（截图保存路径，可选）；seconds（显示多久，默认 2，最多 4）；size（色块边长，米，默认 2）
-- 可见影响：当前角色脚下出现一块青色方形标记和"舞台"两个字，约 2 秒
local ctx, args = ...
local U = CS.UnityEngine
local seconds = math.max(0.5, math.min(4, tonumber(args.seconds) or 2))
local size = math.max(0.5, math.min(10, tonumber(args.size) or 2))
local root, font
ctx.OnCleanup(function()
  if root ~= nil then pcall(function() U.Object.Destroy(root) end) end
  if font ~= nil then pcall(function() U.Object.Destroy(font) end) end
end)

local steps = {}
local function step(name, fn)
  local ok, value = ctx.Try(fn)
  steps[#steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(value) or nil,
    error = (not ok) and tostring(value):match("^[^\n]*") or nil }
  return ok, value
end

local position, yaw
step("hero position", function()
  local entity = CS.Lens.Gameplay.Modules.BigWorld.EntityManager.ControllingHeroEntity.entity
  local p = entity.transform.position
  position = U.Vector3(p.x, p.y, p.z)
  yaw = entity.transform.rotation.eulerAngles.y
  return string.format("(%.2f, %.2f, %.2f) yaw %.1f", p.x, p.y, p.z, yaw)
end)
if not position then return { ok = false, steps = steps } end

local linear = false
pcall(function() linear = U.QualitySettings.activeColorSpace == U.ColorSpace.Linear end)
local function color(r, g, b, a)
  local value = U.Color(r, g, b, a)
  return linear and value.linear or value
end
local function canvas_object(name, parent, width, height, scale)
  local object = U.GameObject(name)
  object.transform:SetParent(parent, false)
  local canvas = object:AddComponent(typeof(U.Canvas))
  canvas.renderMode = U.RenderMode.WorldSpace
  local rect = object:GetComponent(typeof(U.RectTransform))
  rect.sizeDelta = U.Vector2(width, height)
  object.transform.localScale = U.Vector3(scale, scale, scale)
  return object, canvas
end

step("flat patch on the ground", function()
  root = U.GameObject("AP_LuaMod_StageMarker")
  root.transform.position = U.Vector3(position.x, position.y + 0.06, position.z)
  root.transform.rotation = U.Quaternion.Euler(0, yaw, 0)
  local patch = canvas_object("patch", root.transform, 100, 100, size / 100)
  patch.transform.localRotation = U.Quaternion.Euler(90, 0, 0)
  local image = patch:AddComponent(typeof(U.UI.Image))
  image.color = color(0.1, 0.9, 0.9, 0.55)
  image.raycastTarget = false
  return "layer " .. root.layer
end)
step("upright label", function()
  font = U.Font.CreateDynamicFontFromOSFont("Microsoft YaHei", 48)
  local label = canvas_object("label", root.transform, 400, 100, 0.005)
  label.transform.localPosition = U.Vector3(0, 2.1, 0)
  local text = label:AddComponent(typeof(U.UI.Text))
  text.font = font
  text.fontSize = 48
  text.alignment = U.TextAnchor.MiddleCenter
  text.text = "舞台"
  text.color = color(1, 1, 1, 1)
  text.raycastTarget = false
  -- face the camera
  local camera = U.Camera.main
  label.transform.rotation = U.Quaternion.Euler(0, camera.transform.eulerAngles.y, 0)
  return true
end)
ctx.Wait(0.4)
if type(args.shot) == "string" and args.shot ~= "" then
  step("screenshot", function() U.ScreenCapture.CaptureScreenshot(args.shot); return args.shot end)
end
ctx.Wait(seconds)
local failed = 0
for _, row in ipairs(steps) do if not row.ok then failed = failed + 1 end end
ctx.Log("%d steps, %d failed", #steps, failed)
return { ok = failed == 0, steps = steps, linear_color_space = linear }
