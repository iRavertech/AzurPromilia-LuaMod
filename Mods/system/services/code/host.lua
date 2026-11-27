-- The single background service host: owns one UpdateBeat listener that drains the log
-- queue, drives the probe service and applies queued selection changes.
local M={}
local logs,storage,probe
local listener,beat
local tick_active=false
local cleanup_pending=false
local starting=false
local state={phase="loaded",stage="module",attempt=0,events={}}
-- A bounded diagnostic that still works when the logger fails.
local function diagnostic(stage,err)
  state.stage=stage;state.error=err and tostring(err):sub(1,1800)or nil
  state.events[#state.events+1]={stage=stage,error=state.error and state.error:sub(1,160)or nil}
  if #state.events>8 then table.remove(state.events,1)end
  pcall(function()
    local paths=require("ext.utils.paths")
    local file=paths.Open(paths.Runtime("services_startup.json"),"wb")
    if not file then return end
    file:write(require("ext.utils.json").encode({schema_version=1,phase=state.phase,stage=stage,
      attempt=state.attempt,listener_count=listener and 1 or 0,lua_root=rawget(_G,"__EXT_LUA_ROOT"),
      error=state.error,events=state.events}),"\n")
    file:close()
  end)
end
local function now()
  return require("ext.services.clock").Monotonic()
end
function M.Start()
  if cleanup_pending then return false,"service cleanup is unresolved; retry Stop first"end
  if listener then return false,state.phase=="ready" and "already started" or "listener cleanup is unresolved" end
  if starting then return false,"service startup is active"end
  starting=true;state.attempt=state.attempt+1;state.phase="starting";diagnostic("begin")
  local ok,err=xpcall(function()
    diagnostic("dependencies")
    storage=require("ext.services.storage")
    logs=require("ext.services.logs")
    diagnostic("log_directory")
    local pruned,prune_error=logs.Prune();assert(pruned==true,prune_error or "log directory unavailable")
    diagnostic("first_log")
    local written,write_error=logs.Append("info","host","start","日志服务已启动")
    assert(written==true,write_error or "initial log write failed")
    diagnostic("probe_start")
    probe=require("ext.services.probe")
    -- The probe queue is a diagnostic aid: without its directories the host still runs.
    local probing,probe_error=probe.Start()
    if probing~=true then logs.Append("warning","host","probe","探针服务未启动",tostring(probe_error))end
    diagnostic("listener")
    beat=assert(require("ext.utils.beat").Update,"UpdateBeat unavailable")
    local pending=beat:CreateListener(function()
      if not tick_active then return end
      local tick_ok,tick_error=xpcall(function()
        local at=now()
        logs.Tick(at);probe.Tick(at)
        if not probe.Busy()then require("ext.activation.selection").ApplyQueued()end
      end,debug.traceback)
      if not tick_ok then
        pcall(logs.Append,"error","host","tick","后台服务异常",tick_error)
        state.phase="tick_failed";diagnostic("tick",tick_error)
      end
    end,nil)
    listener=assert(pending,"service listener was not created")
    assert(beat:AddListener(pending)~=false,"service listener registration rejected")
  end,debug.traceback)
  starting=false
  if not ok then
    local failed_stage=state.stage
    local cleaned,cleanup_error=M.Stop()
    if not cleaned then diagnostic("startup_cleanup",tostring(err).."\n"..tostring(cleanup_error));return false,state.error end
    state.phase="failed";diagnostic(failed_stage,err)
    return false,err
  end
  tick_active=true;state.phase="ready";diagnostic("ready")
  return true
end
function M.BeforeReload()if probe then probe.BeforeReload()end end
function M.Stop()
  tick_active=false;cleanup_pending=true
  local ok,err=xpcall(function()
    -- Keep the listener owner until pending logs are committed as well.
    if logs then
      diagnostic("stop_flush")
      local flushed,why=logs.Flush();assert(flushed==true,why or "pending logs not flushed")
    end
    if probe then
      diagnostic("stop_probe")
      -- CancelActive returns false without an error when there is no active job.
      if probe.Status().state=="running" then
        local cancelled,why=probe.CancelActive("后台服务停止")
        assert(cancelled==true,why or "probe cancellation not confirmed")
      end
      assert(not probe.Busy(),"probe has pending work or results")
    end
    if listener then
      diagnostic("stop_listener")
      local removed=beat:RemoveListener(listener)
      assert(removed~=false,"service listener removal rejected")
      listener=nil
    end
  end,debug.traceback)
  if not ok then state.phase="cleanup_failed";diagnostic("stop_failed",err);return false,err end
  cleanup_pending=false
  state.phase="stopped";diagnostic("stop")
  return true
end
function M.ListenerCount() return listener and 1 or 0 end
function M.LastStatus()return {phase=state.phase,stage=state.stage,error=state.error,attempt=state.attempt,
  cleanup_pending=cleanup_pending,tick_active=tick_active}end
diagnostic("module")
return M
