-- Handy tools (便捷工具): small local conveniences that only touch this client's display.
--   screenshots    plain, or "clean" (game interface, this menu and scene markers hidden
--                  for the shot), optionally at twice the resolution
--   game interface hide / show the game's own interface (its UI camera), e.g. to watch a dance
--   frame rate     a reading on the page
-- Nothing here changes game state: the interface toggle is a camera switch that is put
-- back when the module unloads, and screenshots are files under Mods\data\screenshots.
--
-- The engine is reached through one surface (replaceable in tests):
--   { Capture(path, scale), SetGameUi(visible) -> true | false, reason, Frames() -> frames rendered so far }
local storage=require("ext.services.storage")
local logs=require("ext.services.logs")
local clock=require("ext.services.clock")
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local panel=require("ext.ui.remote_panel")
local M={}
local MODULE="ext.tools.toolkit"
local FOLDER="runtime/screenshots"
local SETTLE,HOLD=3,8        -- frames to wait before the capture, and before things come back
local surface
local ui_hidden=false
local shot
local fps={first=nil,since=nil,value=nil}
local last_message
local serial=0

local unity={}
local function UE()return CS.UnityEngine end
function unity.Capture(path,scale)
  if scale>1 then UE().ScreenCapture.CaptureScreenshot(path,scale)
  else UE().ScreenCapture.CaptureScreenshot(path)end
end
-- The game draws its interface with a second camera; switching that camera off hides the
-- interface without touching any page or UI state (probe scene, 2026-11-27).
-- The camera is looked up by its object, NOT through Camera.allCameras: that list only
-- holds enabled cameras, so a camera switched off could never be found again there.
local ui_camera
local function game_ui_camera()
  if ui_camera~=nil then
    local alive=pcall(function()return ui_camera.enabled end)
    if alive and not ui_camera:Equals(nil)then return ui_camera end
    ui_camera=nil
  end
  local object=UE().GameObject.Find("[UI Camera]")
  if object~=nil and not object:Equals(nil)then
    local camera=object:GetComponent(typeof(UE().Camera))
    if camera~=nil and not camera:Equals(nil)then ui_camera=camera end
  end
  return ui_camera
end
function unity.SetGameUi(visible)
  local camera=game_ui_camera()
  if camera==nil then return false,"没有找到游戏的界面相机" end
  camera.enabled=visible
  if camera.enabled~=visible then return false,"界面相机没有切换成功" end
  return true
end
function unity.Frames()return UE().Time.frameCount end

-- nil restores the engine surface.
function M.Configure(value)surface=value;return true end
local function port()return surface or unity end
local function say(level,text,details)
  last_message=text
  pcall(logs.Append,level,MODULE,"toolkit",text,details)
end
local function set_game_ui(visible)
  local ok,done,reason=pcall(port().SetGameUi,visible)
  if not ok then return false,tostring(done)end
  if done~=true then return false,reason or "游戏界面没有切换成功" end
  return true
end

function M.GameUiHidden()return ui_hidden end
function M.SetGameUiHidden(hidden)
  hidden=hidden==true
  if hidden==ui_hidden then return true end
  local ok,why=set_game_ui(not hidden)
  if not ok then say("warning","游戏界面未能"..(hidden and "隐藏" or "恢复").."："..tostring(why));return false,why end
  ui_hidden=hidden
  say("info",hidden and "游戏界面已隐藏（再点一次恢复）" or "游戏界面已恢复")
  return true
end

-- options = { clean = true to hide the game interface for the shot, scale = 1 | 2 }
function M.Shoot(options)
  options=options or {}
  if shot then return false,"上一张截图还没完成" end
  local folder=storage.Path(FOLDER)
  local made,why=storage.EnsureDirectory(folder)
  if made==false then say("warning","截图目录不可用",tostring(why));return false,"截图目录不可用" end
  local scale=options.scale==2 and 2 or 1
  serial=serial+1
  local name=string.format("shot-%s-%02d%s.png",os.date("%Y%m%d-%H%M%S"),serial%100,scale>1 and "-2x" or "")
  shot={path=folder.."/"..name,name=name,scale=scale,clean=options.clean==true,phase="settle",frames=SETTLE,
    panel_was=panel.IsVisible()}
  -- this menu and the scene markers never belong in a picture
  panel.SetVisible(false)
  local markers=package.loaded["ext.ui.world_markers"]
  if markers and markers.SetSuspended then markers.SetSuspended(true);shot.markers=markers end
  if shot.clean and not ui_hidden then
    local ok=set_game_ui(false)
    shot.ui_switched=ok==true
  end
  return true
end
local function restore_after_shot()
  local done=shot
  local restored=true
  shot=nil
  if done.ui_switched then
    local ok,why=set_game_ui(true)
    if not ok then
      -- keep the truth on the page: the button now reads "显示游戏界面" and retries
      ui_hidden=true;restored=false
      say("warning","截图后游戏界面没有恢复，请点「显示游戏界面」",tostring(why))
    end
  end
  if done.markers then pcall(done.markers.SetSuspended,false)end
  if done.panel_was then panel.SetVisible(true)end
  return restored
end
local function advance_shot()
  shot.frames=shot.frames-1
  if shot.frames>0 then return end
  if shot.phase=="settle" then
    local ok,err=pcall(port().Capture,shot.path,shot.scale)
    if not ok then
      say("warning","截图失败",tostring(err))
      restore_after_shot()
      return
    end
    shot.phase="hold";shot.frames=HOLD*shot.scale
  else
    local name=shot.name
    if restore_after_shot()then say("info","截图已保存："..name)end
  end
end
local function tick()
  -- this tick does not run every frame, so the rate comes from the engine's frame counter
  local ok,frames=pcall(port().Frames)
  if ok and type(frames)=="number" then
    local time=clock.Monotonic()
    if not fps.since then fps.since=time;fps.first=frames
    elseif time-fps.since>=0.5 then
      fps.value=(frames-fps.first)/(time-fps.since)
      fps.since=time;fps.first=frames
    end
  end
  if shot then advance_shot()end
end

function M.GetStatus()
  return {fps=fps.value,game_ui_hidden=ui_hidden,shooting=shot~=nil,folder=storage.Path(FOLDER),
    last_message=last_message}
end
require("ext.ui.feature_menu").RegisterPage("toolkit",{
  Describe=function()
    local status=M.GetStatus()
    local lines={status.fps and string.format("帧率：%d",math.floor(status.fps+0.5))or "帧率：测量中",
      "游戏界面："..(status.game_ui_hidden and "已隐藏（再点一次恢复；卸载本模块时也会恢复）" or "显示中"),
      "截图保存在："..status.folder,
      "截图时本菜单和场景标记会自动隐藏；干净截图还会隐藏游戏界面"}
    if status.last_message then lines[#lines+1]="最近："..status.last_message end
    return {status=lines,items={},actions={
      {id="shot",label="截图",enabled=not status.shooting,group="截图"},
      {id="clean",label="干净截图",enabled=not status.shooting,group="截图"},
      {id="clean2",label="干净截图 2 倍",enabled=not status.shooting,group="截图"},
      {id="ui",label=status.game_ui_hidden and "显示游戏界面" or "隐藏游戏界面",group="画面",active=status.game_ui_hidden},
    }}
  end,
  Invoke=function(action)
    if action=="shot" then return M.Shoot({})end
    if action=="clean" then return M.Shoot({clean=true})end
    if action=="clean2" then return M.Shoot({clean=true,scale=2})end
    if action=="ui" then return M.SetGameUiHidden(not ui_hidden)end
    return false,"未知操作："..tostring(action)
  end,
},MODULE)

listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop toolkit listener",MODULE)
end)
lifecycle.AddCleanup(function()
  if shot then restore_after_shot()end
  if ui_hidden then
    local ok,why=set_game_ui(true)
    if not ok then return false,{cleanup_pending=true,waiting_reason="游戏界面还没有恢复："..tostring(why)}end
    ui_hidden=false
  end
  return true
end,"restore the game interface",MODULE)
return M
