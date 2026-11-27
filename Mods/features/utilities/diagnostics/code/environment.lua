-- One-shot report of what the managed Lua side can reach in this client build:
-- CS types (xLua), input, the native il2cpp bridge. It only reads; nothing is created
-- or changed in the game. Result:
--   data/features/utilities/diagnostics/state/environment_report.json  (+ a log line)
-- Its main purpose is to decide how the F1 menu's uGUI window layer can be ported.
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local clock=require("ext.services.clock")
local logs=require("ext.services.logs")
local storage=require("ext.services.storage")
local OWNER="ext.diagnostics.environment"
local REPORT="runtime/environment_report.json"
local M={}
local status={state="waiting"}

local TYPES={
  "UnityEngine.GameObject","UnityEngine.Transform","UnityEngine.RectTransform","UnityEngine.Object",
  "UnityEngine.Canvas","UnityEngine.CanvasGroup","UnityEngine.Font","UnityEngine.Resources",
  "UnityEngine.Screen","UnityEngine.Input","UnityEngine.Time","UnityEngine.Application",
  "UnityEngine.UI.CanvasScaler","UnityEngine.UI.GraphicRaycaster","UnityEngine.UI.Image",
  "UnityEngine.UI.Text","UnityEngine.UI.Button","UnityEngine.UI.InputField","UnityEngine.UI.ScrollRect",
  "UnityEngine.EventSystems.EventSystem","TMPro.TextMeshProUGUI",
  "System.IO.Directory","System.IO.File",
}
local XLUA_FUNCTIONS={"hotfix","private_accessible","cast","import_type","access","getmetatable","setmetatable","load_assembly"}

local function lookup(name)
  local value=rawget(_G,"CS")
  for part in name:gmatch("[^%.]+")do
    if value==nil then return nil end
    local ok,next_value=pcall(function()return value[part]end)
    if not ok then return nil,tostring(next_value)end
    value=next_value
  end
  return value
end
-- xLua answers an unknown name under CS with a namespace placeholder table (it carries
-- a ".fqn" field), so "not nil" alone does not mean the type exists. Raw observations
-- are kept in the report next to the verdict.
local function describe(name)
  local value,err=lookup(name)
  local entry={lua_type=type(value),error=err}
  if type(value)=="table"then entry.namespace_placeholder=rawget(value,".fqn")~=nil end
  local typeof_function=rawget(_G,"typeof")
  if type(typeof_function)=="function"and value~=nil then
    local ok,result=pcall(typeof_function,value)
    entry.typeof=ok and result~=nil
  end
  entry.reachable=value~=nil and entry.namespace_placeholder~=true and entry.typeof~=false
  return entry
end
local function function_table(source,names)
  local result={}
  for _,name in ipairs(names)do
    local ok,value=pcall(function()return source[name]end)
    result[name]=ok and type(value)or "error"
  end
  return result
end
-- Whatever the injected payload currently exposes; its API is still growing.
local function member_types(source)
  local result={}
  pcall(function()
    for name,value in pairs(source)do
      if type(name)=="string"then result[name]=type(value)end
    end
  end)
  return result
end

function M.Run()
  local report={schema_version=1,generated_at=clock.Format(),lua_version=_VERSION,
    types={},globals={},reachable_count=0,type_count=#TYPES}
  for _,name in ipairs(TYPES)do
    local entry=describe(name)
    report.types[name]=entry
    if entry.reachable then report.reachable_count=report.reachable_count+1 end
  end
  for _,name in ipairs({"CS","xlua","typeof","LUAMOD_NATIVE","UpdateBeat","LateUpdateBeat"})do
    report.globals[name]=type(rawget(_G,name))
  end
  local xlua_table=rawget(_G,"xlua")
  if type(xlua_table)=="table"then report.xlua=function_table(xlua_table,XLUA_FUNCTIONS)end
  local native=rawget(_G,"LUAMOD_NATIVE")
  if type(native)=="table"then report.native_bridge=member_types(native)end
  report.keyboard_available=require("ext.utils.keyboard").Available()
  local saved,save_error=storage.WriteJson(storage.Path(REPORT),report)
  status={state="done",reachable_count=report.reachable_count,type_count=report.type_count,
    saved=saved==true,save_error=saved~=true and tostring(save_error)or nil}
  logs.Append(saved==true and "info"or"warning",OWNER,"report",
    string.format("环境探测完成：%d/%d 个类型可达",report.reachable_count,report.type_count),
    saved==true and storage.Path(REPORT)or("报告未写入："..tostring(save_error)))
  return report
end
function M.GetStatus()
  local result={};for key,value in pairs(status)do result[key]=value end;return result
end

local STATE_TEXT={waiting="等待运行",running="运行中",done="已完成",failed="失败"}
require("ext.ui.feature_menu").RegisterPage("diagnostics",{
  Describe=function()
    local lines={"状态："..(STATE_TEXT[status.state]or tostring(status.state))}
    if status.state=="done" then
      lines[#lines+1]=string.format("可达类型：%d / %d",status.reachable_count or 0,status.type_count or 0)
      lines[#lines+1]=status.saved and("报告："..storage.Path(REPORT))or("报告未写入："..tostring(status.save_error))
    elseif status.error then
      lines[#lines+1]=tostring(status.error)
    end
    return {status=lines,actions={{id="run",label="重新探测",enabled=status.state~="running"}}}
  end,
  Invoke=function(action)
    if action~="run" then return false,"未知操作："..tostring(action)end
    status={state="running"}
    local ok,err=xpcall(M.Run,debug.traceback)
    if not ok then
      status={state="failed",error=tostring(err)}
      logs.Append("error",OWNER,"report","环境探测失败",err)
      return false,"探测失败，请查看日志"
    end
    return true,string.format("可达类型 %d / %d",status.reachable_count or 0,status.type_count or 0)
  end,
},OWNER)

-- Runs once, two seconds after load and only when CS answers, then goes quiet.
local started=clock.Monotonic()
listener.New(beat.Update,function()
  if status.state~="waiting"then return end
  local elapsed=clock.Monotonic()-started
  if elapsed<2 then return end
  if not pcall(function()return CS.UnityEngine.Time.realtimeSinceStartup end)then
    if elapsed>60 then
      status={state="failed",error="CS 在 60 秒内未就绪"}
      logs.Append("warning",OWNER,"report","环境探测未运行",status.error)
    end
    return
  end
  status={state="running"}
  local ok,err=xpcall(M.Run,debug.traceback)
  if not ok then
    status={state="failed",error=tostring(err)}
    logs.Append("error",OWNER,"report","环境探测失败",err)
  end
end,function(stop)lifecycle.AddCleanup(stop,"stop environment probe listener",OWNER)end)

return M
