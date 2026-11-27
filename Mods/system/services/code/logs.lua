-- Structured log service: bounded queue, one JSONL file per day (seven days kept),
-- identical-record coalescing, per-source storm summaries, operation correlation.
-- Every persisted record is also mirrored as one line into Mods\luamod_lua.log.
local __layout_paths=require("ext.utils.paths")
local storage=require("ext.services.storage")
local clock=require("ext.services.clock")
local json=require("ext.utils.json")
local boundedText=require("ext.foundation.logging.text")
local M={}
local MAX_MEMORY,MAX_PENDING=1024,2048
local MAX_DETAIL=6144
local memory,order,pending={},{},{}
local revision,last_day,repeated=0,nil,nil
local counters={accepted=0,persisted=0,suppressed=0,queue_rejected=0,memory_evicted=0,expired_pending=0}
local rates,rate_count={},0
local last_error,last_tick_ms=nil,0
local next_maintenance,last_maintenance=0,nil
local session=rawget(_G,"__EXT_LOG_SESSION_V2")
local root_key=storage.Root()
if not session or session.root~=root_key then
  session={root=root_key,id="s"..tostring(clock.Now()).."-"..tostring(math.floor(os.clock()*1000)),seq=0,operation_seq=0}
  rawset(_G,"__EXT_LOG_SESSION_V2",session)
end
local function clean(value,limit)
  local text=type(value)=="table" and (function()local ok,v=pcall(json.encode,value);return ok and v or "[详情编码失败]"end)()or tostring(value or "")
  text=text:gsub("[Bb]earer%s+[%w%._%-]+","Bearer [已隐藏]")
  for _,key in ipairs({"password","access_token","refresh_token","api_key"})do
    text=text:gsub("("..key.."[%s\"']*[:=][%s\"']*)[^%s\",;]+","%1[已隐藏]")
  end
  return boundedText.Truncate(text,limit," …[截断]")
end
local function root()return storage.Path("runtime/logs")end
local function mirror(record)
  local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
  if not bootstrap or type(bootstrap.TextLog)~="function" then return end
  local line="["..tostring(record.module).."/"..tostring(record.phase).."] "..tostring(record.message)
  if record.details and record.details~="" then
    line=line.." | "..boundedText.Truncate(record.details:gsub("[\r\n]+%s*"," ; "),900," …")
  end
  if (record.repeat_count or 0)>0 then line=line.." (x"..tostring(record.repeat_count+1)..")" end
  pcall(bootstrap.TextLog,record.level,line)
end
local function remember(record)
  if not memory[record.id]then
    order[#order+1]=record.id
    if #order>MAX_MEMORY then memory[table.remove(order,1)]=nil;counters.memory_evicted=counters.memory_evicted+1 end
  end
  memory[record.id]=record;revision=revision+1
end
local function enqueue(record)
  if #pending>=MAX_PENDING then counters.queue_rejected=counters.queue_rejected+1;last_error="日志待写队列已满；此条未接收";return false,last_error end
  local ok,raw=pcall(json.encode,record)
  if not ok then last_error=tostring(raw);return false,last_error end
  pending[#pending+1]={raw=raw,record=record};remember(record);return true,"queued"
end
local function drain(limit)
  local count=0
  local cutoff=#pending>0 and clock.RecentDays()[7] or nil
  while #pending>0 and count<limit do
    local day=pending[1].record.day;local n=0;local chunks={}
    if day<cutoff then
      table.remove(pending,1);counters.expired_pending=counters.expired_pending+1
    else
      for i=1,math.min(32,limit-count,#pending)do
        if pending[i].record.day~=day then break end
        n=n+1;chunks[n]=pending[i].raw
      end
      local file,err=__layout_paths.Open(root().."/"..day..".jsonl","ab")
      if not file then last_error=tostring(err);return false,last_error end
      -- A retry starts a new line even if an earlier append stopped mid-record.
      local protected,wrote,why=pcall(file.write,file,"\n",table.concat(chunks,"\n"),"\n")
      local close_ok,closed,close_error=pcall(file.close,file)
      if not protected or not wrote or not close_ok or not closed then
        last_error=tostring(not protected and wrote or not close_ok and closed or why or close_error);return false,last_error
      end
      for _=1,n do
        local job=table.remove(pending,1);count=count+1;counters.persisted=counters.persisted+1
        if job.record.level~="debug" then mirror(job.record) end
      end
    end
  end
  last_error=nil;return true
end
local function flush_repeat()
  if repeated and repeated.record.repeat_count>0 then
    local ok,err=enqueue(repeated.record);if not ok then return false,err end
  end
  repeated=nil;return true
end
-- Plain Lua cannot list a directory, so expired day files are removed by name.
function M.Prune()
  local ok,err=storage.EnsureDirectory(root());if ok~=true then return false,err or "log directory unavailable" end
  local date=os.date("*t",clock.Now())
  local noon=os.time({year=date.year,month=date.month,day=date.day,hour=12})
  for age=7,45 do storage.Remove(root().."/"..os.date("%Y-%m-%d",noon-age*86400)..".jsonl")end
  return true
end
local function rotate()
  local day=clock.Day()
  if day~=last_day then
    local flushed,err=flush_repeat();if not flushed then return false,err end
    local summarized,why=M.FlushStorms(true);if not summarized then return false,why end
    local ok,prune_error=M.Prune();if not ok then return false,prune_error end
    last_day=day;rates={};rate_count=0
  end
  return true
end
function M.BeginOperation(kind)
  session.operation_seq=session.operation_seq+1
  local value={id=session.id.."-op"..session.operation_seq,kind=kind,previous=session.operation}
  session.operation=value;return value
end
function M.EndOperation(value)
  if session.operation==value then session.operation=value.previous end
end
function M.Append(level,module_name,phase,message,details,context)
  if phase=="heartbeat"or phase=="poll"then return true,"filtered"end
  local ok,err=rotate();if not ok then return false,err end
  local epoch=clock.Now();module_name=clean(module_name,160);phase=clean(phase,80)
  message=clean(message,512);details=clean(details,MAX_DETAIL)
  local operation=type(context)=="table"and context.operation_id or session.operation and session.operation.id
  local key=table.concat({level or "info",module_name,phase,message,details,tostring(operation or "")},"\0")
  if repeated and repeated.key==key and epoch-repeated.last_epoch<30 then
    repeated.record.repeat_count=repeated.record.repeat_count+1;repeated.record.last_timestamp=clock.Format(epoch)
    repeated.last_epoch=epoch;counters.suppressed=counters.suppressed+1;revision=revision+1;return true,"coalesced"
  end
  local group=module_name.."\0"..phase.."\0"..tostring(operation or "")
  if not rates[group]then
    if rate_count>=128 then group="overflow"else rate_count=rate_count+1 end
    rates[group]=rates[group]or{epoch=epoch,count=0,suppressed=0}
  end
  local rate=rates[group]
  if epoch-rate.epoch>=1 or epoch<rate.epoch then rate.epoch=epoch;rate.count=0 end
  rate.count=rate.count+1
  if rate.count>16 and level~="error"and not(type(context)=="table"and context.storm_summary)then
    rate.suppressed=rate.suppressed+1;rate.module=module_name;rate.phase=phase;rate.operation_id=operation
    rate.first_sample=rate.first_sample or {level=level,message=message,details=details}
    rate.last_sample={level=level,message=message,details=details}
    counters.suppressed=counters.suppressed+1;return true,"rate summarized"
  end
  local flushed,why=flush_repeat();if not flushed then return false,why end
  session.seq=session.seq+1
  local record={id=session.id.."-"..session.seq,sequence=session.seq,session_id=session.id,operation_id=operation,
    epoch=epoch,timestamp=clock.Format(epoch),day=clock.Day(epoch),level=level or "info",
    module=module_name,phase=phase,message=message,details=details,repeat_count=0,
    first_timestamp=clock.Format(epoch),last_timestamp=clock.Format(epoch),
    category=(phase:find("unload",1,true)or phase:find("cleanup",1,true))and"unload"or phase:find("load",1,true)and"load"or"state"}
  local accepted,error_message=enqueue(record)
  if accepted then counters.accepted=counters.accepted+1;repeated={key=key,record=record,last_epoch=epoch}end
  return accepted,error_message
end
function M.FlushStorms(force)
  for _,rate in pairs(rates)do
    if rate.suppressed>0 and (force or clock.Now()-rate.epoch>=1)then
      session.seq=session.seq+1;local epoch=clock.Now()
      local record={id=session.id.."-"..session.seq,sequence=session.seq,session_id=session.id,operation_id=rate.operation_id,
        epoch=epoch,timestamp=clock.Format(epoch),day=clock.Day(epoch),level="warning",module="logger",
        phase="storm_summary",message="日志风暴已汇总",repeat_count=0,first_timestamp=clock.Format(rate.epoch),last_timestamp=clock.Format(epoch),category="state",
        details=clean({suppressed=rate.suppressed,module=rate.module,phase=rate.phase,operation_id=rate.operation_id,
          first_sample=rate.first_sample,last_sample=rate.last_sample},MAX_DETAIL)}
      local ok,err=enqueue(record)
      if not ok then return false,err end
      rate.suppressed=0;rate.first_sample=nil;rate.last_sample=nil
    end
  end
  return true
end
function M.Flush()
  -- Finite queue, batched writes. Explicit stop may drain the whole queue.
  local drained,why=drain(MAX_PENDING);if not drained then return false,why end
  local ok,err=flush_repeat();if not ok then return false,err end
  local summarized,summary_error=M.FlushStorms(true);if not summarized then return false,summary_error end
  return drain(MAX_PENDING)
end
function M.Tick(now)
  local start=os.clock()
  local at=tonumber(now)or start
  if not last_maintenance or at<last_maintenance or at>=next_maintenance then
    last_maintenance=at;next_maintenance=at+.25
    rotate()
    if repeated and clock.Now()-repeated.last_epoch>=30 then flush_repeat()end
    M.FlushStorms(false)
  end
  drain(32)
  last_tick_ms=(os.clock()-start)*1000
end
function M.Status()
  local result={session_id=session.id,sequence=session.seq,memory=#order,memory_capacity=MAX_MEMORY,
    epoch_now=clock.Now(),pending=#pending,pending_capacity=MAX_PENDING,
    last_error=last_error,last_tick_cpu_ms=last_tick_ms}
  for key,value in pairs(counters)do result[key]=value end
  return result
end
function M.Revision()return revision end
-- Newest-last copies of the records still held in memory (for a future log viewer).
function M.Recent(limit)
  local result={}
  local first=math.max(1,#order-(tonumber(limit)or MAX_MEMORY)+1)
  for index=first,#order do
    local record=memory[order[index]]
    if record then
      local item={};for key,value in pairs(record)do item[key]=value end
      result[#result+1]=item
    end
  end
  return result
end
return M
