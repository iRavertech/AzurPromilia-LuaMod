-- Stage: performs one routine. It brings the cast on (ext.dances.actors), starts one
-- dance session per dancer as a synchronised group (ext.dances.registry) and takes
-- everybody off again when the dance ends or is stopped.
--
--   idle -> gathering (actors loading) -> performing -> clearing (sessions stopped,
--   actors released) -> idle
--
-- Like a single dance, a performance is only over when the game is back as it was: the
-- clearing phase is retried until every session and every actor confirms, and it blocks
-- unload until then.
local choreography=require("ext.dances.choreography")
local actors=require("ext.dances.actors")
local registry=require("ext.dances.registry")
local backend=require("ext.dances.backend")
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local clock=require("ext.services.clock")
local logs=require("ext.services.logs")
local M={}
local MODULE="ext.dances.stage"
local GATHER_TIMEOUT=30
local RETRY=0.1
-- While the player's own slot is danced by a stand-in the real character is hidden, so
-- walking away ends the performance instead of leaving an invisible character around.
local LEAVE_DISTANCE=2
local LEAVE_CHECK=0.5
local performance
local serial=0
local last_message
local enabled=true

local function say(level,text,details)
  last_message=text
  pcall(logs.Append,level,MODULE,"stage",text,details)
end
-- Number of parts of a dance (1 for a solo dance).
function M.Parts(entry_key)
  local entry=entry_key and registry.GetEntry(entry_key)
  local parts=entry and type(entry.declaration)=="table" and entry.declaration.parts
  return type(parts)=="table" and #parts>0 and #parts or 1
end
-- Display names of the parts of a dance: { "位置 1", ... }.
function M.PartNames(entry_key)
  local entry=entry_key and registry.GetEntry(entry_key)
  local parts=entry and type(entry.declaration)=="table" and entry.declaration.parts
  local names={}
  for index=1,M.Parts(entry_key)do
    local part=type(parts)=="table" and parts[index]
    names[index]=type(part)=="table" and type(part.name)=="string" and part.name or("分段 "..index)
  end
  return names
end
-- nil when the routine can be performed right now, otherwise why not.
function M.Problem(routine)
  if type(routine)~="table" then return "编舞不存在" end
  local problem=choreography.Problem(routine)
  if problem then return problem end
  if not registry.GetEntry(routine.entry)then return "这支舞蹈现在不可用（舞蹈包未加载）" end
  problem=choreography.Problem(routine,M.Parts(routine.entry))
  if problem then return problem end
  local ready,reason=backend.Available()
  if not ready then return reason end
  ready,reason=actors.Available()
  if not ready then return reason end
  return nil
end

-- ---------------------------------------------------------------- clearing
local function begin_clearing(reason,text)
  if not performance or performance.phase=="clearing" then return end
  performance.phase="clearing";performance.reason=reason;performance.next_try=0
  say(reason=="failed" and "warning" or "info",text or(reason=="finished" and "演出结束" or "演出已停止"))
end
-- true when nothing of the performance is left.
local function clear(time)
  performance.next_try=time+RETRY
  local pending
  for _,dancer in ipairs(performance.cast)do
    if dancer.started and not dancer.session_stopped then
      local done,why=registry.StopMember(dancer.member)
      if done then dancer.session_stopped=true else pending=why or "等待角色恢复" end
    end
  end
  if pending then performance.waiting=pending;return false,pending end
  for _,dancer in ipairs(performance.cast)do
    if dancer.handle~=nil and not dancer.released then
      local done,why=actors.Release(dancer.handle)
      if done then dancer.released=true else pending=why or "等待角色离场" end
    end
  end
  if pending then performance.waiting=pending;return false,pending end
  performance=nil
  return true
end

-- ---------------------------------------------------------------- play / stop
function M.Play(routine_id)
  if not enabled then return false,"舞蹈功能正在卸载" end
  if performance then return false,performance.phase=="clearing" and "上一场演出正在收场" or "演出正在进行" end
  local routine=choreography.Get(routine_id)
  local problem=M.Problem(routine)
  if problem then say("warning","演出未开始："..problem);return false,problem end
  -- the simple dance page may be driving the player's character
  local freed,busy=registry.StopMember("self")
  if not freed then return false,"当前舞蹈正在停止："..tostring(busy)end
  local anchor,why=actors.Anchor()
  if not anchor then say("warning","演出未开始："..tostring(why));return false,why end
  -- with the venue finder loaded, a chosen stage is honoured and everybody stands on the ground
  local venue=package.loaded["ext.dances.venue"]
  local placed,placements,venue_name
  if venue then placed,placements,venue_name=pcall(venue.Placements,routine,anchor)
  else placed,placements=pcall(choreography.Place,routine,anchor)end
  if not placed then say("warning","演出未开始：站位计算失败",placements);return false,"站位计算失败" end
  serial=serial+1
  local show={id=serial,group="stage-"..serial,routine=routine,entry=routine.entry,phase="gathering",
    started_at=clock.Monotonic(),cast={},anchor=anchor,next_leave_check=0}
  for _,placement in ipairs(placements)do
    if placement.actor==choreography.PLAYER then show.has_player=true end
  end
  for index,placement in ipairs(placements)do
    local handle,reason=actors.Acquire(placement.actor,placement)
    show.cast[index]={index=index,actor=placement.actor,actor_name=placement.actor_name,placement=placement,
      handle=handle,member="stage:"..index}
    if handle==nil then
      performance=show
      begin_clearing("failed",string.format("第 %d 位未能上场：%s",index,tostring(reason)))
      clear(clock.Monotonic())
      return false,last_message
    end
  end
  performance=show
  say("info",string.format("演出准备中：%s（%d 位）%s",routine.name,#show.cast,
    venue_name and("，在 "..venue_name)or""))
  return true
end
function M.Stop()
  if not performance then return true end
  begin_clearing("stopped")
  return clear(clock.Monotonic())
end
-- For a button: a stop that is still being confirmed is a success, not an error.
function M.Toggle(routine_id)
  if not performance then return M.Play(routine_id)end
  if M.Stop()then return true end
  return true,"正在收场："..tostring(performance and performance.waiting or "")
end
function M.SetPaused(paused)
  if not performance or performance.phase~="performing" then return false,"没有正在进行的演出" end
  for _,dancer in ipairs(performance.cast)do registry.SetPaused(dancer.member,paused)end
  performance.paused=paused==true
  return true
end
function M.SeekNormalized(value)
  if not performance or performance.phase~="performing" then return false,"没有正在进行的演出" end
  for _,dancer in ipairs(performance.cast)do registry.SeekNormalized(dancer.member,value)end
  return true
end

-- ---------------------------------------------------------------- tick
local function start_sessions(show)
  for _,dancer in ipairs(show.cast)do
    local placement=dancer.placement
    local ok,why=registry.Play(show.entry,dancer.member,{group=show.group,delay=placement.delay,
      part=placement.part,actor=dancer.handle,placement=placement})
    if not ok then
      begin_clearing("failed",string.format("第 %d 位未能开始：%s",dancer.index,tostring(why)))
      return false
    end
    dancer.started=true
  end
  show.phase="performing"
  say("info","演出开始："..show.routine.name)
  return true
end
local function tick()
  local show=performance
  if not show then return end
  local time=clock.Monotonic()
  if show.phase=="gathering" then
    local waiting=false
    for _,dancer in ipairs(show.cast)do
      if not dancer.ready then
        local ready,reason=actors.Ready(dancer.handle)
        if ready==true then dancer.ready=true
        elseif ready==false then
          begin_clearing("failed",string.format("第 %d 位未能上场：%s",dancer.index,tostring(reason or "未知原因")))
          return
        else waiting=true end
      end
    end
    if not waiting then start_sessions(show)
    elseif time-show.started_at>GATHER_TIMEOUT then begin_clearing("failed","演出未开始：角色加载超时")end
  elseif show.phase=="performing" then
    if show.has_player and time>=show.next_leave_check then
      show.next_leave_check=time+LEAVE_CHECK
      local here=actors.Anchor()
      if here and math.sqrt((here.x-show.anchor.x)^2+(here.z-show.anchor.z)^2)>LEAVE_DISTANCE then
        begin_clearing("stopped","你离开了舞台，演出结束")
        return
      end
    end
    for _,dancer in ipairs(show.cast)do
      if registry.MemberState(dancer.member)~="idle" then return end
    end
    for _,dancer in ipairs(show.cast)do dancer.session_stopped=true end
    begin_clearing("finished")
  elseif show.phase=="clearing" then
    if time>=(show.next_try or 0)then clear(time)end
  end
end

function M.GetStatus()
  local show=performance
  if not show then return {phase="idle",last_message=last_message}end
  local cast={}
  for index,dancer in ipairs(show.cast)do
    cast[index]={index=dancer.index,actor=dancer.actor,actor_name=dancer.actor_name,
      state=dancer.started and registry.MemberState(dancer.member)or(dancer.ready and "ready" or "loading")}
  end
  local first=show.cast[1]
  return {phase=show.phase,routine=show.routine.id,routine_name=show.routine.name,paused=show.paused==true,
    reason=show.reason,waiting=show.waiting,cast=cast,last_message=last_message,
    playback=first and first.started and registry.GetPlayback(first.member)or nil}
end
function M.Active()return performance~=nil end
function M.ActiveRoutine()return performance and performance.routine.id or nil end

listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop dance stage listener",MODULE)
end)
-- Registered last, so it runs first: the cast leaves before the listener goes.
lifecycle.AddCleanup(function()
  enabled=false
  local done,why=M.Stop()
  if not done then return false,{cleanup_pending=true,waiting_reason="演出仍在收场："..tostring(why)}end
  return true
end,"clear dance stage",MODULE)
return M
