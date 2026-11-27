-- Same-root service replacement. This never changes the Lua root.
local M={}
local PREFIX="ext.services."
local function status(phase,err)
  local host=package.loaded["ext.services.host"]
  local count=0;if host and host.ListenerCount then local ok,value=pcall(host.ListenerCount);if ok then count=value end end
  rawset(_G,"__EXT_SERVICE_RELOAD_STATUS",{phase=phase,error=err and tostring(err)or nil,
    generation=tonumber(rawget(_G,"__EXT_SERVICE_RELOAD_GENERATION"))or 0,listener_count=count,
    lua_root=rawget(_G,"__EXT_LUA_ROOT")})
end
function M.Status()
  local value=rawget(_G,"__EXT_SERVICE_RELOAD_STATUS")or{phase="idle",generation=0,listener_count=0}
  local result={};for key,item in pairs(value)do result[key]=item end;return result
end
-- A running probe never blocks a reload: probe.BeforeReload cancels it with a
-- "cancelled" receipt. Only results still waiting to be written hold the reload back.
local function probe_idle(probe)
  if not probe or not probe.Status then return end
  local current=probe.Status()
  assert((tonumber(current.pending_results)or 0)==0,"探针结果尚未保存，请稍后再重载")
  assert(current.state~="saving_results","探针正在保存结果，请稍后再重载")
end
function M.Preflight()
  local ok,err=xpcall(function()
    probe_idle(package.loaded["ext.services.probe"])
    local selection=package.loaded["ext.activation.selection"]
    assert(not selection or not selection.Pending or not selection.Pending(),"Lua 勾选仍在等待应用")
  end,debug.traceback)
  return ok,err
end
local function snapshot()
  local cache={}
  for name,value in pairs(package.loaded)do
    if type(name)=="string" and name:sub(1,#PREFIX)==PREFIX then cache[name]=value end
  end
  return cache
end
local function clear()
  local names={}
  for name in pairs(package.loaded)do
    if type(name)=="string" and name:sub(1,#PREFIX)==PREFIX then names[#names+1]=name end
  end
  for _,name in ipairs(names)do package.loaded[name]=nil end
end
local function stop(cache)
  local host=cache["ext.services.host"]
  if host then
    assert(type(host.Stop)=="function","后台服务缺少停止接口")
    local stopped,err=host.Stop();assert(stopped~=false,err or "后台服务停止失败")
    assert(host.ListenerCount()==0,"后台服务监听器尚未清理")
  end
  probe_idle(cache["ext.services.probe"])
  local logs=cache["ext.services.logs"]
  if logs and logs.Flush then local flushed,err=logs.Flush();assert(flushed~=false,err or "日志尚未保存")end
end
local function start(host)
  local started,err=host.Start()
  assert(started==true,err or "后台服务启动失败")
  assert(host.ListenerCount()==1,"后台服务监听器数量不正确")
  if host.LastStatus then
    local current=host.LastStatus();assert(current.phase=="ready",current.error or "后台服务未就绪")
  end
end
function M.Replace()
  local idle,idle_error=M.Preflight()
  if not idle then status("blocked",idle_error);return false,idle_error,false end
  local old=snapshot()
  status("stopping")
  local stopped,stop_error=xpcall(function()stop(old)end,debug.traceback)
  if not stopped then status("cleanup_failed",stop_error);return false,stop_error,false end
  clear()
  rawset(_G,"__EXT_SERVICE_RELOAD_GENERATION",(tonumber(rawget(_G,"__EXT_SERVICE_RELOAD_GENERATION"))or 0)+1)
  local loaded,load_error=xpcall(function()start(require("ext.services.host"))end,debug.traceback)
  if loaded then status("ready");return true end
  -- A failed start can have partially registered a listener.
  -- Never restart the old host unless every new service is confirmed stopped.
  local cleaned,cleanup_error=xpcall(function()stop(snapshot())end,debug.traceback)
  if not cleaned then
    local err=tostring(load_error).."\n"..tostring(cleanup_error)
    status("new_cleanup_failed",err);return false,err,false
  end
  clear()
  for name,value in pairs(old)do package.loaded[name]=value end
  rawset(_G,"__EXT_SERVICE_RELOAD_GENERATION",(tonumber(rawget(_G,"__EXT_SERVICE_RELOAD_GENERATION"))or 0)+1)
  local old_host=old["ext.services.host"]
  local restored,restore_error=xpcall(function()if old_host then start(old_host)end end,debug.traceback)
  if not restored then
    local err=tostring(load_error).."\n旧服务恢复失败："..tostring(restore_error)
    status("restore_failed",err);return false,err,false
  end
  if not old_host then status("restored_without_host",load_error);return false,load_error,false end
  status("restored",load_error)
  return false,tostring(load_error).."\n旧后台服务已恢复",true
end
return M
