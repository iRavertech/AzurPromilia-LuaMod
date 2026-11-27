-- Moving the game's main camera, one owner at a time (the free camera, a dance's camera).
--
-- The game drives its camera through Cinemachine and its CameraManager, which write the
-- camera's pose again on every frame in LateUpdate. Unity's Application.onBeforeRender comes
-- after that and before drawing: a pose written there is what is drawn, and the next frame
-- the game writes its own again. So taking the camera changes no game object and no setting,
-- and letting go needs nothing put back (probes/scripts/camera/02, 2026-11-27: 190 of 193
-- frames called back, the game's own value stayed untouched underneath).
--
--   local token, holder = rig.Take(owner, frame)   frame(dt, game) -> pose | nil, every rendered frame
--                                                   (game: the game camera's pose this frame)
--   rig.Release(token)
--   rig.GamePose()                                  the game camera's pose right now
--   rig.Tick()                                      the holder calls this from its tick: it drives the
--                                                   camera there when the per-frame callback is missing
-- A pose is { x, y, z, yaw, pitch, roll, fov } (see ext.utils.camera_math). frame returning
-- nil leaves the game's pose on screen for that frame. Only one owner at a time: a second
-- Take is refused with the holder's name (ext.services.leases).
local lifecycle=require("ext.utils.lifecycle")
local render_beat=require("ext.utils.render_beat")
local leases=require("ext.services.leases")
local logs=require("ext.services.logs")
local clock=require("ext.services.clock")
local maths=require("ext.utils.camera_math")
local M={}
local MODULE="ext.utils.camera_rig"
local KEY="camera.main"

local unity={}
local function UE()return CS.UnityEngine end
local cached
local function camera()
  if cached~=nil then
    local alive=pcall(function()return cached.enabled end)
    if alive and not cached:Equals(nil)then return cached end
    cached=nil
  end
  cached=require("ext.services.contracts").Require("camera.main").main
  return cached
end
function unity.Read()
  local cam=camera()
  local t=cam.transform
  local p,e=t.position,t.eulerAngles
  return {x=p.x,y=p.y,z=p.z,pitch=maths.Wrap(e.x),yaw=maths.Wrap(e.y),roll=maths.Wrap(e.z),fov=cam.fieldOfView}
end
function unity.Write(pose)
  local cam=camera()
  local engine=UE()
  local qx,qy,qz,qw=maths.Quat(pose.pitch,pose.yaw,pose.roll or 0)
  cam.transform:SetPositionAndRotation(engine.Vector3(pose.x,pose.y,pose.z),engine.Quaternion(qx,qy,qz,qw))
  if pose.fov then cam.fieldOfView=pose.fov end
end
function unity.SetFov(fov)camera().fieldOfView=fov end
function unity.DeltaTime()return UE().Time.unscaledDeltaTime end

local port
local holder=nil                  -- { owner, token, frame, game_fov, frames, errors }
local last_tick=nil
-- nil restores the engine port (tests pass { Read(), Write(pose), SetFov(fov), DeltaTime() }).
function M.Configure(value)port=value;return true end
local function active()return port or unity end

local function drive(dt)
  local current=holder
  if not current then return end
  local ok,game=pcall(active().Read)
  if not ok then game=nil end
  local fine,pose=pcall(current.frame,dt,game)
  if not fine then
    current.errors=current.errors+1
    if current.errors==1 then pcall(logs.Append,"warning",MODULE,"frame","相机控制出错："..tostring(current.owner),tostring(pose))end
    return
  end
  if type(pose)=="table" then
    local wrote,why=pcall(active().Write,pose)
    if wrote then current.frames=current.frames+1;current.wrote_fov=current.wrote_fov or pose.fov~=nil
    else
      current.errors=current.errors+1
      if current.errors==1 then pcall(logs.Append,"warning",MODULE,"write","写入相机失败",tostring(why))end
    end
  end
end
local function frame()
  local ok,dt=pcall(active().DeltaTime)
  drive(ok and tonumber(dt)or 0)
end

function M.Take(owner,frame_fn)
  assert(type(owner)=="string" and type(frame_fn)=="function","camera_rig.Take(owner, frame)")
  if holder and holder.owner==owner then holder.frame=frame_fn;return holder.token end
  if holder then return nil,holder.owner end
  local token,busy=leases.Acquire(KEY,owner)
  if not token and busy==owner then
    -- left over from before a reload of this module (the lease table outlives it)
    leases.ReleaseAll(owner)
    token,busy=leases.Acquire(KEY,owner)
  end
  if not token then return nil,busy end
  local ok,game=pcall(active().Read)
  holder={owner=owner,token=token,frame=frame_fn,game_fov=ok and game and game.fov or nil,frames=0,errors=0}
  render_beat.Add(MODULE,frame)
  last_tick=nil
  return token
end
function M.Release(token)
  if not holder or holder.token~=token then return true end
  local done=holder
  holder=nil
  render_beat.Remove(MODULE)
  leases.Release(KEY,done.owner,token)
  -- the game sets the lens again itself; this only covers the frame in between
  if done.wrote_fov and done.game_fov then pcall(active().SetFov,done.game_fov)end
  return true
end
function M.Holder()return holder and tostring(holder.owner)or leases.Holder(KEY)end
function M.Owns(token)return holder~=nil and holder.token==token end
function M.GamePose()
  local ok,pose=pcall(active().Read)
  if ok then return pose end
  return nil,tostring(pose)
end
-- Without the per-frame callback the framework tick drives the camera (choppy, but working).
function M.Tick()
  if not holder or render_beat.Running()then last_tick=nil;return end
  local now=clock.Monotonic()
  drive(last_tick and now-last_tick or 0)
  last_tick=now
end
function M.GetStatus()
  return {held=holder~=nil,owner=holder and tostring(holder.owner)or nil,frames=holder and holder.frames or 0,
    errors=holder and holder.errors or 0,per_frame=render_beat.Running()}
end
lifecycle.AddCleanup(function()
  if holder then M.Release(holder.token)end
  return true
end,"give the camera back to the game",MODULE)
return M
