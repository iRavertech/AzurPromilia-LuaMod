-- Transactional same-root load of the selected modules:
-- validate -> preflight -> unload old -> refresh layout -> replace services -> load new
-- -> commit, with rollback to the previous selection (then to the core-only selection)
-- and a "degraded" state whenever a cleanup cannot be confirmed.
local Loader = {service_hot_reload_version=1}
local startup = {schema_version=1, phase="module_loaded", reload_count=0}
local function startup_status(phase, message)
  startup.phase=phase
  startup.error=message and tostring(message) or nil
  pcall(function()
    local paths=require("ext.utils.paths")
    startup.lua_root=paths.LuaRoot()
    local file=paths.Open(paths.Runtime("loader_startup.json"),"wb")
    if file then file:write(require("ext.utils.json").encode(startup));file:close() end
  end)
end
startup_status("module_loaded")
local function log(level, phase, message, details)
  -- Diagnostics cannot interrupt the rollback they describe.
  pcall(function()require("ext.services.logs").Append(level,"loader",phase,message,details)end)
end
local function clear_packages()
  local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
  local names = {}
  for name in pairs(package.loaded) do
    local owned=type(name)=="string" and (name:sub(1,4)=="ext." or name:sub(1,12)=="ext_private."
      or (bootstrap~=nil and type(bootstrap.owned_modules)=="table" and bootstrap.owned_modules[name]==true))
    if owned and name:sub(1,13)~="ext.services." then names[#names+1]=name end
  end
  for _, name in ipairs(names) do package.loaded[name]=nil end
end
local function unload()
  local lifecycle=package.loaded["ext.utils.lifecycle"]
  if not lifecycle then return 0 end
  local ok,count=xpcall(function()
    local before=lifecycle.GetReport().errorCount or 0
    local report=lifecycle.UnloadAll()
    if report.unload_complete==false or (report.pending_cleanup_count or 0)>0 then
      return math.max(1,(report.errorCount or 0)-before)
    end
    return math.max(0,(report.errorCount or 0)-before)
  end,debug.traceback)
  if not ok then return nil,count end
  return count
end
local function stopped_snapshot()
  return {schema_version=2,explicit={},manual={},effective={},order={},required_by={},options={}}
end
local function copy_snapshot(value)
  if type(value)~="table" then return value end
  local result={}
  for key,item in pairs(value)do result[key]=copy_snapshot(item)end
  return result
end
-- After a failed cleanup only the management entry of the menu may be rebuilt.
local function recovery_interface(health)
  local menu=package.loaded["ext.ui.feature_menu"]
  if type(menu)~="table" or type(menu.RecoverAfterCleanup)~="function" then
    health.interface_available=false;health.interface_error="功能菜单恢复接口不可用"
    return false
  end
  local ok,ready,why=pcall(menu.RecoverAfterCleanup)
  health.interface_available=ok and ready==true
  health.interface_error=not health.interface_available and tostring(ok and why or ready) or nil
  if not health.interface_available then
    log("warning","recovery_interface","功能菜单恢复入口创建失败",health.interface_error)
  end
  return health.interface_available
end
local function degraded(phase,message,previous,recovery)
  local health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
  -- Applied must stay empty while cleanup is unconfirmed. Keep reload intent
  -- separately, including options, until a real load commits or Lua is stopped.
  recovery=copy_snapshot(recovery or (health and health.recovery_snapshot) or previous)
  rawset(_G,"__EXT_LOADING_FILE_SELECTION",nil)
  rawset(_G,"__EXT_APPLIED_FILE_SELECTION",stopped_snapshot())
  rawset(_G,"__EXT_FILE_SELECTION_HEALTH",{state="degraded",phase=phase,message=tostring(message),
    previous_explicit=copy_snapshot(previous and previous.explicit or {}),recovery_snapshot=recovery})
  rawset(_G,"__EXT_LUA_MANAGER_MESSAGE","旧功能清理失败，请查看日志")
  log("error",phase,"旧功能清理失败，请查看日志",message)
  recovery_interface(rawget(_G,"__EXT_FILE_SELECTION_HEALTH"))
end
local function resolve(snapshot)
  local ok,value,err=xpcall(function()
    assert(type(snapshot)=="table","Lua 勾选配置必须是表")
    assert(type(snapshot.explicit)=="table","Lua 文件勾选列表必须是表")
    assert(snapshot.options==nil or type(snapshot.options)=="table","Lua 子开关配置必须是表")
    return require("ext.activation.selection").Resolve(snapshot.explicit,snapshot.options)
  end,debug.traceback)
  if not ok then return nil,value end
  return value,err
end
local function prepare_layout(snapshot)
  local paths=rawget(_G,"__EXT_LAYOUT")
  assert(type(paths)=="table"and type(paths.Initialize)=="function"and type(paths.LuaRoot)=="function",
    "当前布局服务不支持同根刷新")
  local root=assert(paths.LuaRoot(),"当前 Lua 根不可用")
  local selected=rawget(_G,"__EXT_LUA_ROOT")
  assert(not selected or selected==root,"Lua 根已变化，拒绝同根布局刷新")
  local file=assert(io.open(root.."/system/storage/layout.lua","rb"))
  local source=file:read("a");file:close()
  local definition=assert(load(source,"@same-root layout","t",{}))()
  assert(type(definition)=="table"and definition.schema_version==2,"Lua 布局格式不正确")
  for _,key in ipairs({"modules","files","aliases","prefixes","features"})do
    assert(type(definition[key])=="table","Lua 布局缺少字段："..key)
  end
  local retired=definition.retired_modules or {}
  assert(type(retired)=="table","Lua 布局退役记录格式不正确")
  for _,requested in ipairs(snapshot.order or {})do
    local name,seen=requested,{}
    while definition.aliases[name]do
      assert(not seen[name],"Lua 布局别名成环："..name)
      seen[name]=true;name=definition.aliases[name]
    end
    local entry=definition.modules[name]
    if not entry then
      -- The next catalog drops these old selections after lifecycle cleanup.
      assert(retired[name]==true,"新布局缺少模块："..name)
    else
      assert(type(entry)=="table"and type(entry[2])=="string","模块路径格式不正确："..name)
      assert(not entry[2]:find(":",1,true)and not entry[2]:find("..",1,true)
        and not entry[2]:match("^[/\\]"),"模块路径必须为相对路径："..name)
      if entry[1]=="production"then
        local input=assert(io.open(root.."/"..entry[2],"rb"),"新布局模块文件不存在："..name)
        input:close()
      end
    end
  end
  return function()
    assert(paths.LuaRoot()==root and (not selected or rawget(_G,"__EXT_LUA_ROOT")==selected),
      "清理期间 Lua 根已变化")
    -- The bootstrap searcher closes over this object. Reinitialize it in place;
    -- replacing only package.loaded would leave the searcher on its old index.
    paths.Initialize(root,definition)
  end
end
local function attempt(snapshot)
  local selection=require("ext.activation.selection")
  local resolved,err=selection.Resolve(snapshot.explicit,snapshot.options)
  if not resolved then return false,nil,err end
  rawset(_G,"__EXT_LOADING_FILE_SELECTION",resolved)
  rawset(_G,"__EXT_ACTIVE_PROFILE","files")
  local lifecycle=require("ext.utils.lifecycle")
  lifecycle.ResetReport("files")
  for _,name in ipairs(resolved.order) do
    local ok,load_error=lifecycle.RequireTracked(name)
    if not ok then return false,lifecycle.GetReport(),load_error end
  end
  local applied,option_error=selection.ApplyOptions(resolved)
  if not applied then
    lifecycle.RecordError("option","lua_manager","开关应用失败",option_error)
    return false,lifecycle.GetReport(),option_error
  end
  if not lifecycle.Verify() then return false,lifecycle.GetReport(),"加载校验失败" end
  return true,lifecycle.GetReport(),nil,resolved
end
local function refresh()
  local menu=package.loaded["ext.ui.feature_menu"]
  if type(menu)=="table" and type(menu.Refresh)=="function" then menu.Refresh() end
end
local function safe_refresh()
  local ok,err=xpcall(refresh,debug.traceback)
  if not ok then log("warning","ui_refresh","勾选已应用，窗口刷新失败",err) end
end
local function safe_attempt(snapshot)
  local ok,loaded,report,err,resolved=xpcall(function()return attempt(snapshot)end,debug.traceback)
  if not ok then
    local lifecycle=package.loaded["ext.utils.lifecycle"]
    local value
    if lifecycle then local reported,r=pcall(lifecycle.GetReport);if reported then value=r end end
    return false,value,loaded
  end
  return loaded,report,err,resolved
end
local function commit(snapshot,health)
  require("ext.activation.selection").Commit(snapshot)
  rawset(_G,"__EXT_FILE_SELECTION_HEALTH",health or {state="ready"})
end
local function restore(previous,cause,load_report)
  local cleanup_errors,cleanup_error=unload()
  if cleanup_errors==nil or cleanup_errors>0 then
    degraded("rollback_cleanup",cleanup_error or "新功能清理失败",previous)
    return false,load_report,cause
  end
  clear_packages()
  local restored,restore_report,restore_error,snapshot=safe_attempt(previous)
  local fallback=false
  if not restored then
    local safe,safe_error=unload()
    if safe==nil or safe>0 then
      degraded("restore_cleanup",safe_error or "恢复功能清理失败",previous)
      return false,restore_report,cause
    end
    clear_packages()
    local empty,empty_error=resolve({explicit={},options={}})
    if empty then restored,restore_report,restore_error,snapshot=safe_attempt(empty)
    else restore_error=empty_error end
    fallback=true
  end
  if restored then
    commit(snapshot,fallback and {state="fallback",message="应用失败，已恢复空白配置",previous_explicit=previous.explicit} or nil)
    log("error","rollback",fallback and "应用失败，已恢复空白配置" or "应用失败，已恢复上一份可用配置",
      tostring(cause).."\n"..tostring(restore_error or ""))
    safe_refresh()
  else
    local cleanup_errors2,cleanup_error2=unload()
    -- Keep the failed lifecycle instance and its pending owners reachable.
    if cleanup_errors2~=nil and cleanup_errors2==0 then clear_packages()end
    degraded("restore_failed",tostring(restore_error).."\n"..tostring(cleanup_error2 or ""),previous)
  end
  return false,restore_report or load_report,cause
end
function Loader:ReloadFiles(snapshot,persist)
  if rawget(_G,"__EXT_RELOADING") then return false,nil,"正在重载" end
  local health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
  if health and health.state=="degraded" then return false,nil,"请先完成上次清理并查看清理日志" end
  local span
  pcall(function()local logs=require("ext.services.logs");if logs.BeginOperation then span=logs.BeginOperation("reload")end end)
  local function finished(...)
    if span then pcall(function()require("ext.services.logs").EndOperation(span)end)end
    local success=select(1,...)==true
    local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
    if bootstrap then
      local current_health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
      bootstrap.last_reload={requested_applied=success,health_state=current_health and current_health.state or "unknown"}
    end
    return ...
  end
  -- Reject malformed input before touching the currently working modules.
  local validated,validation_error=resolve(snapshot)
  if not validated then log("error","validate","Lua 勾选配置未通过检查",validation_error);return finished(false,nil,validation_error)end
  local prepared,service_scope,previous,prepare_error=xpcall(function()
    local scope=require("ext.services.reload_scope")
    local idle,idle_error=scope.Preflight()
    if not idle then return nil,nil,idle_error end
    return scope,(health and health.recovery_snapshot) or require("ext.activation.selection").Applied()
  end,debug.traceback)
  if not prepared then
    log("error","preflight","Lua 重载准备异常，当前模块未交接",service_scope)
    return finished(false,nil,service_scope)
  end
  if not service_scope then return finished(false,nil,prepare_error)end
  local layout_ready,activate_layout=xpcall(function()return prepare_layout(validated)end,debug.traceback)
  if not layout_ready then
    log("error","layout_preflight","Lua 布局预检失败，当前功能未交接",activate_layout)
    return finished(false,nil,activate_layout)
  end
  rawset(_G,"__EXT_RELOADING",true)
  local host=package.loaded["ext.services.host"]
  local stage="before_reload"
  local protected,ok,report,err=xpcall(function()
    if host then host.BeforeReload() end
    stage="old_cleanup"
    local unload_errors,unload_error=unload()
    if unload_errors==nil or unload_errors>0 then
      local message=unload_error or "旧功能清理失败；请查看日志历史"
      degraded(stage,message,previous,#validated.explicit==0 and validated or nil)
      return false,nil,message
    end
    stage="layout_reload"
    activate_layout()
    clear_packages()
    stage="services_reload"
    local services_ready,service_error,old_services_restored=service_scope.Replace()
    startup.service_ready=services_ready or old_services_restored
    startup.service_error=not services_ready and tostring(service_error) or nil
    if not services_ready then
      if old_services_restored then
        stage="rollback"
        return restore(previous,service_error,nil)
      end
      degraded("services_cleanup",service_error,previous)
      return false,nil,service_error
    end
    stage="new_load"
    local loaded,load_report,load_error,resolved=safe_attempt(validated)
    if loaded and persist then
      local protected_save,saved,save_error=pcall(function()return require("ext.activation.selection").Persist(resolved)end)
      loaded=protected_save and saved==true
      if not loaded then load_error=protected_save and save_error or saved end
    end
    if loaded then
      commit(resolved);stage="committed"
      log("info","apply","Lua 勾选已应用")
      safe_refresh()
      return true,load_report
    end
    stage="rollback"
    return restore(previous,load_error,load_report)
  end,debug.traceback)
  if not protected then
    local fatal=ok
    if stage=="new_load" then
      local recovery,recovered_ok,recovered_report,recovery_error=xpcall(function()return restore(previous,fatal,report)end,debug.traceback)
      if recovery then report=recovered_report;err=recovery_error
      else degraded("fatal_recovery",recovered_ok,previous);report=nil;err=fatal end
    elseif stage~="before_reload" and stage~="committed" then degraded("fatal_"..stage,fatal,previous) end
    log("error","fatal","Lua 重载异常",fatal)
    ok=false;err=err or fatal
  end
  rawset(_G,"__EXT_LOADING_FILE_SELECTION",nil)
  rawset(_G,"__EXT_RELOADING",false)
  return finished(ok,report,err)
end
function Loader:RetryCleanup()
  if rawget(_G,"__EXT_RELOADING")then return false,nil,"正在重载"end
  local health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
  if not health or health.state~="degraded"then return true,nil,"无需重试清理"end
  local lifecycle=package.loaded["ext.utils.lifecycle"]
  if not lifecycle then return false,nil,"清理模块不可用，请查看日志"end
  local idle,why=require("ext.services.reload_scope").Preflight()
  if not idle then return false,nil,why end
  rawset(_G,"__EXT_RELOADING",true)
  local errors,err=unload()
  rawset(_G,"__EXT_RELOADING",false)
  local report=lifecycle.GetReport()
  if errors==nil or errors>0 or report.unload_complete~=true then
    recovery_interface(health)
    return false,report,err or "清理失败，请查看日志后重试"
  end
  rawset(_G,"__EXT_FILE_SELECTION_HEALTH",{state="ready",message="清理已确认，等待重新加载",
    recovery_snapshot=health.recovery_snapshot})
  return true,report
end
function Loader:Reload(persist)
  local health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
  if health and health.state=="degraded"then
    local recovered,report,err=self:RetryCleanup()
    if not recovered then return false,report,err end
  end
  startup.reload_count=startup.reload_count+1
  startup_status("starting_host")
  local protected,started,host_error=xpcall(function()
    local host=require("ext.services.host")
    if host.ListenerCount()>0 then
      local status=host.LastStatus and host.LastStatus() or {phase="ready"}
      if status.phase=="ready" then return true end
      return false,status.error or ("后台服务状态: "..tostring(status.phase))
    end
    return host.Start()
  end,debug.traceback)
  startup.service_ready=protected and started==true
  startup.service_error=not startup.service_ready and tostring(protected and host_error or started) or nil
  if not startup.service_ready then
    startup_status("host_failed",startup.service_error)
    local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
    if bootstrap and type(bootstrap.TextLog)=="function" then pcall(bootstrap.TextLog,"error","[ExtServices] "..startup.service_error) end
  end
  startup_status("loading_selection")
  local selection=require("ext.activation.selection")
  local current_health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
  local snapshot=(current_health and current_health.recovery_snapshot) or selection.Applied()
  local ok,report,error_message=self:ReloadFiles(snapshot,persist==true)
  startup_status(ok and "ready" or "load_failed",error_message)
  return ok,report,error_message
end
function Loader:Unload()
  local health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")
  if health and health.state=="degraded" then return false,"请先完成上次清理" end
  local previous=require("ext.activation.selection").Applied()
  local host=package.loaded["ext.services.host"]
  if host then local ok,err=pcall(host.BeforeReload);if not ok then return false,err end end
  local errors,err=unload()
  if errors==nil or errors>0 then
    degraded("unload",err or "功能清理失败",previous,stopped_snapshot())
    return false,err or "功能清理失败"
  end
  clear_packages()
  rawset(_G,"__EXT_APPLIED_FILE_SELECTION",stopped_snapshot())
  rawset(_G,"__EXT_FILE_SELECTION_HEALTH",{state="stopped"})
  return true
end
return Loader
