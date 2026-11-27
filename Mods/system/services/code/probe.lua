-- Probe service: runs small diagnostic tasks inside the game on request and files what
-- they found. It is how questions about this client get answered with facts ("is this
-- type reachable", "what does this manager hold") without guessing or restarting.
--
-- Queue (data/system/services/probe/). Plain Lua cannot list a directory, so every
-- stage is a fixed file name:
--   inbox/request.json      one request, written by the client tool (tmp + rename)
--   processing/active.json  the request being run (a leftover here = interrupted)
--   receipts/<id>.json      claimed -> completed | failed | rejected | cancelled | timeout | interrupted
--   results/<id>.json       the full result (value, log lines, error, timings)
--   control/cancel.json     cancels the running request
--   status.json             what the service is doing
--
-- Request: { schema_version = 1, id, issued_at, op, timeout?, args? } with op one of
--   "run"    probe = "<registered task>"   (config.default.probes -> a file in probes/)
--   "eval"   source = "<lua chunk>"        (ad-hoc; receives ctx, args as `...`)
--   "status" | "list"
--
-- A task is `function(ctx, args) ... return value end` running as a coroutine that is
-- resumed once per frame:
--   ctx.Log(fmt, ...)            line kept in the result
--   ctx.Yield(progress)          continue next frame      ctx.Frames(n) / ctx.Wait(seconds)
--   ctx.Lookup("UnityEngine.X")  -> value, info           safe CS access with a verdict
--   ctx.Try(fn, ...)             -> ok, results... | false, traceback
--   ctx.OnCleanup(fn)            always runs when the task ends, however it ends
--   ctx.ExportJson(name, value)  extra file next to the result
--   ctx.SafeValue(value)         what would be stored for `value`
--   ctx.Native                   the il2cpp bridge (LUAMOD_NATIVE), if injected
-- One frame slice may not run more than INSTRUCTION_BUDGET VM instructions, so a task
-- that loops forever fails instead of freezing the game.
local storage=require("ext.services.storage")
local clock=require("ext.services.clock")
local logs=require("ext.services.logs")
local json=require("ext.utils.json")
local M={}
local QUEUE="runtime/probe/"
local DEFAULT_TIMEOUT,MAX_TIMEOUT=30,600
local REQUEST_MAX_AGE=120
local INSTRUCTION_BUDGET=20000000
local MAX_LOG_LINES=400
local MAX_STRING=8192
local KEEP_RESULTS=200
local STATUS_INTERVAL=5
local FOLDERS={"inbox","processing","receipts","results","control"}
local active=nil
-- Final results whose storage commit failed are retried without rerunning work.
local pending_final={}
local next_poll,last_status,last_final_retry=0,-math.huge,-math.huge
local generation=0
local ready,disabled_reason=false,"probe service not started"
local last_finished=nil

local function valid_id(value)
  return type(value)=="string" and #value>=1 and #value<=64 and value:match("^[A-Za-z0-9_-]+$")~=nil
end
local function path(relative)return storage.Path(QUEUE..relative)end
local function clean_string(value)
  if #value>MAX_STRING then value=value:sub(1,MAX_STRING).." …[截断]" end
  if utf8.len(value)then return value end
  -- not valid UTF-8 (binary data): keep it readable and keep the JSON valid
  return (value:gsub("[\128-\255]",function(char)return string.format("\\x%02X",char:byte())end))
end
local function safe(value,seen,depth)
  local kind=type(value)
  if kind=="string" then return clean_string(value)end
  if kind=="number" then
    if value~=value or value==math.huge or value==-math.huge then return tostring(value)end
    return value
  end
  if kind=="boolean" or kind=="nil" then return value end
  if kind~="table" then
    local ok,text=pcall(tostring,value)
    return "<"..(ok and clean_string(tostring(text))or kind)..">"
  end
  depth=depth or 0
  if depth>12 then return "<depth limit>" end
  seen=seen or {}
  if seen[value]then return "<cycle>" end
  seen[value]=true
  local result,count,sequence={},0,true
  local ok=pcall(function()
    for key,item in pairs(value)do
      count=count+1
      if count>2048 then result._truncated=true;sequence=false;break end
      if math.type(key)~="integer" or key<1 then sequence=false end
      local name=(type(key)=="string" or type(key)=="number")and key or "<"..tostring(key)..">"
      result[name]=safe(item,seen,depth+1)
    end
  end)
  seen[value]=nil
  if not ok then return "<table: not enumerable>" end
  if sequence and count>0 and count==#result then return json.array(result)end
  if sequence and count==0 and json.is_array(value)then return json.array(result)end
  return result
end
M.SafeValue=safe

-- Read from disk on every use, so a task can be added without reloading anything.
function M.Configuration()
  local raw,err=storage.Read(storage.Path("config/default/probes.lua"),262144)
  assert(raw,err)
  local chunk,load_error=load(raw,"@probe registry","t",{})
  assert(chunk,load_error)
  local value=chunk()
  assert(type(value)=="table" and type(value.tasks)=="table","invalid probe registry")
  return value
end
function M.Registry()return M.Configuration().tasks end

function M.Status()
  local pending_count=0;for _ in pairs(pending_final)do pending_count=pending_count+1 end
  return {schema_version=1,
    state=not ready and "disabled" or active and "running" or pending_count>0 and "saving_results" or "ready",
    disabled_reason=not ready and disabled_reason or nil,
    request_id=active and active.request.id or nil,
    probe=active and (active.request.probe or active.request.op)or nil,
    progress=active and active.progress or nil,
    timestamp=clock.Format(),epoch=clock.Now(),
    lua_root=rawget(_G,"__EXT_LUA_ROOT"),generation=generation,
    pending_results=pending_count,last=last_finished,
    selection_health=type(rawget(_G,"__EXT_FILE_SELECTION_HEALTH"))=="table"
      and rawget(_G,"__EXT_FILE_SELECTION_HEALTH").state or nil}
end
local function write_status(now,force)
  if not force and now-last_status<STATUS_INTERVAL then return end
  last_status=now
  pcall(storage.WriteJson,path("status.json"),M.Status())
end

-- ---------------------------------------------------------------- results
local function remember(id)
  local index=storage.ReadJson(path("results/index.json"),262144)
  if type(index)~="table" or type(index.entries)~="table" then index={schema_version=1,entries={}}end
  local entries=index.entries
  entries[#entries+1]={id=id,epoch=clock.Now()}
  while #entries>KEEP_RESULTS do
    local old=table.remove(entries,1)
    if type(old)=="table" and valid_id(old.id)then
      storage.Remove(path("results/"..old.id..".json"))
      storage.Remove(path("receipts/"..old.id..".json"))
      for _,name in ipairs(type(old.exports)=="table" and old.exports or {})do
        if type(name)=="string" and name:match("^[A-Za-z0-9_%-%.]+$")then storage.Remove(path("results/"..name))end
      end
    end
  end
  entries[#entries].exports=json.array({})
  index.entries=json.array(entries)
  return index
end
local function cleanup(job)
  if job.cleaned then return end
  job.cleaned=true
  for index=#job.cleanup,1,-1 do pcall(job.cleanup[index])end
end
local function finish(job,state,value,message)
  if not job.final then
    local now=clock.Monotonic()
    job.final={schema_version=1,id=job.request.id,op=job.request.op,probe=job.request.probe,
      state=state,timestamp=clock.Format(),generation=job.generation,
      duration_ms=job.started_at and math.floor((now-job.started_at)*1000+0.5)or 0,
      frames=job.frames or 0,result=safe(value),error=message and clean_string(tostring(message))or nil,
      logs=json.array(job.logs or {}),logs_truncated=job.logs_truncated or nil,
      exports=json.array(job.exports or {}),args=safe(job.request.args)}
    -- The task is over whatever happens to the paperwork below.
    cleanup(job)
  end
  local protected,saved,err=pcall(storage.WriteJson,path("results/"..job.request.id..".json"),job.final)
  if not protected then err=saved;saved=false end
  if not saved then pending_final[job.request.id]=job;return false,err end
  protected,saved,err=pcall(storage.WriteJson,path("receipts/"..job.request.id..".json"),{
    id=job.request.id,state=job.final.state,result_path=path("results/"..job.request.id..".json"),
    timestamp=clock.Format(),error=job.final.error})
  if not protected then err=saved;saved=false end
  if not saved then pending_final[job.request.id]=job;return false,err end
  if job.claimed then storage.Remove(path("processing/active.json"))end
  pending_final[job.request.id]=nil
  pcall(function()
    local index=remember(job.request.id)
    local names={}
    for _,export in ipairs(job.exports or {})do names[#names+1]=export:match("[^/\\]+$")end
    index.entries[#index.entries].exports=json.array(names)
    storage.WriteJson(path("results/index.json"),index)
  end)
  local label=tostring(job.request.probe or job.request.op)
  pcall(logs.Append,job.final.state=="completed" and "info" or "warning","probe","finish",
    "探针 "..label.." "..job.final.state,job.final.error or path("results/"..job.request.id..".json"))
  last_finished={id=job.request.id,probe=label,state=job.final.state,duration_ms=job.final.duration_ms,
    timestamp=job.final.timestamp,error=job.final.error}
  if active==job then active=nil end
  last_status=-math.huge
  return true
end
function M.CancelActive(reason)
  if not active then return false end
  return finish(active,"cancelled",nil,reason or "已取消")
end
function M.BeforeReload()
  if active then
    local ok,err=M.CancelActive("Lua 重载，任务已取消")
    if not ok then error("探针取消记录保存失败："..tostring(err))end
  end
  for _,job in pairs(pending_final)do
    local ok,err=finish(job,job.final.state)
    if not ok then error("探针结果保存失败："..tostring(err))end
  end
  generation=generation+1
end

-- ---------------------------------------------------------------- task context
local function lookup(name)
  local value=rawget(_G,"CS")
  local info={}
  for part in tostring(name):gmatch("[^%.]+")do
    if value==nil then break end
    local ok,next_value=pcall(function()return value[part]end)
    if not ok then info.error=tostring(next_value);value=nil;break end
    value=next_value
  end
  info.lua_type=type(value)
  -- xLua answers an unknown name with a namespace placeholder table carrying ".fqn"
  if type(value)=="table" then info.namespace_placeholder=rawget(value,".fqn")~=nil end
  local typeof_function=rawget(_G,"typeof")
  if type(typeof_function)=="function" and value~=nil then
    local ok,result=pcall(typeof_function,value)
    info.typeof=ok and result~=nil
  end
  info.reachable=value~=nil and info.namespace_placeholder~=true and info.typeof~=false
  return value,info
end
local function context(job)
  local id=job.request.id
  local ctx={id=id,generation=job.generation,args=job.request.args or {},Native=rawget(_G,"LUAMOD_NATIVE")}
  ctx.SafeValue=safe
  ctx.Lookup=lookup
  function ctx.Log(fmt,...)
    local ok,text=pcall(string.format,tostring(fmt),...)
    text=clean_string(ok and text or tostring(fmt))
    if #job.logs<MAX_LOG_LINES then job.logs[#job.logs+1]=text else job.logs_truncated=true end
  end
  function ctx.Yield(progress)
    job.progress=safe(progress)
    coroutine.yield()
  end
  function ctx.Frames(count)
    for _=1,math.max(1,math.floor(tonumber(count)or 1))do coroutine.yield()end
  end
  function ctx.Wait(seconds)
    local finish_at=clock.Monotonic()+(tonumber(seconds)or 0)
    repeat coroutine.yield()until clock.Monotonic()>=finish_at
  end
  function ctx.Elapsed()return clock.Monotonic()-job.started_at end
  function ctx.OnCleanup(callback)
    assert(type(callback)=="function","cleanup must be a function")
    job.cleanup[#job.cleanup+1]=callback
  end
  function ctx.ExportJson(filename,value)
    assert(type(filename)=="string" and filename:match("^[A-Za-z0-9_-]+%.json$"),"invalid export filename")
    local destination=path("results/"..id.."."..filename)
    local ok,err=storage.WriteJson(destination,safe(value))
    assert(ok,err)
    job.exports[#job.exports+1]=destination
    return destination
  end
  function ctx.Try(fn,...)
    local packed=table.pack(xpcall(fn,debug.traceback,...))
    if packed[1]then return true,table.unpack(packed,2,packed.n)end
    return false,tostring(packed[2])
  end
  return ctx
end

-- ---------------------------------------------------------------- claim and start
local function new_job(request)
  return {request=request,generation=generation,exports={},cleanup={},logs={},frames=0}
end
local function claim()
  local source=path("inbox/request.json")
  local raw=storage.Read(source,524288)
  if not raw then
    if storage.Exists(source)then
      storage.Remove(source)
      pcall(logs.Append,"warning","probe","claim","探针请求过大，已丢弃")
    end
    return nil
  end
  local decoded,request=pcall(json.decode,raw)
  if not decoded or type(request)~="table" or not valid_id(request.id)then
    storage.Remove(source)
    pcall(logs.Append,"warning","probe","claim","探针请求无法解析，已丢弃",decoded and "缺少合法的 id" or tostring(request))
    return nil
  end
  if storage.Exists(path("receipts/"..request.id..".json"))then
    storage.Remove(source)
    pcall(logs.Append,"warning","probe","claim","探针请求 id 重复，已丢弃",request.id)
    return nil
  end
  if active or next(pending_final)~=nil then return nil end
  local claim_path=path("processing/active.json")
  storage.Remove(claim_path)
  if not storage.Move(source,claim_path)then return nil end
  local job=new_job(request)
  job.claimed=true
  local saved,save_error=storage.WriteJson(path("receipts/"..request.id..".json"),{
    id=request.id,state="claimed",result_path=path("results/"..request.id..".json"),timestamp=clock.Format()})
  if not saved then
    storage.Move(claim_path,source)
    pcall(logs.Append,"error","probe","claim","探针请求登记失败",save_error)
    return nil
  end
  return job
end
local function load_task(job)
  local request=job.request
  local configuration=M.Configuration()
  if request.op=="eval" then
    if configuration.eval_enabled~=true then return nil,"临时探针（eval）未启用" end
    if type(request.source)~="string" or request.source=="" then return nil,"请求缺少 source" end
    local chunk,compile_error=load(request.source,"@probe:"..request.id,"t")
    if not chunk then return nil,compile_error end
    return function(ctx,args)return chunk(ctx,args)end
  end
  local definition=configuration.tasks[request.probe]
  if type(definition)~="table" then return nil,"探针未注册："..tostring(request.probe)end
  if not valid_id(definition.handler)then return nil,"探针入口名称不正确" end
  for _,name in ipairs(definition.requires or {})do
    if not require("ext.activation.selection").IsEffective(name)then return nil,"请先启用 "..name end
  end
  local handler_path=storage.Path("ext/probes/tasks/"..definition.handler..".lua")
  local raw,read_error=storage.Read(handler_path,262144)
  if not raw then return nil,"探针脚本读取失败："..tostring(read_error)end
  local chunk,compile_error=load(raw,"@probes/"..definition.handler..".lua","t")
  if not chunk then return nil,compile_error end
  local ok,handler=pcall(chunk)
  if not ok or type(handler)~="function" then return nil,"探针脚本必须返回函数："..tostring(handler)end
  return handler
end
local function begin(job)
  local request=job.request
  if request.schema_version~=1 then finish(job,"rejected",nil,"请求协议版本不正确");return end
  local age=type(request.issued_at)=="number" and clock.Now()-request.issued_at or math.huge
  if age>REQUEST_MAX_AGE or age<-REQUEST_MAX_AGE then finish(job,"rejected",nil,"请求已过期（或缺少 issued_at）");return end
  if request.args~=nil and type(request.args)~="table" then finish(job,"rejected",nil,"args 必须是表");return end
  if request.op=="status" then finish(job,"completed",M.Status());return end
  if request.op=="list" then finish(job,"completed",M.Registry());return end
  if request.op~="run" and request.op~="eval" then finish(job,"rejected",nil,"未知请求类型："..tostring(request.op));return end
  local handler,why=load_task(job)
  if not handler then finish(job,"rejected",nil,why);return end
  local timeout=math.max(1,math.min(MAX_TIMEOUT,tonumber(request.timeout)or DEFAULT_TIMEOUT))
  job.started_at=clock.Monotonic();job.deadline=job.started_at+timeout
  job.coroutine=coroutine.create(function()return handler(context(job),request.args or {})end)
  active=job;last_status=-math.huge
  pcall(logs.Append,"info","probe","start","探针 "..tostring(request.probe or request.op).." 开始",request.id)
end
local function resume(job)
  job.frames=job.frames+1
  debug.sethook(job.coroutine,function()
    error("探针单帧执行超出指令预算（可能是死循环）；长任务请用 ctx.Yield() 分帧",2)
  end,"",INSTRUCTION_BUDGET)
  local ok,value=coroutine.resume(job.coroutine)
  debug.sethook(job.coroutine)
  if not ok then return false,debug.traceback(job.coroutine,tostring(value))end
  return true,value
end

-- ---------------------------------------------------------------- service
function M.Start()
  ready=false
  for _,folder in ipairs(FOLDERS)do
    local ok,err=storage.EnsureDirectory(path(folder))
    if ok~=true then disabled_reason=tostring(err or("探针目录缺失："..folder));return false,disabled_reason end
  end
  -- A claimed request is never replayed after a restart or a crash.
  local leftover=storage.ReadJson(path("processing/active.json"),524288)
  if type(leftover)=="table" and valid_id(leftover.id)then
    local job=new_job(leftover);job.claimed=true
    finish(job,"interrupted",nil,"上次运行中断")
  else
    storage.Remove(path("processing/active.json"))
  end
  ready=true;disabled_reason=nil
  write_status(clock.Monotonic(),true)
  return true
end
-- In-process submission (used by the panel page): same path as the client tool.
function M.Submit(request)
  if not ready then return false,disabled_reason end
  if storage.Exists(path("inbox/request.json"))then return false,"已有一个请求在排队" end
  local copy={}
  for key,value in pairs(request)do copy[key]=value end
  copy.schema_version=1;copy.issued_at=clock.Now()
  copy.id=copy.id or string.format("local-%d-%d",clock.Now(),math.floor(clock.Monotonic()*1000)%100000)
  if not valid_id(copy.id)then return false,"请求 id 不合法" end
  local ok,err=storage.WriteJson(path("inbox/request.json"),copy)
  if ok~=true then return false,err end
  next_poll=0
  return true,copy.id
end
local function tick(now)
  if not ready or rawget(_G,"__EXT_RELOADING")then return end
  if now-last_final_retry>=0.25 then
    last_final_retry=now
    for _,job in pairs(pending_final)do
      if job~=active then finish(job,job.final.state)end
    end
  end
  if active then
    local control=path("control/cancel.json")
    if storage.Exists(control)then
      local wanted=storage.ReadJson(control,4096)
      storage.Remove(control)
      if type(wanted)~="table" or wanted.id==nil or wanted.id==active.request.id then
        M.CancelActive("外部工具取消")
      end
    end
  end
  if active then
    local job=active
    if job.final then
      finish(job,job.final.state)
    elseif now>job.deadline then
      finish(job,"timeout",nil,"探针超时")
    else
      local ok,value=resume(job)
      if not ok then finish(job,"failed",nil,value)
      elseif coroutine.status(job.coroutine)=="dead" then finish(job,"completed",value)end
    end
  end
  if now>=next_poll then
    next_poll=now+0.25
    local job=claim()
    if job then
      local ok,err=xpcall(begin,debug.traceback,job)
      if not ok then finish(job,"failed",nil,tostring(err))end
    end
  end
  write_status(now,false)
end
local ticking=false
function M.Tick(now)
  if ticking then return end
  ticking=true
  local ok,why=xpcall(tick,debug.traceback,now)
  ticking=false
  if not ok then error(why,0)end
end
function M.Busy()return active~=nil or next(pending_final)~=nil end
function M.Ready()return ready,disabled_reason end
return M
