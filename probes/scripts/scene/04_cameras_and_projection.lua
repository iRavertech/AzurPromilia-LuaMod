-- 问题：场景里有哪些相机（哪个画游戏界面）？主相机的 WorldToScreenPoint 能不能用来把世界坐标投到屏幕上？
-- 级别：L0（只读属性和一次纯计算的投影）
-- 参数：无
-- 可见影响：无
local ctx, args = ...
local U = CS.UnityEngine
local out = { cameras = {}, canvases = {} }
local all = U.Camera.allCameras
out.camera_count = all.Length
for index = 0, math.min(all.Length, 8) - 1 do
  local camera = all[index]
  out.cameras[#out.cameras + 1] = { name = camera.name, enabled = camera.enabled, depth = camera.depth,
    culling_mask = camera.cullingMask, layer = camera.gameObject.layer, orthographic = camera.orthographic,
    tag = camera.gameObject.tag, clear = tostring(camera.clearFlags) }
end
local ok, value = ctx.Try(function()
  local entity = CS.Lens.Gameplay.Modules.BigWorld.EntityManager.ControllingHeroEntity.entity
  local p = entity.transform.position
  local screen = U.Camera.main:WorldToScreenPoint(U.Vector3(p.x, p.y, p.z))
  return string.format("hero feet -> screen (%.1f, %.1f) depth %.2f of %dx%d", screen.x, screen.y, screen.z,
    U.Screen.width, U.Screen.height)
end)
out.projection = ok and value or ("ERR " .. tostring(value):match("^[^\n]*"))
-- root canvases: which render mode / camera the game UI uses (bounded)
local okc, err = ctx.Try(function()
  local canvases = U.Object.FindObjectsOfType(typeof(U.Canvas))
  out.canvas_count = canvases.Length
  local shown = 0
  for index = 0, canvases.Length - 1 do
    local canvas = canvases[index]
    if canvas.isRootCanvas and shown < 12 then
      shown = shown + 1
      local camera = canvas.worldCamera
      out.canvases[#out.canvases + 1] = { name = canvas.name, mode = tostring(canvas.renderMode),
        order = canvas.sortingOrder, camera = camera ~= nil and not camera:Equals(nil) and camera.name or "none",
        layer = canvas.gameObject.layer, enabled = canvas.enabled }
    end
  end
end)
if not okc then out.canvas_error = tostring(err):match("^[^\n]*") end
ctx.Log("%d cameras, %s canvases", out.camera_count, tostring(out.canvas_count))
return out
