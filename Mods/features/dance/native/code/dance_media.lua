-- What a song brings besides the dance: its camera work and its music.
--
-- The playback adapter (ext.dances.native_adapter) tells this module when a dancer is on
-- stage and where the stage is; the first dancer of a performance leads, and its clock drives
-- both:
--   camera  the song's .apc track (tools\motion\vmd_extras.py) is played through
--           ext.utils.camera_rig: each rendered frame the camera is put where the track says,
--           in the stage's space (its origin and facing are the lead dancer's at the start).
--           If something else has the camera (the free camera), the dance does not take it.
--   music   the song's .apa file - float32 PCM made locally by build_library.py --music -
--           goes into a Unity AudioClip in one piece (File.ReadAllBytes + Buffer.BlockCopy on
--           the C# side, nothing per sample in Lua) and plays on an AudioSource of our own
--           object; every tick it is checked against the dance clock and put back in step.
-- Both can be switched on the dance page; the choice is kept in runtime/dance_media.json.
--
-- The engine side is one port each (replaceable in tests):
--   audio  { Load(path) -> clip | nil, reason;  Play(clip, seconds, volume) -> player;
--            Time(player) -> seconds;  Seek(player, s);  Pause(player, paused);  Stop(player, clip) }
local lifecycle=require("ext.utils.lifecycle")
local logs=require("ext.services.logs")
local clock=require("ext.services.clock")
local storage=require("ext.services.storage")
local paths=require("ext.utils.paths")
local maths=require("ext.utils.camera_math")
local rig=require("ext.utils.camera_rig")
local motions=require("ext.dances.motion")
local config=require("config.default.local_dances")
local M={}
local MODULE="ext.dances.dance_media"
local SETTINGS="runtime/dance_media.json"
local defaults=type(config.media)=="table" and config.media or {}
local settings={camera=defaults.camera~=false,music=defaults.music~=false}
local lead=nil                     -- the handle whose clock drives camera and music
local camera={track=nil,token=nil,path=nil,origin=nil,pose={},refused=nil}
local music={player=nil,clip=nil,path=nil,state=nil,reason=nil,paused=false}
local last_message

local function say(level,text,details)
  last_message=text
  pcall(logs.Append,level,MODULE,"media",text,details)
end
local function load_settings()
  local value=storage.ReadJson(storage.Path(SETTINGS),4096)
  if type(value)=="table" then
    if type(value.camera)=="boolean" then settings.camera=value.camera end
    if type(value.music)=="boolean" then settings.music=value.music end
  end
end
local function save_settings()
  storage.WriteJson(storage.Path(SETTINGS),{schema_version=1,camera=settings.camera,music=settings.music})
end

-- ------------------------------------------------------------------ audio port
local unity={}
local function UE()return CS.UnityEngine end
local function header_of(path)
  local file,err=paths.Open(path,"rb")
  if not file then return nil,"音乐文件打不开："..tostring(err or path)end
  local head=file:read(65536)or ""
  file:close()
  local line_end=head:find("\n",1,true)
  if not line_end then return nil,"音乐文件缺少文件头" end
  local ok,header=pcall(require("ext.utils.json").decode,head:sub(1,line_end-1))
  if not ok or type(header)~="table" or header.format~="apa1" then return nil,"不认识的音乐文件格式" end
  local rate,channels,frames=tonumber(header.rate),tonumber(header.channels),tonumber(header.frames)
  if not rate or rate<8000 or rate>192000 or not channels or channels<1 or channels>2 or not frames or frames<1 then
    return nil,"音乐文件头无效"
  end
  return {rate=rate,channels=channels,frames=frames,first=line_end},nil
end
function unity.Load(path)
  local header,why=header_of(path)
  if not header then return nil,why end
  local System=CS.System
  local bytes
  local ok=pcall(function()bytes=System.IO.File.ReadAllBytes(path)end)
  if not ok or bytes==nil then
    -- no System.IO.File in this client: hand the Lua string over as a byte[] instead
    local file=paths.Open(path,"rb")
    if not file then return nil,"音乐文件打不开" end
    local data=file:read("a");file:close()
    bytes=System.IO.MemoryStream(data):ToArray()
  end
  local count=header.frames*header.channels
  if bytes.Length<header.first+count*4 then return nil,"音乐文件长度不符" end
  local samples=System.Array.CreateInstance(typeof(System.Single),count)
  System.Buffer.BlockCopy(bytes,header.first,samples,0,count*4)
  local clip=UE().AudioClip.Create("AP_LuaMod_Music",header.frames,header.channels,header.rate,false)
  if not clip:SetData(samples,0)then return nil,"音乐数据没有写进去" end
  return clip
end
function unity.Play(clip,seconds,volume)
  local engine=UE()
  local object=engine.GameObject("AP_LuaMod_Music")
  engine.Object.DontDestroyOnLoad(object)
  local source=object:AddComponent(typeof(engine.AudioSource))
  -- the game listens through Wwise and CRI; Unity's own audio needs a listener of its own
  local listener=engine.Object.FindObjectOfType(typeof(engine.AudioListener))
  if listener==nil or listener:Equals(nil)then object:AddComponent(typeof(engine.AudioListener))end
  source.playOnAwake=false
  source.spatialBlend=0
  source.loop=false
  source.volume=volume
  source.clip=clip
  source.time=math.max(0,seconds)
  source:Play()
  return {object=object,source=source}
end
function unity.Time(player)return player.source.time end
function unity.Playing(player)return player.source.isPlaying end
function unity.Seek(player,seconds)player.source.time=math.max(0,seconds)end
function unity.Pause(player,paused)if paused then player.source:Pause()else player.source:UnPause()end end
function unity.Stop(player,clip)
  local engine=UE()
  if player and player.object~=nil then pcall(function()player.source:Stop()end);engine.Object.Destroy(player.object)end
  if clip~=nil then engine.Object.Destroy(clip)end
end
local audio
-- nil restores the engine port.
function M.Configure(value)audio=value;return true end
local function port()return audio or unity end

-- ------------------------------------------------------------------ the lead's clock
local function lead_seconds(handle)
  local seconds=handle.clock_seconds or 0
  if not handle.clock_paused and handle.clock_at then
    seconds=seconds+math.max(0,math.min(0.5,clock.Monotonic()-handle.clock_at))
  end
  return seconds
end
local function camera_frame()
  local handle,track,origin=lead,camera.track,camera.origin
  if not(handle and track and origin)then return nil end
  local local_pose=motions.SampleCamera(track,lead_seconds(handle),camera.pose)
  local x,z=maths.RotateY(local_pose.x,local_pose.z,origin.yaw)
  return {x=origin.x+x,y=origin.y+local_pose.y,z=origin.z+z,yaw=maths.Wrap(local_pose.yaw+origin.yaw),
    pitch=local_pose.pitch,roll=local_pose.roll,fov=local_pose.fov}
end
local function start_camera()
  if camera.token or not settings.camera or not camera.track or not lead then return end
  local token,holder=rig.Take(MODULE,function()return camera_frame()end)
  if not token then
    if camera.refused~=holder then camera.refused=holder;say("info","相机正被其他功能使用（"..tostring(holder).."），舞蹈镜头没有接管")end
    return
  end
  camera.token=token;camera.refused=nil
end
local function stop_camera()
  if camera.token then rig.Release(camera.token);camera.token=nil end
end
local function stop_music()
  if music.player or music.clip then pcall(port().Stop,music.player,music.clip)end
  music.player,music.clip,music.state,music.paused=nil,nil,nil,false
end

-- ------------------------------------------------------------------ adapter hooks
-- entry: the playback entry; folder: the song's folder under the Lua root; origin: { x, y, z, yaw }.
function M.Begin(handle,entry,folder,origin)
  if lead~=nil then return false end
  lead=handle
  local declaration=entry and entry.declaration or {}
  camera.track,camera.path,camera.origin,camera.refused=nil,nil,origin,nil
  local name=declaration.camera
  if type(name)=="string" and name:match("^[%w_%-%.]+$")and not name:find("..",1,true)and folder then
    camera.path=paths.LuaRoot().."/"..folder.."/motion/"..name
    local track,why=motions.LoadTrack(camera.path,"apc1")
    if track then camera.track=track else say("warning","舞蹈镜头文件读不了",why)end
  end
  music.path,music.reason=nil,nil
  local song=declaration.music
  if type(song)=="string" and song:match("^[%w_%-%.]+$")and not song:find("..",1,true)then
    music.path=paths.LuaRoot().."/data/features/dance/playback/music/"..song
  end
  return true
end
function M.IsLead(handle)return handle~=nil and lead==handle end
-- Every tick of the lead: start what is wanted, keep the music in step.
function M.Update(handle,seconds,paused)
  if lead~=handle then return end
  if settings.camera then start_camera()else stop_camera()end
  if not settings.music or not music.path then
    if music.player then stop_music()end
    return
  end
  if music.state=="failed" then return end
  if not music.clip then
    local ok,clip,why=pcall(port().Load,music.path)
    if not ok or not clip then
      music.state="failed";music.reason=(ok and why)or tostring(clip)
      say("info","这支舞没有可播放的音乐："..tostring(music.reason))
      return
    end
    music.clip=clip
  end
  if not music.player then
    if paused then return end
    local ok,player=pcall(port().Play,music.clip,seconds,math.max(0,math.min(1,tonumber(defaults.music_volume)or 0.8)))
    if not ok then music.state="failed";music.reason=tostring(player);say("warning","音乐没有播起来",music.reason);return end
    music.player=player;music.state="playing";music.paused=false
    return
  end
  if paused~=music.paused then pcall(port().Pause,music.player,paused);music.paused=paused end
  if paused then return end
  local ok,at=pcall(port().Time,music.player)
  if ok and type(at)=="number" and math.abs(at-seconds)>(tonumber(defaults.music_tolerance)or 0.12)then
    pcall(port().Seek,music.player,seconds)
  end
end
function M.End(handle)
  if lead~=handle then return true end
  stop_camera();stop_music()
  lead=nil;camera.track=nil;camera.origin=nil
  return true
end

-- ------------------------------------------------------------------ settings for the page
function M.Settings()return {camera=settings.camera,music=settings.music}end
function M.SetCamera(on)
  settings.camera=on==true;save_settings()
  if not settings.camera then stop_camera()end
  return true,settings.camera and "舞蹈镜头：开（有镜头的歌会接管画面）" or "舞蹈镜头：关"
end
function M.SetMusic(on)
  settings.music=on==true;save_settings()
  if not settings.music then stop_music()end
  return true,settings.music and "音乐：开" or "音乐：关"
end
function M.GetStatus()
  return {lead=lead~=nil,camera=settings.camera,music=settings.music,camera_track=camera.track~=nil,
    camera_active=camera.token~=nil,camera_refused=camera.refused,music_state=music.state,music_reason=music.reason,
    message=last_message}
end
load_settings()
lifecycle.AddCleanup(function()
  stop_camera();stop_music();lead=nil
  return true
end,"stop the dance camera and music",MODULE)
return M
