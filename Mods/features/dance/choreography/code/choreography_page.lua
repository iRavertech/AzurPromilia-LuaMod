-- Choreography page (编舞): the menu page where routines are built and performed.
-- One page with several views, because the menu has no text input and no dialogs:
--   list        the routines; perform / edit / new / copy / delete
--   edit        one routine: its dance, formation and dancers
--   slot        one dancer: character, part, position, facing, delay
--   pick_dance  choose the dance of the routine
--   pick_actor  choose a character (to add, or to replace the dancer of a slot)
local choreography=require("ext.dances.choreography")
local stage=require("ext.dances.stage")
local actors=require("ext.dances.actors")
local registry=require("ext.dances.registry")
local M={}
local MODULE="ext.dances.choreography_page"
local STEP,TURN,DELAY=0.25,15,0.25
local view={mode="list",routine=nil,slot=1,pick="add"}
local PHASE={idle="未演出",gathering="角色上场中",performing="演出中",clearing="收场中"}

local function duration_text(seconds)
  seconds=math.floor((tonumber(seconds)or 0)+0.5)
  return string.format("%d:%02d",seconds//60,seconds%60)
end
local function entry_row(key)
  if not key then return nil end
  for _,row in ipairs(registry.List())do if row.key==key then return row end end
  return nil
end
local function dance_text(key)
  if not key then return "未选择" end
  local row=entry_row(key)
  if not row then return key.."（舞蹈包未加载）" end
  return row.song_name.." / "..row.name
end
local function actor_text(slot)
  return actors.Name(slot.actor)or slot.actor_name or slot.actor
end
local function stage_line()
  local status=stage.GetStatus()
  local text="演出："..(PHASE[status.phase]or status.phase)
  if status.phase~="idle" then
    text=text.."（"..tostring(status.routine_name).."）"
    if status.playback then
      text=text.." "..duration_text(status.playback.time).." / "..duration_text(status.playback.duration)
    end
    if status.paused then text=text.." 已暂停" end
    if status.phase=="clearing" and status.waiting then text=text.."："..tostring(status.waiting)end
  end
  return text
end
local function play_action(routine)
  local active=stage.Active()
  return {id="play",label=active and "停止演出" or "演出",
    enabled=active or(routine~=nil and stage.Problem(routine)==nil)}
end
-- The routine the edit views work on; drops back to the list when it is gone.
local function current()
  local routine=view.routine and choreography.Get(view.routine)
  if not routine then view.mode="list";view.routine=nil;return nil end
  if view.slot>#routine.slots then view.slot=math.max(1,#routine.slots)end
  return routine
end

-- The song's camera work and music (ext.dances.dance_media, part of the native backend):
-- the same two switches as on the dance page, so a performance can be set up from here.
local media_module
local function media()
  if media_module==nil then
    local ok,value=pcall(require,"ext.dances.dance_media")
    media_module=ok and type(value)=="table" and value or false
  end
  return media_module or nil
end
local function media_actions(actions)
  local stage_media=media()
  if not stage_media then return actions end
  local now=stage_media.Settings()
  for _,action in ipairs(actions)do action.group=action.group or "编舞" end
  actions[#actions+1]={id="camera",label=now.camera and "舞蹈镜头：开" or "舞蹈镜头：关",group="伴随",active=now.camera==true}
  actions[#actions+1]={id="music",label=now.music and "音乐：开" or "音乐：关",group="伴随",active=now.music==true}
  return actions
end

-- ---------------------------------------------------------------- views
local function describe_list()
  local routines=choreography.List()
  local selected=choreography.Selected()
  local lines={string.format("编舞：%d 个",#routines),stage_line()}
  if selected then
    lines[#lines+1]=string.format("已选：%s · %s · %d 位 · %s",selected.name,dance_text(selected.entry),
      #selected.slots,choreography.FormationName(selected.formation))
    local problem=stage.Problem(selected)
    if problem and not stage.Active()then lines[#lines+1]="暂时不能演出："..problem end
  else
    lines[#lines+1]="还没有编舞，点「新建」开始"
  end
  local status=stage.GetStatus()
  if status.last_message then lines[#lines+1]="最近："..status.last_message end
  local items={}
  for _,routine in ipairs(routines)do
    items[#items+1]={id=routine.id,selected=selected~=nil and routine.id==selected.id,
      label=string.format("%s — %s — %d 位",routine.name,dance_text(routine.entry),#routine.slots)}
  end
  return {status=lines,items=items,item_action="select",actions=media_actions({
    play_action(selected),
    {id="edit",label="编辑",enabled=selected~=nil},
    {id="new",label="新建"},
    {id="copy",label="复制",enabled=selected~=nil},
    {id="delete",label="删除",enabled=selected~=nil and stage.ActiveRoutine()~=selected.id},
  })}
end
local function describe_edit(routine)
  local parts=stage.Parts(routine.entry)
  local names=stage.PartNames(routine.entry)
  local lines={routine.name,
    "舞蹈："..dance_text(routine.entry)..(routine.entry and string.format("（%d 个分段）",parts)or""),
    string.format("队形：%s · 间距 %.1f 米",choreography.FormationName(routine.formation),routine.spacing),
    stage_line()}
  local problem=stage.Problem(routine)
  if problem and not stage.Active()then lines[#lines+1]="暂时不能演出："..problem end
  local positions=choreography.Positions(routine)
  local items={}
  for index,slot in ipairs(routine.slots)do
    local label=string.format("%d · %s · %s · 站位 (%.2f, %.2f)%s",index,actor_text(slot),
      names[slot.part]or("分段 "..slot.part),positions[index].x,positions[index].z,slot.custom and " 自定义" or "")
    if slot.delay>0 then label=label..string.format(" · 延迟 %.2f 秒",slot.delay)end
    items[#items+1]={id=tostring(index),label=label}
  end
  return {status=lines,items=items,item_action="slot",actions={
    {id="back",label="返回"},
    {id="dance",label="选舞蹈"},
    {id="add",label="加角色",enabled=#routine.slots<choreography.MAX_SLOTS},
    {id="formation",label="换队形"},
    {id="closer",label="间距 −"},
    {id="wider",label="间距 +"},
    play_action(routine),
  }}
end
local function describe_slot(routine)
  local slot=routine.slots[view.slot]
  if not slot then view.mode="edit";return describe_edit(routine)end
  local parts=stage.Parts(routine.entry)
  local names=stage.PartNames(routine.entry)
  local position=choreography.Positions(routine)[view.slot]
  local lines={string.format("%s · 第 %d 位（共 %d 位）",routine.name,view.slot,#routine.slots),
    "角色："..actor_text(slot),
    string.format("分段：%d / %d（%s）",slot.part,parts,names[slot.part]or"超出范围"),
    string.format("站位：右 %.2f 米，前 %.2f 米（%s）",position.x,position.z,slot.custom and "自定义" or "跟随队形"),
    string.format("朝向：%+d° · 延迟：%.2f 秒",math.floor(slot.facing>180 and slot.facing-360 or slot.facing),slot.delay),
    "站位以舞台为准：有当前角色时，舞台会对齐到当前角色所在的位置"}
  return {status=lines,items={},actions={
    {id="back",label="返回"},
    {id="actor",label="换角色"},
    {id="part",label="下一分段",enabled=parts>1},
    {id="left",label="← 左"},{id="right",label="右 →"},{id="forward",label="↑ 前"},{id="backward",label="↓ 后"},
    {id="turn_left",label="左转"},{id="turn_right",label="右转"},
    {id="later",label="延迟 +"},{id="sooner",label="延迟 −",enabled=slot.delay>0},
    {id="reset",label="回到队形",enabled=slot.custom or slot.facing~=0},
    {id="earlier",label="排前一位",enabled=view.slot>1},
    {id="next",label="排后一位",enabled=view.slot<#routine.slots},
    {id="remove",label="移除"},
  }}
end
local function describe_pick_dance(routine)
  local items={}
  for _,row in ipairs(registry.List())do
    items[#items+1]={id=row.key,selected=row.key==routine.entry,
      label=string.format("%s / %s · %d 个分段 · %s",row.song_name,row.name,stage.Parts(row.key),duration_text(row.duration))}
  end
  local lines={routine.name.." · 选择舞蹈","当前："..dance_text(routine.entry)}
  if #items==0 then lines[#lines+1]="还没有舞蹈包（features/dance/songs 下没有登记任何歌曲）" end
  return {status=lines,items=items,item_action="choose_dance",actions={{id="back",label="返回"}}}
end
local function describe_pick_actor(routine)
  local used={}
  for index,slot in ipairs(routine.slots)do
    if not(view.pick=="replace" and index==view.slot)then used[slot.actor]=true end
  end
  local items={}
  for _,row in ipairs(actors.Roster())do
    if not used[row.id]then
      items[#items+1]={id=row.id,label=row.group and(row.name.."（"..row.group.."）")or row.name}
    end
  end
  local lines={routine.name..(view.pick=="replace" and string.format(" · 更换第 %d 位的角色",view.slot)or" · 加一位角色")}
  local ready,reason=actors.Available()
  if not ready then lines[#lines+1]="角色列表不完整："..tostring(reason)end
  if #items==0 then lines[#lines+1]="没有可选的角色了" end
  return {status=lines,items=items,item_action="choose_actor",actions={{id="back",label="返回"}}}
end

-- ---------------------------------------------------------------- operations
local function invoke_list(action,argument)
  local selected=choreography.Selected()
  if action=="select" then return choreography.Select(argument)end
  if action=="camera" or action=="music" then
    local stage_media=media()
    if not stage_media then return false,"舞蹈镜头和音乐模块不可用" end
    local now=stage_media.Settings()
    if action=="camera" then return stage_media.SetCamera(not now.camera)end
    return stage_media.SetMusic(not now.music)
  end
  if action=="new" then
    local rows=registry.List()
    local ok,id=choreography.Create(rows[1]and rows[1].key or nil)
    if not ok then return false,id end
    view.mode="edit";view.routine=id;view.slot=1
    return true,"已新建，接着选舞蹈、加角色"
  end
  if not selected then return false,"还没有编舞" end
  if action=="play" then return stage.Toggle(selected.id)end
  if action=="edit" then view.mode="edit";view.routine=selected.id;view.slot=1;return true end
  if action=="copy" then return choreography.Duplicate(selected.id)end
  if action=="delete" then
    if stage.ActiveRoutine()==selected.id then return false,"这个编舞正在演出" end
    return choreography.Delete(selected.id)
  end
  return false,"未知操作："..tostring(action)
end
local function invoke_edit(routine,action,argument)
  if action=="back" then view.mode="list";return true end
  if action=="dance" then view.mode="pick_dance";return true end
  if action=="add" then view.mode="pick_actor";view.pick="add";return true end
  if action=="formation" then return choreography.NextFormation(routine.id)end
  if action=="closer" then return choreography.AdjustSpacing(routine.id,-0.1)end
  if action=="wider" then return choreography.AdjustSpacing(routine.id,0.1)end
  if action=="play" then return stage.Toggle(routine.id)end
  if action=="slot" then
    local index=math.tointeger(tonumber(argument))
    if not index or not routine.slots[index]then return false,"没有这一位" end
    view.slot=index;view.mode="slot"
    return true
  end
  return false,"未知操作："..tostring(action)
end
local function invoke_slot(routine,action)
  local id,index=routine.id,view.slot
  if action=="back" then view.mode="edit";return true end
  if action=="actor" then view.mode="pick_actor";view.pick="replace";return true end
  if action=="part" then
    return choreography.SetSlotPart(id,index,routine.slots[index].part%stage.Parts(routine.entry)+1)
  end
  if action=="left" then return choreography.NudgeSlot(id,index,-STEP,0)end
  if action=="right" then return choreography.NudgeSlot(id,index,STEP,0)end
  if action=="forward" then return choreography.NudgeSlot(id,index,0,STEP)end
  if action=="backward" then return choreography.NudgeSlot(id,index,0,-STEP)end
  if action=="turn_left" then return choreography.TurnSlot(id,index,-TURN)end
  if action=="turn_right" then return choreography.TurnSlot(id,index,TURN)end
  if action=="later" then return choreography.AdjustSlotDelay(id,index,DELAY)end
  if action=="sooner" then return choreography.AdjustSlotDelay(id,index,-DELAY)end
  if action=="reset" then return choreography.ResetSlotPosition(id,index)end
  if action=="earlier" or action=="next" then
    local ok,target=choreography.MoveSlot(id,index,action=="earlier" and -1 or 1)
    if not ok then return false,target end
    view.slot=target
    return true
  end
  if action=="remove" then
    local ok,why=choreography.RemoveSlot(id,index)
    if not ok then return false,why end
    view.mode="edit"
    return true
  end
  return false,"未知操作："..tostring(action)
end
local function invoke_pick_dance(routine,action,argument)
  if action=="back" then view.mode="edit";return true end
  if action=="choose_dance" then
    if not registry.GetEntry(argument)then return false,"舞蹈不存在："..tostring(argument)end
    local ok,why=choreography.SetEntry(routine.id,argument)
    if not ok then return false,why end
    view.mode="edit"
    return true
  end
  return false,"未知操作："..tostring(action)
end
local function invoke_pick_actor(routine,action,argument)
  local back=view.pick=="replace" and "slot" or "edit"
  if action=="back" then view.mode=back;return true end
  if action=="choose_actor" then
    local name=actors.Name(argument)
    if not name then return false,"角色不存在："..tostring(argument)end
    local ok,why
    if view.pick=="replace" then ok,why=choreography.SetSlotActor(routine.id,view.slot,argument,name)
    else ok,why=choreography.AddSlot(routine.id,argument,name,stage.Parts(routine.entry))end
    if not ok then return false,why end
    view.mode=back
    return true
  end
  return false,"未知操作："..tostring(action)
end

function M.View()return {mode=view.mode,routine=view.routine,slot=view.slot,pick=view.pick}end
function M.Describe()
  if view.mode=="list" then return describe_list()end
  local routine=current()
  if not routine then return describe_list()end
  if view.mode=="slot" then return describe_slot(routine)end
  if view.mode=="pick_dance" then return describe_pick_dance(routine)end
  if view.mode=="pick_actor" then return describe_pick_actor(routine)end
  return describe_edit(routine)
end
function M.Invoke(action,argument)
  if view.mode=="list" then return invoke_list(action,argument)end
  local routine=current()
  if not routine then return false,"这个编舞已经不存在" end
  -- a performance works on the routine as it was when it started
  if stage.ActiveRoutine()==routine.id and action~="back" and action~="play" and action~="slot" then
    return false,"这个编舞正在演出，停止后再修改"
  end
  if view.mode=="slot" then return invoke_slot(routine,action)end
  if view.mode=="pick_dance" then return invoke_pick_dance(routine,action,argument)end
  if view.mode=="pick_actor" then return invoke_pick_actor(routine,action,argument)end
  return invoke_edit(routine,action,argument)
end
require("ext.ui.feature_menu").RegisterPage("choreography",{Describe=M.Describe,Invoke=M.Invoke},MODULE)
return M
