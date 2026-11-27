-- Motion files of this framework (".apm"): sampled local bone rotations for this game's
-- skeleton, plus the position of the root bone. Pure Lua, no game access.
--
--   line 1   JSON header, ended by "\n":
--            { "format": "apm1", "fps": 30, "frames": 240, "duration": 8.0,
--              "bones": [ "Hips", "LowerBack", ... ],     -- names of the driven bones
--              "root": "Hips", "root_rest": [x, y, z] }   -- which bone also moves, and where it rests
--   then     frames x ( 3 float32 root position  +  bones x 4 float32 quaternion x y z w ),
--            little endian. Positions are the root bone's local position (metres).
--
-- A file is read once and kept as one string; a pose is unpacked from it on demand, so a
-- three-minute dance costs its file size in memory and nothing to parse.
local json=require("ext.utils.json")
local paths=require("ext.utils.paths")
local M={}
local MAX_BYTES=64*1024*1024
local MAX_BONES=256

-- data: the whole file as a string. -> motion | nil, reason
function M.Parse(data)
  if type(data)~="string" then return nil,"动作文件为空" end
  local line_end=data:find("\n",1,true)
  if not line_end or line_end>65536 then return nil,"动作文件缺少文件头" end
  local ok,header=pcall(json.decode,data:sub(1,line_end-1))
  if not ok or type(header)~="table" then return nil,"动作文件头无法解析" end
  if header.format~="apm1" then return nil,"不认识的动作文件格式："..tostring(header.format)end
  local fps,frames,bones=header.fps,header.frames,header.bones
  if type(fps)~="number" or fps<1 or fps>240 then return nil,"动作文件帧率无效" end
  if type(frames)~="number" or frames<1 or frames~=math.floor(frames)then return nil,"动作文件帧数无效" end
  if type(bones)~="table" or #bones<1 or #bones>MAX_BONES then return nil,"动作文件骨骼表无效" end
  local names,root_index={},nil
  for index,name in ipairs(bones)do
    if type(name)~="string" or name=="" then return nil,"动作文件骨骼名无效" end
    names[index]=name
    if name==header.root then root_index=index end
  end
  local stride=12+16*#names
  if #data-line_end~=stride*frames then
    return nil,string.format("动作文件长度不符：应为 %d 字节，实际 %d",stride*frames,#data-line_end)
  end
  local rest=type(header.root_rest)=="table" and header.root_rest or {0,0,0}
  return {fps=fps,frames=frames,bones=names,root=header.root,root_index=root_index,
    root_rest={tonumber(rest[1])or 0,tonumber(rest[2])or 0,tonumber(rest[3])or 0},
    duration=type(header.duration)=="number" and header.duration or frames/fps,
    data=data,first=line_end+1,stride=stride}
end
function M.Load(path)
  local file,err=paths.Open(path,"rb")
  if not file then return nil,"动作文件打不开："..tostring(err or path)end
  local data=file:read(MAX_BYTES+1)or ""
  file:close()
  if #data>MAX_BYTES then return nil,"动作文件太大" end
  return M.Parse(data)
end

-- Fills `pose` with the pose at `seconds`: pose[1..4n] = x y z w of every bone in file
-- order, pose.px/py/pz = root position. Frames are blended (shortest way round); a
-- looping motion blends its last frame into its first.
function M.Sample(motion,seconds,loop,pose)
  local frames=motion.frames
  local position=math.max(0,seconds)*motion.fps
  local index,blend
  if loop then
    position=position%frames
    index=math.floor(position);blend=position-index
  else
    if position>=frames-1 then index=frames-1;blend=0
    else index=math.floor(position);blend=position-index end
  end
  local following=index+1
  if following>=frames then following=loop and 0 or frames-1 end
  local data,stride,unpack=motion.data,motion.stride,string.unpack
  local a=motion.first+index*stride
  local b=motion.first+following*stride
  local ax,ay,az=unpack("<fff",data,a)
  if blend>0 then
    local bx,by,bz=unpack("<fff",data,b)
    pose.px,pose.py,pose.pz=ax+(bx-ax)*blend,ay+(by-ay)*blend,az+(bz-az)*blend
  else
    pose.px,pose.py,pose.pz=ax,ay,az
  end
  a=a+12;b=b+12
  local slot=1
  for _=1,#motion.bones do
    local x,y,z,w=unpack("<ffff",data,a)
    if blend>0 then
      local x2,y2,z2,w2=unpack("<ffff",data,b)
      if x*x2+y*y2+z*z2+w*w2<0 then x2,y2,z2,w2=-x2,-y2,-z2,-w2 end
      x,y,z,w=x+(x2-x)*blend,y+(y2-y)*blend,z+(z2-z)*blend,w+(w2-w)*blend
      local length=math.sqrt(x*x+y*y+z*z+w*w)
      if length>0 then x,y,z,w=x/length,y/length,z/length,w/length end
    end
    pose[slot],pose[slot+1],pose[slot+2],pose[slot+3]=x,y,z,w
    slot=slot+4;a=a+16;b=b+16
  end
  return pose
end

-- Tracks: the same container with plain float32 channels per frame (tools\motion\vmd_extras.py)
--   "apf1"  facial expression weights, header.shapes names the channels ("mesh_head/talk_a")
--   "apc1"  camera: x y z yaw pitch roll fov cut, in the stage's space
local TRACK_CHANNELS={apc1=8}
function M.ParseTrack(data,format)
  if type(data)~="string" then return nil,"轨道文件为空" end
  local line_end=data:find("\n",1,true)
  if not line_end or line_end>65536 then return nil,"轨道文件缺少文件头" end
  local ok,header=pcall(json.decode,data:sub(1,line_end-1))
  if not ok or type(header)~="table" then return nil,"轨道文件头无法解析" end
  if header.format~=format then return nil,"不认识的轨道格式："..tostring(header.format)end
  local fps,frames=header.fps,header.frames
  if type(fps)~="number" or fps<1 or fps>240 then return nil,"轨道帧率无效" end
  if type(frames)~="number" or frames<1 or frames~=math.floor(frames)then return nil,"轨道帧数无效" end
  local channels=TRACK_CHANNELS[format]
  if format=="apf1" then
    if type(header.shapes)~="table" or #header.shapes<1 or #header.shapes>128 then return nil,"表情轨道的形变表无效" end
    channels=#header.shapes
  end
  if not channels then return nil,"不认识的轨道格式："..tostring(format)end
  local stride=4*channels
  if #data-line_end~=stride*frames then
    return nil,string.format("轨道文件长度不符：应为 %d 字节，实际 %d",stride*frames,#data-line_end)
  end
  return {format=format,fps=fps,frames=frames,channels=channels,header=header,data=data,first=line_end+1,stride=stride,
    pattern="<"..string.rep("f",channels),duration=frames/fps}
end
function M.LoadTrack(path,format)
  local file,err=paths.Open(path,"rb")
  if not file then return nil,"轨道文件打不开："..tostring(err or path)end
  local data=file:read(MAX_BYTES+1)or ""
  file:close()
  if #data>MAX_BYTES then return nil,"轨道文件太大" end
  return M.ParseTrack(data,format)
end
-- The two frames around `seconds` and how far between them: a, b are filled with the channel
-- values (a[1..n], b[1..n]); returns the blend 0..1. Past the end the last frame holds.
function M.TrackRows(track,seconds,a,b)
  local position=math.max(0,seconds)*track.fps
  local index,blend
  if position>=track.frames-1 then index=track.frames-1;blend=0
  else index=math.floor(position);blend=position-index end
  local following=math.min(track.frames-1,index+1)
  local row={string.unpack(track.pattern,track.data,track.first+index*track.stride)}
  for i=1,track.channels do a[i]=row[i]end
  row={string.unpack(track.pattern,track.data,track.first+following*track.stride)}
  for i=1,track.channels do b[i]=row[i]end
  return blend
end
-- Face weights at `seconds` into out[1..n] (linear between frames).
function M.SampleFace(track,seconds,out,scratch_a,scratch_b)
  local a,b=scratch_a or {},scratch_b or {}
  local t=M.TrackRows(track,seconds,a,b)
  for i=1,track.channels do out[i]=a[i]+(b[i]-a[i])*t end
  return out
end
-- Camera pose at `seconds` in the stage's space: { x, y, z, yaw, pitch, roll, fov }. Angles go
-- the short way round; a frame marked as a cut is not blended into.
local function wrap(angle)angle=angle%360;if angle>180 then angle=angle-360 end;return angle end
function M.SampleCamera(track,seconds,pose)
  pose=pose or {}
  local a,b={},{}
  local t=M.TrackRows(track,seconds,a,b)
  if b[8]==1 then t=0 end
  pose.x,pose.y,pose.z=a[1]+(b[1]-a[1])*t,a[2]+(b[2]-a[2])*t,a[3]+(b[3]-a[3])*t
  pose.yaw=wrap(a[4]+wrap(b[4]-a[4])*t)
  pose.pitch=a[5]+(b[5]-a[5])*t
  pose.roll=wrap(a[6]+wrap(b[6]-a[6])*t)
  pose.fov=a[7]+(b[7]-a[7])*t
  return pose
end
return M
