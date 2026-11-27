-- Playback adapter of this client (see ext.dances.backend for the contract).
--
-- This game's characters have no humanoid Avatar and are driven by the game's own
-- animator, so a dance is played on a STAND-IN (ext.dances.native_actors): a bare copy
-- of the model whose bones nobody else writes. The pose for the current time is unpacked
-- from the motion file and written to the bones' local rotations on every rendered frame
-- (ext.utils.render_beat); the tick only keeps the clock. Where the per-frame callback is not
-- available the tick writes the pose itself, which looks choppier (the tick is ~30/s).
--
-- A song package points at its motion in the action declaration:
--   { id = "main", name = "…", duration = 8, loop = true, motion = "sway.apm" }
--   or per part:  parts = { { name = "…", motion = "a.apm" }, { name = "…", motion = "b.apm" } }
-- The file is looked up in the package's own folder, under motion/.
--
-- options.actor is the stand-in the stage brought on. Without one (the simple dance
-- page) the adapter brings the player's own stand-in on and takes it off again at the end.
--
-- A declaration may also name (all made by tools\motion\build_library.py):
--   face   = "x.apf"   facial expression weights for the stand-in's face (per part like motion)
--   camera = "x.apc"   the song's camera work      } played by ext.dances.dance_media,
--   music  = "x.apa"   the song's music (local)    } driven by the first dancer's clock
local motions=require("ext.dances.motion")
local actors=require("ext.dances.actors")
local paths=require("ext.utils.paths")
local logs=require("ext.services.logs")
local clock=require("ext.services.clock")
local render_beat=require("ext.utils.render_beat")
local config=require("config.default.local_dances")
local M={}
local MODULE="ext.dances.native_adapter"
local cache={}                   -- path -> { motion = , users = n }
local live={}                    -- handle -> true while a bound dancer is on stage
local follow_frames              -- defined below; joins / leaves the per-frame callback
local bind_face                  -- defined below; finds the face shapes of a stand-in
local LEAVE_DISTANCE=2
-- A dance walks around; on uneven ground the stand-in follows the surface under its hips.
local GROUND_EVERY,GROUND_REACH,GROUND_EASE=4,2.5,0.35
local world_module
local function ground_at(x,y,z)
  if world_module==nil then
    local ok,value=pcall(require,"ext.dances.world")
    world_module=ok and type(value)=="table" and value or false
  end
  if not world_module then return nil end
  return world_module.Ground(x,y,z)
end
local function UE()return CS.UnityEngine end

function M.Available()
  local ok,ready=pcall(function()return typeof(UE().Transform)~=nil and typeof(UE().Quaternion)~=nil end)
  if not(ok and ready)then return false,"舞蹈播放后端需要的 UnityEngine 类型不可用" end
  return actors.Available()
end

-- The file a declaration names for this part (`field` of the part, else of the action).
local function song_file(entry,part,field)
  local declaration=entry.declaration or {}
  local name=declaration[field]
  local parts=declaration.parts
  if type(parts)=="table" and type(parts[part])=="table" and parts[part][field] then name=parts[part][field] end
  if type(name)~="string" or not name:match("^[%w_%-%.]+$")or name:find("..",1,true)then return nil end
  local folder=require("ext.dances.packages").Folder(entry.song)
  if not folder then return nil end
  return paths.LuaRoot().."/"..folder.."/motion/"..name
end
local function motion_path(entry,part)return song_file(entry,part,"motion")end
local media_module
local function media()
  if media_module==nil then
    local ok,value=pcall(require,"ext.dances.dance_media")
    media_module=ok and type(value)=="table" and value or false
  end
  return media_module or nil
end
local function acquire_motion(path)
  local slot=cache[path]
  if not slot then
    local motion,why=motions.Load(path)
    if not motion then return nil,why end
    slot={motion=motion,users=0}
    cache[path]=slot
  end
  slot.users=slot.users+1
  return slot.motion
end
local function release_motion(path)
  local slot=path and cache[path]
  if not slot then return end
  slot.users=slot.users-1
  if slot.users<=0 then cache[path]=nil end
end

function M.Begin(entry,member,options)
  local part=math.max(1,math.floor(tonumber(options.part)or 1))
  local path=motion_path(entry,part)
  if not path then return nil,"这支舞没有登记动作文件" end
  local motion,why=acquire_motion(path)
  if not motion then return nil,why end
  local handle={member=member,path=path,motion=motion,loop=entry.loop==true,pose={},last=nil,entry=entry,part=part}
  if options.actor~=nil then
    handle.actor=options.actor
  else
    -- no stage: the player's own stand-in, where the player stands
    local anchor,anchor_error=actors.Anchor()
    if not anchor then release_motion(path);return nil,anchor_error end
    local actor,actor_error=actors.Acquire("player",anchor)
    if not actor then release_motion(path);return nil,actor_error end
    handle.actor=actor;handle.owns_actor=true;handle.anchor=anchor;handle.ticks=0
  end
  return handle
end

-- The song's facial expressions: each channel of the face track is a blend shape on one of
-- the stand-in's face meshes ("mesh_head/talk_a"); a shape the model lacks is skipped.
function bind_face(handle)
  local path=song_file(handle.entry,handle.part,"face")
  local model=handle.actor.model
  if not path or model==nil then return end
  local track,why=motions.LoadTrack(path,"apf1")
  if not track then pcall(logs.Append,"info",MODULE,"face","表情文件读不了",why);return end
  local ok,targets=pcall(function()
    local meshes={}
    local list=model:GetComponentsInChildren(typeof(UE().SkinnedMeshRenderer),true)
    for index=0,list.Length-1 do
      local renderer=list[index]
      meshes[renderer.name]=meshes[renderer.name]or renderer
    end
    local found={}
    for channel,name in ipairs(track.header.shapes)do
      local mesh_name,shape=name:match("^([^/]+)/(.+)$")
      local renderer=mesh_name and meshes[mesh_name]
      if renderer then
        local shape_index=renderer.sharedMesh:GetBlendShapeIndex(shape)
        if shape_index>=0 then found[#found+1]={channel=channel,renderer=renderer,index=shape_index}end
      end
    end
    return found
  end)
  if ok and #targets>0 then
    handle.face={track=track,targets=targets,weights={},a={},b={}}
  else
    pcall(logs.Append,"info",MODULE,"face","替身脸上没有表情文件里的形变",ok and "" or tostring(targets))
  end
end
-- Looks the motion's bones up on the stand-in once; a bone the model does not have is skipped.
local function bind(handle)
  local bones=handle.actor.bones
  if type(bones)~="table" then return false,"替身没有骨架" end
  local targets,found={},0
  for index,name in ipairs(handle.motion.bones)do
    local bone=bones[name]
    if bone~=nil then targets[index]=bone;found=found+1 end
  end
  if found==0 then return false,"替身的骨架和动作文件对不上" end
  handle.targets=targets
  handle.missing=#handle.motion.bones-found
  local root=handle.motion.root_index and targets[handle.motion.root_index]
  if root then
    -- a taller or shorter character keeps its own hip height: positions are scaled to it
    local rest=root.localPosition
    local authored=handle.motion.root_rest[2]
    handle.root=root
    handle.root_scale=(authored>0.05 and rest.y>0.05)and rest.y/authored or 1
  end
  if handle.missing>0 then
    pcall(logs.Append,"info",MODULE,"bind",string.format("%s：动作里有 %d 根骨骼在这个角色身上没有",
      tostring(handle.actor.actor),handle.missing))
  end
  local standin=type(config.standin)=="table" and config.standin or {}
  if standin.face~=false then bind_face(handle)end
  local stage=media()
  if stage then
    local origin=nil
    local model=handle.actor.model
    if model~=nil then
      pcall(function()
        local t=model.transform
        local p=t.position
        origin={x=p.x,y=p.y,z=p.z,yaw=t.eulerAngles.y}
      end)
    end
    origin=origin or(handle.anchor and {x=handle.anchor.x,y=handle.anchor.y,z=handle.anchor.z,yaw=handle.anchor.yaw or 0})
    if origin then pcall(stage.Begin,handle,handle.entry,require("ext.dances.packages").Folder(handle.entry.song),origin)end
  end
  return true
end
-- Writes the pose at `seconds` to the stand-in's bones.
local function write_pose(handle,seconds)
  if handle.last==seconds then return end                  -- paused, or asked twice for the same time
  handle.last=seconds
  local engine=UE()
  local motion=handle.motion
  local pose=motions.Sample(motion,seconds,handle.loop,handle.pose)
  local quaternion=engine.Quaternion
  local targets=handle.targets
  local slot=1
  for index=1,#motion.bones do
    local bone=targets[index]
    if bone then bone.localRotation=quaternion(pose[slot],pose[slot+1],pose[slot+2],pose[slot+3])end
    slot=slot+4
  end
  if handle.root then
    local scale=handle.root_scale
    handle.root.localPosition=engine.Vector3(pose.px*scale,pose.py*scale,pose.pz*scale)
  end
  local face=handle.face
  if face then
    local weights=motions.SampleFace(face.track,seconds,face.weights,face.a,face.b)
    for _,target in ipairs(face.targets)do
      target.renderer:SetBlendShapeWeight(target.index,weights[target.channel])
    end
  end
end
-- Every rendered frame: each dancer's clock is carried on from its last tick (real time,
-- unless paused) and the pose for that moment is written. The registry's clock runs on real
-- time too, so the next tick lands where this one was heading.
local function frame()
  local now=clock.Monotonic()
  for handle in pairs(live)do
    if handle.targets and not handle.ended then
      local seconds=handle.clock_seconds
      if not handle.clock_paused then seconds=seconds+math.max(0,math.min(0.5,now-handle.clock_at))end
      write_pose(handle,seconds)
    end
  end
end
function follow_frames()
  if next(live)~=nil then render_beat.Add(MODULE,frame)else render_beat.Remove(MODULE)end
end
function M.Update(handle,seconds,paused)
  if not handle.targets then
    local ready,reason=actors.Ready(handle.actor)
    if ready==false then return "failed",reason or "替身不可用" end
    if ready~=true then return "loading" end
    local bound,why=bind(handle)
    if not bound then return "failed",why end
  end
  if handle.owns_actor then
    -- the real character is hidden while its stand-in dances: walking away ends the dance
    handle.ticks=handle.ticks+1
    if handle.ticks%30==0 then
      local here=actors.Anchor()
      if here and math.sqrt((here.x-handle.anchor.x)^2+(here.z-handle.anchor.z)^2)>LEAVE_DISTANCE then
        return "finished"
      end
    end
  end
  -- the clock of this dancer; the per-frame callback runs it on between two ticks
  handle.clock_seconds,handle.clock_at,handle.clock_paused=seconds,clock.Monotonic(),paused==true
  if not live[handle]then live[handle]=true;follow_frames()end
  if not render_beat.Running()then write_pose(handle,seconds)end   -- no per-frame callback: the tick draws
  local stage=media()
  if stage and stage.IsLead(handle)then
    local ok,err=pcall(stage.Update,handle,seconds,paused==true)
    if not ok then pcall(logs.Append,"warning",MODULE,"media","舞蹈镜头或音乐出错",tostring(err))end
  end
  if handle.root then
    local engine=UE()
    handle.ground_tick=(handle.ground_tick or 0)+1
    if handle.ground_tick%GROUND_EVERY==0 then
      local model=handle.actor.model
      if model~=nil then
        local base=model.transform.position
        handle.base_y=handle.base_y or base.y
        local hips=handle.root.position
        local ground=ground_at(hips.x,base.y,hips.z)
        -- a surface far above or below the stage (a tree, a ledge) is not the floor
        if ground and math.abs(ground-handle.base_y)<=GROUND_REACH and math.abs(ground-base.y)>0.005 then
          model.transform.position=engine.Vector3(base.x,base.y+(ground-base.y)*GROUND_EASE,base.z)
        end
      end
    end
  end
  return "playing"
end
function M.End(handle)
  if handle.ended then return true end
  if handle.owns_actor and handle.actor~=nil then
    local done,why=actors.Release(handle.actor)
    if not done then return false,why end
  end
  handle.ended=true
  local stage=media()
  if stage then pcall(stage.End,handle)end
  if live[handle]then live[handle]=nil;follow_frames()end
  handle.actor=nil;handle.targets=nil;handle.root=nil;handle.face=nil
  release_motion(handle.path)
  return true
end
function M.CachedMotions()
  local count=0
  for _ in pairs(cache)do count=count+1 end
  return count
end
function M.FrameStatus()
  local dancers=0
  for _ in pairs(live)do dancers=dancers+1 end
  local beat=render_beat.GetStatus()
  return {dancers=dancers,per_frame=beat.running,frames=beat.frames,reason=beat.reason}
end
require("ext.utils.lifecycle").AddCleanup(function()
  live={}
  return render_beat.Remove(MODULE)
end,"stop drawing dancers every frame",MODULE)
return M
