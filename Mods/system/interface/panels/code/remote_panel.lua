-- Bridge between the feature menu and the external panel window (LuaMod\panel).
-- The client has no socket library and plain Lua cannot draw, so the two sides talk
-- through two small files in data/system/interface/panel:
--   state.json    written here: menu snapshot, panel visibility, heartbeat, last result
--   command.json  written by the panel: one click; consumed (deleted) here
-- The show/hide key is read here, inside the game, so it never grabs a key globally.
local menu=require("ext.ui.feature_menu")
local keyboard=require("ext.utils.keyboard")
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local clock=require("ext.services.clock")
local logs=require("ext.services.logs")
local storage=require("ext.services.storage")
local json=require("ext.utils.json")
local config=require("config.default.panel")
local M={}
local MODULE="ext.ui.remote_panel"
local STATE="runtime/panel/state.json"
local COMMAND="runtime/panel/command.json"
local COMMAND_INTERVAL=tonumber(config.command_interval)or 0.1
local PUBLISH_INTERVAL=tonumber(config.publish_interval)or 0.5
local HEARTBEAT_INTERVAL=tonumber(config.heartbeat_interval)or 1
local COMMAND_MAX_AGE=tonumber(config.command_max_age)or 10
-- Survives same-root reloads so the panel keeps its visibility and still sees the
-- result of the click that caused the reload.
local session=rawget(_G,"__EXT_PANEL_SESSION")
if type(session)~="table" then
  session={visible=false,sequence=0}
  rawset(_G,"__EXT_PANEL_SESSION",session)
end
local last_signature,last_written=nil,-math.huge
local next_command,next_publish=0,0
local write_warned=false
local ATTENDED_SECONDS=30
local last_command_at=-math.huge

local function arrays(snapshot)
  json.array(snapshot.categories)
  for _,category in ipairs(snapshot.categories)do
    json.array(category.pages)
    for _,page in ipairs(category.pages)do
      json.array(page.status);json.array(page.actions);json.array(page.items)
    end
  end
  return snapshot
end
local function document()
  local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
  local health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
  -- The external panel needs every page, also while it is hidden. A page can tell this
  -- periodic publish from somebody looking at it through feature_menu.Background().
  local attended=session.visible==true or clock.Monotonic()-last_command_at<ATTENDED_SECONDS
  local snapshot=arrays(menu.Snapshot({background=not attended}))
  return {schema_version=1,visible=session.visible==true,toggle_key=config.toggle_key,
    bootstrap={version=bootstrap and bootstrap.version,generation=bootstrap and bootstrap.generation,
      phase=bootstrap and bootstrap.phase},
    health=type(health)=="table" and health.state or nil,
    categories=snapshot.categories,last_command=session.last_command}
end
local function publish(time,force)
  next_publish=time+PUBLISH_INTERVAL
  local built,value=xpcall(document,debug.traceback)
  if not built then
    pcall(logs.Append,"warning",MODULE,"publish","面板状态生成失败",tostring(value))
    return false
  end
  local signature=json.encode(value)
  if not force and signature==last_signature and time-last_written<HEARTBEAT_INTERVAL then return true end
  session.sequence=session.sequence+1
  value.sequence=session.sequence;value.heartbeat=clock.Now()
  local ok,err=storage.WriteJson(storage.Path(STATE),value)
  if ok~=true then
    if not write_warned then
      write_warned=true
      pcall(logs.Append,"warning",MODULE,"publish","面板状态未能写入",tostring(err))
    end
    return false
  end
  last_signature=signature;last_written=time
  return true
end
function M.SetVisible(visible)
  visible=visible==true
  if session.visible==visible then return true end
  session.visible=visible
  publish(clock.Monotonic(),true)
  return true
end
function M.IsVisible()return session.visible==true end

local function execute(command)
  if type(command)~="table" or (type(command.id)~="string" and type(command.id)~="number")
    or type(command.page)~="string" or type(command.action)~="string"
    or (command.argument~=nil and type(command.argument)~="string")then
    return nil
  end
  if session.last_command and session.last_command.id==command.id then return nil end
  local result={id=command.id,page=command.page,action=command.action,at=clock.Now()}
  local age=type(command.issued_at)=="number" and clock.Now()-command.issued_at or math.huge
  if age>COMMAND_MAX_AGE or age<-COMMAND_MAX_AGE then
    result.ok=false;result.message="指令已过期，请重新点击"
  elseif command.page=="__panel" then
    if command.action=="show" then session.visible=true;result.ok=true
    elseif command.action=="hide" then session.visible=false;result.ok=true
    else result.ok=false;result.message="未知面板指令" end
  else
    local ok,message=menu.Invoke(command.page,command.action,command.argument)
    result.ok=ok==true;result.message=message
  end
  return result
end
local function poll_command(time)
  next_command=time+COMMAND_INTERVAL
  local path=storage.Path(COMMAND)
  local raw=storage.Read(path,65536)
  if not raw then return end
  -- Consume first: a command that cannot be parsed or executed must not come back.
  storage.Remove(path)
  local decoded,command=pcall(json.decode,raw)
  if not decoded then
    pcall(logs.Append,"warning",MODULE,"command","面板指令无法解析",tostring(command))
    return
  end
  last_command_at=time
  local executed,result=xpcall(execute,debug.traceback,command)
  if not executed then
    pcall(logs.Append,"error",MODULE,"command","面板指令执行异常",tostring(result))
    result={id=type(command)=="table" and command.id or nil,ok=false,message="指令执行异常，请查看日志",at=clock.Now()}
  end
  if result then
    session.last_command=result
    publish(time,true)
  end
end
-- The tick does not run on every rendered frame, so the key is watched as an edge of
-- its held state (a plain GetKeyDown lost most presses and the menu seemed slow).
local pressed=keyboard.Edge()
local function poll_key()
  local name=config.toggle_key
  if type(name)~="string" or not keyboard.Available()then return end
  local code=keyboard.KeyCode[name]
  if code~=nil and pressed(code)then M.SetVisible(not session.visible)end
end
-- Keeping the framework's tick alive.
-- The loader runs the tick only when the game calls into this Lua state, and the game does
-- not always: twice on 2026-11-27 the tick stopped for minutes while the game ran on (";"
-- did nothing, the probe service went quiet). Both times it stopped right after the last
-- per-frame callback (a dance) went away; while Unity calls a Lua function of ours on every
-- frame, this state is entered every frame and the loader's tick goes on.
-- So a do-nothing listener stays on Unity's per-frame callback (ext.utils.render_beat), and
-- if the loader has still not ticked for STALL seconds, the callback runs the tick itself
-- (at most every DRIVE_EVERY seconds) until the loader is back. Driving it needs the
-- bootstrap's re-entrancy guard (ext_preload.lua, tick_guard), loaded at game start.
local render_beat=require("ext.utils.render_beat")
local KEEPALIVE=MODULE..".keepalive"
-- stalled = no loader tick for STALL seconds AND for STALL_FRAMES rendered frames in a row
local STALL,STALL_FRAMES,DRIVE_EVERY=0.5,20,1/30
local alive=rawget(_G,"__EXT_TICK_KEEPALIVE")
if type(alive)~="table" then
  alive={last_loader=clock.Monotonic(),last_driven=0,driven=0,stalls=0,stalled=false,frames=0}
  rawset(_G,"__EXT_TICK_KEEPALIVE",alive)
end
local driving=false
local function keepalive()
  local now=clock.Monotonic()
  alive.frames=(alive.frames or 0)+1
  if now-alive.last_loader<STALL or alive.frames<STALL_FRAMES then
    if alive.stalled then
      alive.stalled=false
      pcall(logs.Append,"info",MODULE,"tick",string.format("加载器的 tick 恢复了（期间由每帧回调代跑 %d 次）",alive.driven))
    end
    return
  end
  if now-alive.last_driven<DRIVE_EVERY then return end
  local boot=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
  local tick_fn=rawget(_G,"LUAMOD_TICK")
  if type(boot)~="table" or boot.tick_guard~=true or type(tick_fn)~="function" then return end
  if not alive.stalled then
    alive.stalled=true;alive.stalls=alive.stalls+1
    pcall(logs.Append,"info",MODULE,"tick","加载器的 tick 停了，改由每帧回调代跑")
  end
  alive.last_driven=now;alive.driven=alive.driven+1
  driving=true
  pcall(tick_fn)
  driving=false
end
function M.TickStatus()
  return {per_frame=render_beat.Running(),stalled=alive.stalled,stalls=alive.stalls,driven=alive.driven}
end
local function tick()
  local time=clock.Monotonic()
  if not driving then alive.last_loader=time;alive.frames=0 end
  poll_key()
  if time>=next_command then poll_command(time)end
  if time>=next_publish then publish(time,false)end
end

listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop panel bridge listener",MODULE)
end)
render_beat.Add(KEEPALIVE,keepalive)
lifecycle.AddCleanup(function()return render_beat.Remove(KEEPALIVE)end,"stop keeping the tick alive",MODULE)
return M
