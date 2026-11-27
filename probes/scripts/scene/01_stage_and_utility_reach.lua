-- 问题：做"舞台定位"（地面高度、场景名、玩家位置）和几个本地小功能（截图、帧率、画质、相机）要读的接口，在这个客户端里够得到吗？当前值是多少？
-- 级别：L0（只读：读静态属性；向下的射线检测只查询物理场景，不改变任何东西）
-- 参数：object_name（玩家模型根对象名；不给时取 EntityManager.ControllingHeroEntity 的模型）；radius（地面采样半径，米，默认 3）
-- 可见影响：无
local ctx, args = ...
local N = ctx.Native
local U = CS.UnityEngine
local radius = math.max(0.5, math.min(10, tonumber(args.radius) or 3))

local steps = {}
local function step(name, fn)
  local ok, value = ctx.Try(fn)
  steps[#steps + 1] = { name = name, ok = ok, value = ok and ctx.SafeValue(value) or nil,
    error = (not ok) and tostring(value):match("^[^\n]*") or nil }
  return ok, value
end

-- 1. 类型是否够得到
local reach = {}
for _, name in ipairs({ "UnityEngine.Physics", "UnityEngine.RaycastHit", "UnityEngine.Ray", "UnityEngine.LayerMask",
  "UnityEngine.SceneManagement.SceneManager", "UnityEngine.Application", "UnityEngine.QualitySettings",
  "UnityEngine.Screen", "UnityEngine.ScreenCapture", "UnityEngine.Camera", "UnityEngine.Time",
  "UnityEngine.Light", "UnityEngine.RenderSettings", "UnityEngine.Canvas", "UnityEngine.AudioListener",
  "UnityEngine.GameObject", "UnityEngine.PrimitiveType", "UnityEngine.MeshRenderer", "UnityEngine.Material",
  "UnityEngine.Shader", "UnityEngine.LineRenderer", "UnityEngine.Rendering.Volume" }) do
  local ok, _, info = ctx.Try(function() return ctx.Lookup(name) end)
  reach[name] = ok and type(info) == "table" and info.reachable == true
end

-- 2. 只读的当前值
local values = {}
local function read(label, fn)
  local ok, value = ctx.Try(fn)
  values[label] = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):match("^[^\n]*"))
end
read("scene_name", function() return U.SceneManagement.SceneManager.GetActiveScene().name end)
read("scene_count", function() return U.SceneManagement.SceneManager.sceneCount end)
read("target_frame_rate", function() return U.Application.targetFrameRate end)
read("vsync_count", function() return U.QualitySettings.vSyncCount end)
read("quality_level", function() return U.QualitySettings.GetQualityLevel() end)
read("lod_bias", function() return U.QualitySettings.lodBias end)
read("shadow_distance", function() return U.QualitySettings.shadowDistance end)
read("anti_aliasing", function() return U.QualitySettings.antiAliasing end)
read("screen", function() return U.Screen.width .. "x" .. U.Screen.height end)
read("refresh_rate", function() return U.Screen.currentResolution.refreshRate end)
read("time_scale", function() return U.Time.timeScale end)
read("unscaled_delta", function() return U.Time.unscaledDeltaTime end)
read("audio_listener_volume", function() return U.AudioListener.volume end)
read("camera_main", function()
  local camera = U.Camera.main
  assert(camera ~= nil and not camera:Equals(nil), "Camera.main is nil")
  local p, e = camera.transform.position, camera.transform.eulerAngles
  return string.format("%s fov=%.1f pos=(%.1f,%.1f,%.1f) euler=(%.1f,%.1f,%.1f) cull=%d", camera.name,
    camera.fieldOfView, p.x, p.y, p.z, e.x, e.y, e.z, camera.cullingMask)
end)
read("camera_count", function() return U.Camera.allCamerasCount end)

-- 3. 玩家模型的位置和朝向
local name = type(args.object_name) == "string" and args.object_name or nil
if not name and type(N) == "table" then
  step("native: controlled hero -> model object name", function()
    local manager = N.class("Lens.Gameplay.Modules.BigWorld.EntityManager")
    -- the hero being controlled; MainPlayer is only an invisible container entity
    local handle = N.scall(manager, "get_ControllingHeroEntity")
    assert(handle ~= nil, "ControllingHeroEntity is nil (not in the world yet?)")
    local entity = N.call(handle, "get_entity")
    assert(entity ~= nil, "ControllingHeroEntity.entity is nil")
    local model = N.get(entity, "m_model")
    assert(model ~= nil, "entity.m_model is nil")
    name = N.call(N.call(model, "get_gameObject"), "get_name")
    return name
  end)
end
local player = {}
local origin
if name then
  step("player transform", function()
    local object = U.GameObject.Find(name)
    assert(object ~= nil and not object:Equals(nil), "object not found")
    local p, e = object.transform.position, object.transform.eulerAngles
    player = { object_name = name, x = p.x, y = p.y, z = p.z, yaw = e.y, layer = object.layer }
    origin = p
    return string.format("(%.2f, %.2f, %.2f) yaw %.1f layer %d", p.x, p.y, p.z, e.y, object.layer)
  end)
end

-- 4. 地面采样：玩家脚下和四周共 9 个点，从上往下打射线
local ground = { samples = {} }
if origin and reach["UnityEngine.Physics"] then
  step("ground raycasts", function()
    local hit_count, low, high = 0, math.huge, -math.huge
    for _, offset in ipairs({ { 0, 0 }, { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }) do
      local from = U.Vector3(origin.x + offset[1] * radius, origin.y + 3, origin.z + offset[2] * radius)
      -- Raycast(origin, direction, distance) resolves to the overload without the hit in xLua,
      -- so RaycastAll is used: its signature is unambiguous and it returns the hits.
      local ok, hits = ctx.Try(function() return U.Physics.RaycastAll(from, U.Vector3.down, 12) end)
      local row = { dx = offset[1] * radius, dz = offset[2] * radius, call_ok = ok, hits = ok and hits.Length or 0,
        seen = {} }
      if ok then
        local best
        for index = 0, hits.Length - 1 do
          local hit = hits[index]
          local collider = hit.collider
          local layer, trigger = collider.gameObject.layer, collider.isTrigger
          if #row.seen < 6 then
            row.seen[#row.seen + 1] = string.format("%s layer=%d trigger=%s y=%.2f", collider.name, layer,
              tostring(trigger), hit.point.y)
          end
          -- the ground: not a trigger volume, not a character (the hero's own capsule is on its layer)
          if not trigger and layer ~= player.layer and (best == nil or hit.point.y > best.y) then
            best = { y = hit.point.y, collider = collider.name, layer = layer }
          end
        end
        if best then
          row.y = best.y; row.dy = best.y - origin.y; row.collider = best.collider; row.layer = best.layer
          hit_count = hit_count + 1; low = math.min(low, best.y); high = math.max(high, best.y)
        end
      else
        row.error = tostring(hits):match("^[^\n]*")
      end
      ground.samples[#ground.samples + 1] = row
    end
    ground.hits = hit_count
    ground.height_range = hit_count > 0 and (high - low) or nil
    return string.format("%d/9 hits, range %s", hit_count, tostring(ground.height_range))
  end)
end

local failed = 0
for _, row in ipairs(steps) do if not row.ok then failed = failed + 1 end end
ctx.Log("%d steps, %d failed; scene=%s", #steps, failed, tostring(values.scene_name))
return { ok = failed == 0, reach = reach, values = values, player = player, ground = ground, steps = steps }
