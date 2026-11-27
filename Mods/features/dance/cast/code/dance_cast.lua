-- Dance entry (舞蹈控制): what the player uses to pick a dance and start / stop it.
-- It provides the menu page "dance" (shown by the panel); the same operations can also
-- be bound to hotkeys in config.default.local_dances (none by default).
-- Results are reported on the page and in the log (Mods\luamod_lua.log).
local registry=require("ext.dances.registry")
local keyboard=require("ext.utils.keyboard")
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local logs=require("ext.services.logs")
local storage=require("ext.services.storage")
local config=require("config.default.local_dances")
local M={}
local MODULE="ext.dances.dance_cast"
local SETTINGS="runtime/dance_cast.json"
local MEMBER="self"
local selected,last_message
local save_warned=false

local function say(level,text,details)
  last_message=text
  pcall(logs.Append,level,MODULE,"entry",text,details)
end
local function save()
  local ok,err=storage.WriteJson(storage.Path(SETTINGS),{schema_version=1,selected=selected})
  if ok~=true and not save_warned then
    save_warned=true
    pcall(logs.Append,"warning",MODULE,"settings","舞蹈选择未能保存",tostring(err))
  end
end
do
  local path=storage.Path(SETTINGS)
  if storage.Exists(path)then
    local value=storage.ReadJson(path,65536)
    if type(value)=="table" and value.schema_version==1 and type(value.selected)=="string" then selected=value.selected end
  end
end

function M.List()return registry.List()end
-- The selected entry; falls back to the first one when the saved choice is gone.
function M.Selected()
  local rows=registry.List()
  for _,row in ipairs(rows)do if row.key==selected then return row end end
  return rows[1]
end
function M.Select(key)
  for _,row in ipairs(registry.List())do
    if row.key==key then
      selected=key;save()
      say("info","已选择舞蹈："..row.song_name.." / "..row.name)
      return true
    end
  end
  return false,"舞蹈不存在："..tostring(key)
end
function M.SelectStep(step)
  local rows=registry.List()
  if #rows==0 then say("warning","没有可用的舞蹈包");return false,last_message end
  local current=M.Selected()
  local index=1
  for position,row in ipairs(rows)do if row.key==current.key then index=position end end
  return M.Select(rows[(index-1+step)%#rows+1].key)
end
function M.Play(key)
  -- a choreographed performance may be driving the same character
  local stage=package.loaded["ext.dances.stage"]
  if stage and stage.Active()then say("warning","编舞演出正在进行，请先停止演出");return false,last_message end
  local row
  if key then
    for _,candidate in ipairs(registry.List())do if candidate.key==key then row=candidate end end
    if not row then return false,"舞蹈不存在："..tostring(key)end
  else
    row=M.Selected()
    if not row then say("warning","没有可用的舞蹈包");return false,last_message end
  end
  local ok,why=registry.Play(row.key,MEMBER)
  if ok then say("info","开始舞蹈："..row.song_name.." / "..row.name)
  else say("warning","舞蹈未开始："..tostring(why))end
  return ok,why
end
function M.Stop()
  if registry.MemberState(MEMBER)=="idle" then return true end
  local ok,why=registry.StopMember(MEMBER)
  if not ok then say("info","正在停止舞蹈："..tostring(why))end
  return ok,why
end
function M.Toggle()
  if registry.MemberState(MEMBER)~="idle" then return M.Stop()end
  return M.Play()
end
function M.SetPaused(paused)return registry.SetPaused(MEMBER,paused)end
function M.SeekNormalized(value)return registry.SeekNormalized(MEMBER,value)end
-- Called by ext.dances.packages when a package is unloaded.
function M.PackageDetached(id)
  if selected and selected:match("^(.-):")==id then selected=nil end
  return true
end

-- ---------------------------------------------------------------- hotkeys
local handlers={
  toggle=M.Toggle,
  next=function()return M.SelectStep(1)end,
  previous=function()return M.SelectStep(-1)end,
}
local bindings={}
for action,binding in pairs(config.hotkeys or {})do
  if handlers[action]and type(binding)=="table" and type(binding.key)=="string" then
    local modifiers={}
    for _,name in ipairs(binding.modifiers or {})do if type(name)=="string" then modifiers[#modifiers+1]=name end end
    bindings[#bindings+1]={action=action,key=binding.key,modifiers=modifiers}
  end
end
-- More modifiers first, so Ctrl+F5 is not also taken as a plain F5.
table.sort(bindings,function(a,b)
  if #a.modifiers~=#b.modifiers then return #a.modifiers>#b.modifiers end
  return a.action<b.action
end)
local function describe(binding)
  local parts={}
  for _,name in ipairs(binding.modifiers)do parts[#parts+1]=name end
  parts[#parts+1]=binding.key
  return table.concat(parts,"+")
end
local function poll()
  if #bindings==0 or not keyboard.Available()then return end
  for _,binding in ipairs(bindings)do
    local code=keyboard.KeyCode[binding.key]
    if code~=nil and keyboard.GetKeyDown(code)then
      local held=true
      for _,name in ipairs(binding.modifiers)do
        if not keyboard.GetKey(keyboard.KeyCode[name])then held=false;break end
      end
      if held then
        local ok,err=xpcall(handlers[binding.action],debug.traceback)
        if not ok then say("error","舞蹈入口操作失败："..binding.action,err)end
        return
      end
    end
  end
end

function M.GetStatus()
  local rows=registry.List()
  local current=M.Selected()
  local status=registry.GetStatus()
  local keys={}
  for _,binding in ipairs(bindings)do keys[binding.action]=describe(binding)end
  return {selected=current and current.key or nil,selected_name=current and current.name or nil,
    state=registry.MemberState(MEMBER),playback=registry.GetPlayback(MEMBER),entries=#rows,
    backend_available=status.backend_available,backend_reason=status.backend_reason,
    package_errors=status.package_errors,last_message=last_message,hotkeys=keys}
end

-- ---------------------------------------------------------------- menu page
local STATE_LABEL={idle="空闲",loading="加载中",playing="播放中",paused="已暂停",stopping="正在停止"}
-- the song's camera work and music (part of the native backend; absent with another backend)
local media_module
local function media()
  if media_module==nil then
    local ok,value=pcall(require,"ext.dances.dance_media")
    media_module=ok and type(value)=="table" and value or false   -- a failed load is not retried 4 times a second
  end
  return media_module or nil
end
require("ext.ui.feature_menu").RegisterPage("dance",{
  Describe=function()
    local rows=registry.List()
    local current=M.Selected()
    local state=registry.MemberState(MEMBER)
    local available,reason=require("ext.dances.backend").Available()
    local lines={"状态："..(STATE_LABEL[state]or state)}
    if current then lines[#lines+1]="已选："..current.song_name.." / "..current.name
    else lines[#lines+1]="还没有舞蹈包（features/dance/songs 下没有登记任何歌曲）" end
    lines[#lines+1]=available and "播放后端：可用" or("播放后端：不可用（"..tostring(reason).."）")
    local stage=media()
    if stage then
      local media_status=stage.GetStatus()
      local parts={"舞蹈镜头："..(media_status.camera and "开" or "关"),"音乐："..(media_status.music and "开" or "关")}
      if media_status.lead then
        if media_status.camera_active then parts[#parts+1]="镜头已接管画面"
        elseif media_status.camera_refused then parts[#parts+1]="相机被"..tostring(media_status.camera_refused).."占用" end
        if media_status.music_state=="playing" then parts[#parts+1]="音乐播放中"
        elseif media_status.music_state=="failed" then parts[#parts+1]="没有音乐（"..tostring(media_status.music_reason).."）" end
      end
      lines[#lines+1]=table.concat(parts," · ")
    end
    if last_message then lines[#lines+1]="最近："..last_message end
    local items={}
    for _,row in ipairs(rows)do
      local entry=registry.GetEntry(row.key)
      local declaration=entry and entry.declaration or {}
      local extras={}
      local face=declaration.face~=nil
      for _,part in ipairs(type(declaration.parts)=="table" and declaration.parts or {})do face=face or part.face~=nil end
      if face then extras[#extras+1]="表情" end
      if declaration.camera then extras[#extras+1]="镜头" end
      if declaration.music then extras[#extras+1]="音乐" end
      items[#items+1]={id=row.key,label=row.song_name.." / "..row.name,selected=current~=nil and row.key==current.key,
        detail=#extras>0 and table.concat(extras,"·")or nil}
    end
    local media_settings=stage and stage.Settings()or {}
    return {status=lines,items=items,item_action="select",actions={
      {id="toggle",label=state=="idle" and "播放" or "停止",enabled=#rows>0,group="播放"},
      {id="previous",label="上一个",enabled=#rows>1,group="播放"},
      {id="next",label="下一个",enabled=#rows>1,group="播放"},
      {id="camera",label=media_settings.camera and "舞蹈镜头：开" or "舞蹈镜头：关",enabled=stage~=nil,group="伴随",
        active=media_settings.camera==true},
      {id="music",label=media_settings.music and "音乐：开" or "音乐：关",enabled=stage~=nil,group="伴随",
        active=media_settings.music==true},
    }}
  end,
  Invoke=function(action,argument)
    if action=="toggle" then return M.Toggle()end
    if action=="next" then return M.SelectStep(1)end
    if action=="previous" then return M.SelectStep(-1)end
    if action=="select" then return M.Select(argument)end
    if action=="camera" or action=="music" then
      local stage=media()
      if not stage then return false,"舞蹈镜头和音乐模块不可用" end
      local now=stage.Settings()
      if action=="camera" then return stage.SetCamera(not now.camera)end
      return stage.SetMusic(not now.music)
    end
    return false,"未知操作："..tostring(action)
  end,
},MODULE)

registry.AddStopListener(MODULE,function(member,_,reason)
  if member~=MEMBER then return end
  say("info",reason=="finished" and "舞蹈结束" or reason=="failed" and "舞蹈中断" or "舞蹈已停止")
end)
lifecycle.AddCleanup(function()registry.RemoveStopListener(MODULE);return true end,"remove dance entry stop listener",MODULE)
listener.New(beat.Update,poll,function(stop)
  lifecycle.AddCleanup(stop,"stop dance entry hotkeys",MODULE)
end)

do
  local status=M.GetStatus()
  local keys={}
  for _,binding in ipairs(bindings)do keys[#keys+1]=describe(binding).."="..binding.action end
  table.sort(keys)
  say("info",string.format("舞蹈入口就绪：%d 个动作；%s",status.entries,
    status.backend_available and "播放后端可用" or("播放后端不可用（"..tostring(status.backend_reason).."）")),
    #keys>0 and("热键："..table.concat(keys,"，"))or "未绑定热键，请在面板的舞蹈页操作")
end
return M
