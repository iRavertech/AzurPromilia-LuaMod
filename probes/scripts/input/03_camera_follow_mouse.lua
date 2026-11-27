-- 问题：调用游戏自己的 InputManager.SetCameraFollowMouse(false) 能不能让鼠标指针自由（相当于按住 Alt），再调 true 能不能还原？
-- 级别：L1（切换游戏的鼠标控制约 1 秒；结束时调回 true，和探针开始前指针锁定的状态一致时才算还原）
-- 参数：seconds（保持自由多久，默认 1，最多 3）；wait_focus（最多等多少秒让游戏窗口回到前台且指针处于锁定状态，默认 0 不等）
-- 可见影响：鼠标指针出现约 1 秒，期间镜头不跟随鼠标
local ctx, args = ...
local U = CS.UnityEngine
local IM = CS.Lens.Framework.Managers.InputManager
local seconds = math.max(0.3, math.min(3, tonumber(args.seconds) or 1))
local function cursor()
  return { lock = tostring(U.Cursor.lockState), visible = U.Cursor.visible, focused = U.Application.isFocused }
end
local wait_focus = math.max(0, math.min(590, tonumber(args.wait_focus) or 0))
local waited = 0
-- a meaningful run needs the game in front with the cursor captured by the camera
while waited < wait_focus do
  local now = cursor()
  if now.focused and now.lock ~= "None: 0" then break end
  ctx.Wait(0.5); waited = waited + 0.5
end
local out = { before = cursor(), waited = waited }
local switched = false
ctx.OnCleanup(function()
  if switched then pcall(function() IM.SetCameraFollowMouse(true) end) end
end)
switched = true
IM.SetCameraFollowMouse(false)
ctx.Frames(3)
out.after_3_frames = cursor()
ctx.Wait(seconds)
out.after_wait = cursor()
IM.SetCameraFollowMouse(true)
switched = false
ctx.Frames(3)
out.restored_3_frames = cursor()
ctx.Wait(0.3)
out.restored = cursor()
out.same_as_before = out.restored.lock == out.before.lock and out.restored.visible == out.before.visible
ctx.Log("before %s/%s -> free %s/%s -> restored %s/%s", out.before.lock, tostring(out.before.visible),
  out.after_wait.lock, tostring(out.after_wait.visible), out.restored.lock, tostring(out.restored.visible))
return out
