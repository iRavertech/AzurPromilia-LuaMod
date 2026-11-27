-- 问题：Lua 能不能创建一棵 UI 对象树（画布、面板、图片）、设置它、再把它删掉？
-- 级别：L1（创建一个根对象 AP_LuaMod_WriteProbe，结束时销毁）
-- 参数：无
-- 可见影响：无（根对象和画布全程处于禁用状态，不会画出来）
local ctx = ...
local UE = CS.UnityEngine
local steps, root = {}, nil
local function step(name, fn)
  local ok, a, b = ctx.Try(fn)
  steps[#steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(a) or nil, extra = ok and ctx.SafeValue(b) or nil,
    error = (not ok) and tostring(a):match("^[^\n]*") or nil }
  return ok, a, b
end
ctx.OnCleanup(function()
  if root ~= nil then pcall(function() UE.Object.Destroy(root) end) end
end)

step("GameObject(name)", function() root = UE.GameObject("AP_LuaMod_WriteProbe"); return tostring(root) end)
if root == nil then return { steps = steps } end
step("SetActive(false)", function() root:SetActive(false); return root.activeSelf end)
step("layer = 5", function() root.layer = 5; return root.layer end)

local canvas, scaler, raycaster
step("AddComponent(Canvas)", function() canvas = root:AddComponent(typeof(UE.Canvas)); return tostring(canvas) end)
step("canvas.renderMode = Overlay", function()
  canvas.renderMode = UE.RenderMode.ScreenSpaceOverlay; return tostring(canvas.renderMode) end)
step("canvas.sortingOrder", function() canvas.sortingOrder = 30000; return canvas.sortingOrder end)
step("canvas.enabled = false", function() canvas.enabled = false; return canvas.enabled end)
step("AddComponent(CanvasScaler)", function() scaler = root:AddComponent(typeof(UE.UI.CanvasScaler)); return tostring(scaler) end)
step("AddComponent(GraphicRaycaster)", function() raycaster = root:AddComponent(typeof(UE.UI.GraphicRaycaster)); return tostring(raycaster) end)
step("root.transform is RectTransform", function() return tostring(root.transform), tostring(root.transform:GetType()) end)

local child, rect, image
step("child GameObject + SetParent", function()
  child = UE.GameObject("Panel")
  child.transform:SetParent(root.transform, false)
  return child.transform.parent == root.transform
end)
step("AddComponent(Image)", function() image = child:AddComponent(typeof(UE.UI.Image)); return tostring(image) end)
step("image.color = Color(r,g,b,a)", function()
  image.color = UE.Color(0.1, 0.12, 0.16, 0.9); return tostring(image.color) end)
step("GetComponent(RectTransform)", function() rect = child:GetComponent(typeof(UE.RectTransform)); return tostring(rect) end)
step("rect anchors / pivot / position / size", function()
  rect.anchorMin = UE.Vector2(0, 1); rect.anchorMax = UE.Vector2(0, 1); rect.pivot = UE.Vector2(0, 1)
  rect.anchoredPosition = UE.Vector2(100, -80); rect.sizeDelta = UE.Vector2(400, 300)
  return tostring(rect.anchoredPosition), tostring(rect.sizeDelta)
end)
step("Vector2 fields", function() local v = rect.sizeDelta; return v.x, v.y end)
step("image.raycastTarget", function() image.raycastTarget = true; return image.raycastTarget end)
step("Object.DontDestroyOnLoad", function() UE.Object.DontDestroyOnLoad(root); return true end)
step("transform.childCount", function() return root.transform.childCount end)
ctx.Frames(2)
step("still alive after 2 frames", function() return root ~= nil and root.name end)
step("Object.Destroy(root)", function() UE.Object.Destroy(root); return true end)
ctx.Frames(2)
step("destroyed (== nil)", function() local gone = (root == nil) or root:Equals(nil); return gone end)
root = nil
local failed = 0
for _, entry in ipairs(steps) do if not entry.ok then failed = failed + 1 end end
ctx.Log("%d steps, %d failed", #steps, failed)
return { failed = failed, steps = steps }
