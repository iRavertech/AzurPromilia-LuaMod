-- Built-in management pages: runtime status and the Lua enable manager.
local menu=require("ext.ui.feature_menu")
local MODULE="ext.ui.management_pages"
local function selection()return require("ext.activation.selection")end
local HEALTH={ready="正常",fallback="应用失败，已回退到空白配置",degraded="旧功能清理未完成",stopped="已停止"}
local PHASE={ready="运行中",loading="加载中",waiting_for_host="等待游戏启动完成",cold_init_failed="启动失败",
  cleanup_failed="清理未完成",stopping="停止中"}

menu.RegisterPage("system_status",{
  Describe=function()
    local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
    local status=bootstrap and bootstrap:GetStatus()or{}
    local health=rawget(_G,"__EXT_FILE_SELECTION_HEALTH")or{}
    local applied=selection().Applied()
    local loaded=0
    for _ in pairs(applied.effective)do loaded=loaded+1 end
    local lines={
      string.format("框架 %s（第 %s 代）：%s",tostring(status.version or "?"),tostring(status.generation or "?"),
        PHASE[status.phase]or tostring(status.phase)),
      "模块状态："..(HEALTH[health.state]or tostring(health.state or "未知")),
      string.format("已启用 %d 个模块，其中手动勾选 %d 个",loaded,#applied.explicit),
    }
    if health.message then lines[#lines+1]=tostring(health.message)end
    if status.last_error then lines[#lines+1]="最近错误："..tostring(status.last_error):match("^[^\n]*")end
    -- the game interfaces the features have asked for so far (ext.services.contracts)
    local ok,rows=pcall(function()return require("ext.services.contracts").Status()end)
    if ok then
      local usable,checked,missing=0,0,{}
      for _,row in ipairs(rows)do
        if row.state~="unchecked" then checked=checked+1 end
        if row.state=="ok" then usable=usable+1 elseif row.state=="missing" then missing[#missing+1]=row.name end
      end
      lines[#lines+1]=string.format("游戏接口：登记 %d 个，已用到 %d 个，可用 %d 个",#rows,checked,usable)
      if #missing>0 then lines[#lines+1]="不可用的游戏接口："..table.concat(missing,"、")end
    end
    return {status=lines,actions={{id="reload",label="重载模块"}}}
  end,
  Invoke=function(action)
    if action=="reload" then return selection().RequestReload()end
    return false,"未知操作："..tostring(action)
  end,
},MODULE)

menu.RegisterPage("lua_manager",{
  Describe=function()
    local catalog=selection().Catalog()
    local view=selection().View()
    local items={}
    for name,entry in pairs(catalog.entries)do
      if not entry.core and not entry.retired and entry.selectable~=false then
        items[#items+1]={id=name,label=entry.label or name,detail=name,checked=view.effective[name]==true}
      end
    end
    table.sort(items,function(a,b)return a.id<b.id end)
    local lines={"双击条目切换启用状态；前置模块会自动带上"}
    local message=rawget(_G,"__EXT_LUA_MANAGER_MESSAGE")
    if message then lines[#lines+1]="上次操作："..tostring(message)end
    return {status=lines,actions={},items=items,item_action="toggle"}
  end,
  Invoke=function(action,name)
    if action~="toggle" then return false,"未知操作："..tostring(action)end
    local entry=selection().Catalog().entries[name]
    if not entry then return false,"模块不存在："..tostring(name)end
    local enabled=selection().View().effective[name]==true
    return selection().SetFile(name,not enabled)
  end,
},MODULE)

local PROBE_STATE={ready="空闲",running="运行中",saving_results="正在保存结果",disabled="未启用"}
menu.RegisterPage("probe",{
  Describe=function()
    local probe=require("ext.services.probe")
    local status=probe.Status()
    local lines={"状态："..(PROBE_STATE[status.state]or tostring(status.state))}
    if status.disabled_reason then lines[#lines+1]=tostring(status.disabled_reason)end
    if status.probe then lines[#lines+1]="当前："..tostring(status.probe).."（"..tostring(status.request_id).."）" end
    if status.last then
      lines[#lines+1]=string.format("上一个：%s → %s，%d 毫秒",tostring(status.last.probe),tostring(status.last.state),
        tonumber(status.last.duration_ms)or 0)
      if status.last.error then lines[#lines+1]=tostring(status.last.error):match("^[^\n]*")end
    end
    lines[#lines+1]="双击条目运行；结果在 data/system/services/probe/results/<id>.json"
    local items={}
    local ok,tasks=pcall(probe.Registry)
    if ok then
      for name,definition in pairs(tasks)do
        items[#items+1]={id=name,label=name,detail=type(definition)=="table" and definition.label or nil}
      end
      table.sort(items,function(a,b)return a.id<b.id end)
    else
      lines[#lines+1]="探针登记表读取失败："..tostring(tasks):match("^[^\n]*")
    end
    return {status=lines,items=items,item_action="run",
      actions={{id="cancel",label="取消当前探针",enabled=status.state=="running"}}}
  end,
  Invoke=function(action,name)
    local probe=require("ext.services.probe")
    if action=="cancel" then
      if probe.CancelActive("从面板取消")then return true end
      return false,"没有正在运行的探针"
    end
    if action~="run" then return false,"未知操作："..tostring(action)end
    local ok,id=probe.Submit({op="run",probe=name})
    if not ok then return false,id end
    return true,"已提交："..tostring(id)
  end,
},MODULE)
return {}
