-- Dance registry: the playable entries (one per declared action of every song package)
-- and the running sessions (one per member). It owns the session state machine
--   loading -> playing (<-> paused) -> stopping -> gone
-- and never touches the game itself; that is the backend's job.
--
-- A stop is only complete when the backend confirms the character is restored. Until
-- then the session stays in "stopping", is retried, and blocks unload (the lifecycle
-- reports it as a pending cleanup).
local backend=require("ext.dances.backend")
local packages=require("ext.dances.packages")
local clocks=require("ext.dances.playback_clock")
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local clock=require("ext.services.clock")
local logs=require("ext.services.logs")
local config=require("config.default.local_dances")
local M={}
local MODULE="ext.dances.registry"
local LOAD_TIMEOUT=tonumber(config.load_timeout)or 15
local STOP_RETRY=tonumber(config.stop_retry_interval)or 0.1
local state={entries={},sessions={},errors={},generation=0,revision=-1}
local stop_listeners={}
local enabled,panel_open=true,false

local function now()return clock.Monotonic()end
local function count(values)local n=0;for _ in pairs(values)do n=n+1 end;return n end
local function record(text,details)
  state.errors[#state.errors+1]={time=clock.Format(),text=tostring(text)}
  if #state.errors>32 then table.remove(state.errors,1)end
  pcall(logs.Append,"warning",MODULE,"playback",tostring(text),details)
end
local function sessions()
  local list={}
  for _,session in pairs(state.sessions)do list[#list+1]=session end
  table.sort(list,function(a,b)return a.member<b.member end)
  return list
end
local function call_controller(session,name,...)
  local controller=session.controller
  if type(controller)~="table" or type(controller[name])~="function" then return end
  local ok,err=xpcall(controller[name],debug.traceback,session.view,...)
  if not ok then record("舞蹈控制器 "..name.." 失败："..session.entry.key,err)end
end
local function sample(session,time)
  return session.clock and session.clock:Sample(time)or 0
end
local function member_state(session)
  if not session then return "idle" end
  if session.stopping then return "stopping" end
  if session.status=="loading" then return "loading" end
  return session.paused and "paused" or "playing"
end
local function playback(session,time)
  local seconds=sample(session,time)
  return {key=session.entry.key,name=session.entry.name,member=session.member,state=member_state(session),
    paused=session.paused,time=seconds,duration=session.entry.duration,loop=session.entry.loop,
    normalized=seconds/session.entry.duration,error=session.error,stop_error=session.stop_error,
    stop_reason=session.stop_reason}
end

-- ---------------------------------------------------------------- stop
local function notify_stopped(session)
  for owner,callback in pairs(stop_listeners)do
    local ok,err=xpcall(callback,debug.traceback,session.member,session.entry.key,session.stop_reason)
    if not ok then record("舞蹈停止回调失败："..tostring(owner),err)end
  end
end
-- true when the character is restored and the session is gone; false while pending.
local function stop_session(session,reason)
  local time=now()
  if not session.stopping then
    session.stopping=true;session.stop_reason=reason;session.next_stop=time
    call_controller(session,"OnStop",reason)
  end
  session.next_stop=time+STOP_RETRY
  local ok,done,why=pcall(backend.End,session.handle)
  if not ok then session.stop_error=tostring(done);return false,session.stop_error end
  if done==false then session.stop_error=tostring(why or "等待角色恢复");return false,session.stop_error end
  session.stop_error=nil
  if state.sessions[session.member]==session then state.sessions[session.member]=nil end
  notify_stopped(session)
  return true
end
function M.StopMember(member)
  local session=state.sessions[member or "self"]
  if not session then return true end
  return stop_session(session,session.stop_reason or "stopped")
end
function M.StopSelected()return M.StopMember("self")end
function M.StopAll()
  local pending
  for _,session in ipairs(sessions())do
    local done,why=stop_session(session,session.stop_reason or "stopped")
    if not done then pending=why or "等待角色恢复" end
  end
  if pending then return false,pending end
  return true
end
function M.AddStopListener(owner,callback)
  assert(owner~=nil and type(callback)=="function","停止回调需要所有者和函数")
  stop_listeners[owner]=callback
end
function M.RemoveStopListener(owner)stop_listeners[owner]=nil end

-- ---------------------------------------------------------------- entries
function M.Discover()
  local ok,why=packages.Refresh()
  if not ok then record("舞蹈包刷新失败",why)end
  local seen={}
  for _,song in ipairs(packages.List())do
    for index,action in ipairs(song.actions)do
      local key=song.id..":"..action.id
      seen[key]=true
      local entry=state.entries[key]or{key=key}
      entry.song=song.id;entry.song_name=song.name;entry.action=action.id;entry.name=action.name
      entry.duration=action.duration;entry.loop=action.loop==true;entry.loop_start=action.loop_start
      entry.order=(song.order or 100)*100+index;entry.declaration=action
      state.entries[key]=entry
    end
  end
  for key in pairs(state.entries)do if not seen[key]then state.entries[key]=nil end end
  state.revision=packages.Revision();state.generation=state.generation+1
  return true
end
local function ensure()
  if state.revision~=packages.Revision()then M.Discover()end
end
function M.List()
  ensure()
  local rows={}
  for _,entry in pairs(state.entries)do
    rows[#rows+1]={key=entry.key,song=entry.song,song_name=entry.song_name,action=entry.action,name=entry.name,
      duration=entry.duration,loop=entry.loop,order=entry.order}
  end
  table.sort(rows,function(a,b)return a.order==b.order and a.key<b.key or a.order<b.order end)
  return rows
end
function M.GetEntry(key)ensure();return state.entries[key]end
-- Called by ext.dances.packages before a package's modules are unloaded.
function M.DetachPackage(song)
  for _,session in ipairs(sessions())do
    if session.entry.song==song.id then
      local done,why=stop_session(session,"package_removed")
      if not done then return false,"舞蹈仍在停止："..tostring(why)end
    end
  end
  for key,entry in pairs(state.entries)do if entry.song==song.id then state.entries[key]=nil end end
  state.generation=state.generation+1
  return true
end

-- ---------------------------------------------------------------- play
function M.Play(key,member,options)
  member=member or "self"
  assert(type(member)=="string" and member~="","舞蹈成员标识无效")
  if not enabled then return false,"舞蹈功能正在卸载" end
  ensure()
  local entry=state.entries[key]
  if not entry then return false,"舞蹈不存在："..tostring(key)end
  local ready,reason=backend.Available()
  if not ready then return false,reason end
  local existing=state.sessions[member]
  if existing then
    local done,why=stop_session(existing,existing.stop_reason or "replaced")
    if not done then return false,"上一段舞蹈正在停止："..tostring(why)end
  end
  local controller
  local song=packages.Get(entry.song)
  if song and song.controller then
    local loaded,value=pcall(packages.Require,song.controller)
    if not loaded then return false,"舞蹈控制器加载失败："..tostring(value)end
    controller=value
  end
  local began,handle,why=pcall(backend.Begin,entry,member,options or {})
  if not began then record("舞蹈开始失败："..key,handle);return false,tostring(handle)end
  if handle==nil then return false,why or "舞蹈未能开始" end
  options=options or {}
  local delay=tonumber(options.delay)or 0
  local session={entry=entry,member=member,handle=handle,controller=controller,options=options,
    status="loading",started_at=now(),paused=false,
    group=type(options.group)=="string" and options.group or nil,
    delay=(delay==delay and delay>0)and math.min(delay,60)or 0}
  session.view={key=entry.key,member=member,entry=entry,options=session.options,handle=handle}
  state.sessions[member]=session
  call_controller(session,"OnStart")
  return true
end
function M.GetPlayback(member)
  local session=state.sessions[member or "self"]
  return session and playback(session,now())or nil
end
function M.MemberState(member)return member_state(state.sessions[member or "self"])end
function M.SetPaused(member,paused)
  local session=state.sessions[member or "self"]
  if not session or session.stopping or not session.clock then return false,"没有正在播放的舞蹈" end
  local time=now()
  session.clock:Set(session.clock:Sample(time),time,paused==true)
  session.paused=paused==true
  return true
end
function M.SeekNormalized(member,value)
  local session=state.sessions[member or "self"]
  if not session or session.stopping or not session.clock then return false,"没有正在播放的舞蹈" end
  if type(value)~="number" or value~=value then return false,"进度无效" end
  value=math.max(0,math.min(1,value))
  session.clock:Set(value*session.entry.duration,now(),session.paused)
  return true
end

-- ---------------------------------------------------------------- tick
-- Sessions started with the same options.group begin together: each one is held on its
-- first frame until every member of the group has finished loading, then all clocks start
-- on the same tick (a member's options.delay shifts its own start, for canons).
local function group_ready(group)
  if group==nil then return true end
  for _,other in pairs(state.sessions)do
    if other.group==group and not other.stopping and not other.ready then return false end
  end
  return true
end
local function start_group(session,time)
  for _,other in pairs(state.sessions)do
    if (other==session or(session.group~=nil and other.group==session.group))
      and other.ready and not other.clock and not other.stopping then
      local entry=other.entry
      other.clock=clocks.New(entry.duration,time+other.delay,0,entry.loop,entry.loop_start)
      other.status="playing"
    end
  end
end
local function advance(session,time)
  local entry=session.entry
  local seconds=sample(session,time)
  local ok,status,reason=pcall(backend.Update,session.handle,seconds,session.paused)
  if not ok then status,reason="failed",tostring(status)end
  if status=="playing" then
    if not session.clock then
      session.ready=true
      if group_ready(session.group)then start_group(session,time)end
    end
    if not session.clock then return end
    call_controller(session,"Tick",seconds)
    if not entry.loop and not session.paused and session.clock:Sample(time)>=entry.duration then
      stop_session(session,"finished")
    end
  elseif status=="finished" then
    stop_session(session,"finished")
  elseif status=="loading" then
    if not session.clock and time-session.started_at>LOAD_TIMEOUT then
      session.error="舞蹈加载超时";record(session.error.."："..entry.key)
      stop_session(session,"failed")
    end
  else
    session.error=tostring(reason or("后端返回未知状态："..tostring(status)))
    record("舞蹈播放失败："..entry.key,session.error)
    stop_session(session,"failed")
  end
end
local function tick()
  if next(state.sessions)==nil then return end
  local time=now()
  for _,session in ipairs(sessions())do
    if session.stopping then
      if time>=(session.next_stop or 0)then stop_session(session,session.stop_reason)end
    else
      advance(session,time)
    end
  end
end

function M.GetStatus()
  ensure()
  local time=now()
  local playing={}
  local loading=0
  for _,session in ipairs(sessions())do
    playing[#playing+1]=playback(session,time)
    if session.status=="loading" and not session.stopping then loading=loading+1 end
  end
  local available,reason=backend.Available()
  return {enabled=enabled,panel_open=panel_open,backend_available=available,backend_reason=reason,
    entries=M.List(),active_sessions=count(state.sessions),pending=loading,
    generation=state.generation,errors=state.errors,playback=playing,package_errors=packages.Errors()}
end
function M.PanelOpen(open)panel_open=open==true end
function M.Shutdown()return M.StopAll()end

listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop dance registry listener",MODULE)
end)
-- Registered last, so it runs first: every session is asked to stop before the
-- listener goes. An unconfirmed stop keeps this cleanup pending and retryable.
lifecycle.AddCleanup(function()
  enabled=false
  local done,why=M.StopAll()
  if not done then return false,{cleanup_pending=true,waiting_reason="舞蹈仍在停止："..tostring(why)}end
  stop_listeners={}
  return true
end,"stop dance sessions",MODULE)
return M
