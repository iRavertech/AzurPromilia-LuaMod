-- Choreography (编舞) data: who dances which part of which dance, and where they stand.
-- Pure data and math; it never touches the game. The stage (ext.dances.stage) turns a
-- routine into running dance sessions.
--
-- routine = {
--   id = "r3", name = "编舞 3",
--   entry = "<song>:<action>",       -- registry entry key; nil until a dance is chosen
--   formation = "line", spacing = 1.5,
--   slots = { {                       -- 1..MAX_SLOTS dancers, in stage order
--     actor = "player" | "<roster id>", actor_name = "显示名",
--     part = 1,                       -- which part of a multi-part dance this dancer performs
--     custom = false, x = 0, z = 0,   -- custom = true: x/z (metres, x right, z forward) replace the formation
--     facing = 0,                     -- extra yaw in degrees
--     delay = 0,                      -- seconds this dancer starts after the others (canon)
--   } } }
--
-- Positions are relative to the stage. Place() turns them into world placements around an
-- anchor (the player): with the player in the cast the stage is laid out so that the
-- player's slot is exactly where the player stands (the player is never moved); without
-- the player the cast performs in front of the player, facing them.
local storage=require("ext.services.storage")
local logs=require("ext.services.logs")
local json=require("ext.utils.json")
local M={}
local MODULE="ext.dances.choreography"
local SETTINGS="runtime/dance_routines.json"
local MAX_ROUTINES,MAX_SLOTS=32,12
local MIN_SPACING,MAX_SPACING=0.6,5
local MAX_OFFSET,MAX_DELAY=20,30
local WATCH_DISTANCE=4
M.MAX_SLOTS=MAX_SLOTS
M.PLAYER="player"

local FORMATIONS={
  {id="line",name="一字横排"},
  {id="rows",name="前后两排"},
  {id="wedge",name="人字形"},
  {id="arc",name="弧形"},
  {id="column",name="纵队"},
  -- for group dances whose parts carry their own places: everybody starts from one point
  {id="origin",name="动作自带走位"},
}
local formation_names={}
for _,row in ipairs(FORMATIONS)do formation_names[row.id]=row.name end
function M.Formations()
  local rows={}
  for index,row in ipairs(FORMATIONS)do rows[index]={id=row.id,name=row.name}end
  return rows
end
function M.FormationName(id)return formation_names[id]or tostring(id)end

local function finite(value)return type(value)=="number" and value==value and math.abs(value)<math.huge end
local function clamp(value,low,high)return math.max(low,math.min(high,value))end
local function round(value,step)return math.floor(value/step+0.5)*step end

-- Stage positions of `count` dancers: { {x=, z=}, ... }, centred on x, front row at z = 0.
function M.Layout(formation,count,spacing)
  assert(type(count)=="number" and count>=0 and count==math.floor(count),"dancer count is invalid")
  spacing=clamp(finite(spacing)and spacing or 1.5,MIN_SPACING,MAX_SPACING)
  local rows={}
  if formation=="origin" then
    for index=1,count do rows[index]={x=0,z=0}end
  elseif formation=="rows" and count>2 then
    local front=math.ceil(count/2)
    local back=count-front
    for index=1,front do rows[index]={x=(index-(front+1)/2)*spacing,z=0}end
    for index=1,back do rows[front+index]={x=(index-(back+1)/2)*spacing,z=-spacing}end
  elseif formation=="wedge" then
    -- centre in front, the others alternately left and right, each pair one step back
    for index=1,count do
      local step=math.floor(index/2)
      local side=(index%2==0)and -1 or 1
      rows[index]={x=index==1 and 0 or side*step*spacing*0.8,z=-step*spacing*0.6}
    end
  elseif formation=="arc" and count>1 then
    -- a shallow arc that opens towards the audience: the ends stand further forward
    local half=(count-1)/2
    for index=1,count do
      local offset=index-1-half
      rows[index]={x=offset*spacing,z=-(1-(offset/half)^2)*spacing*0.6*math.min(1,half)}
    end
  elseif formation=="column" then
    for index=1,count do rows[index]={x=0,z=-(index-1)*spacing}end
  else
    for index=1,count do rows[index]={x=(index-(count+1)/2)*spacing,z=0}end
  end
  return rows
end

-- ---------------------------------------------------------------- store
local state={routines={},selected=nil,next_id=1,loaded=false}
local save_warned=false
local function sanitize_slot(value)
  if type(value)~="table" or type(value.actor)~="string" or value.actor=="" or #value.actor>96 then return nil end
  return {actor=value.actor,
    actor_name=type(value.actor_name)=="string" and #value.actor_name<=96 and value.actor_name or nil,
    part=finite(value.part)and clamp(math.floor(value.part),1,64)or 1,
    custom=value.custom==true,
    x=finite(value.x)and clamp(value.x,-MAX_OFFSET,MAX_OFFSET)or 0,
    z=finite(value.z)and clamp(value.z,-MAX_OFFSET,MAX_OFFSET)or 0,
    facing=finite(value.facing)and value.facing%360 or 0,
    delay=finite(value.delay)and clamp(value.delay,0,MAX_DELAY)or 0}
end
local function sanitize(value)
  if type(value)~="table" or type(value.id)~="string" or not value.id:match("^r%d+$")then return nil end
  local routine={id=value.id,
    name=type(value.name)=="string" and value.name~="" and #value.name<=96 and value.name or value.id,
    entry=type(value.entry)=="string" and value.entry~="" and #value.entry<=200 and value.entry or nil,
    formation=formation_names[value.formation]and value.formation or "line",
    spacing=finite(value.spacing)and clamp(value.spacing,MIN_SPACING,MAX_SPACING)or 1.5,
    slots={}}
  for _,slot in ipairs(type(value.slots)=="table" and value.slots or {})do
    local clean=sanitize_slot(slot)
    if clean and #routine.slots<MAX_SLOTS then routine.slots[#routine.slots+1]=clean end
  end
  return routine
end
local function load()
  if state.loaded then return end
  state.loaded=true
  local path=storage.Path(SETTINGS)
  if not storage.Exists(path)then return end
  local value=storage.ReadJson(path,1048576)
  if type(value)~="table" or value.schema_version~=1 then
    pcall(logs.Append,"warning",MODULE,"settings","编舞存档无法识别，已忽略（文件保留）")
    return
  end
  local seen={}
  for _,row in ipairs(type(value.routines)=="table" and value.routines or {})do
    local routine=sanitize(row)
    if routine and not seen[routine.id]and #state.routines<MAX_ROUTINES then
      seen[routine.id]=true
      state.routines[#state.routines+1]=routine
      state.next_id=math.max(state.next_id,tonumber(routine.id:match("%d+"))+1)
    end
  end
  if type(value.selected)=="string" and seen[value.selected]then state.selected=value.selected end
end
local function save()
  local routines=json.array({})
  for index,routine in ipairs(state.routines)do
    local slots=json.array({})
    for position,slot in ipairs(routine.slots)do
      slots[position]={actor=slot.actor,actor_name=slot.actor_name,part=slot.part,custom=slot.custom,
        x=slot.x,z=slot.z,facing=slot.facing,delay=slot.delay}
    end
    routines[index]={id=routine.id,name=routine.name,entry=routine.entry,formation=routine.formation,
      spacing=routine.spacing,slots=slots}
  end
  local ok,err=storage.WriteJson(storage.Path(SETTINGS),{schema_version=1,selected=state.selected,routines=routines})
  if ok~=true and not save_warned then
    save_warned=true
    pcall(logs.Append,"warning",MODULE,"settings","编舞未能保存",tostring(err))
  end
  return ok==true
end
local function find(id)
  load()
  for index,routine in ipairs(state.routines)do if routine.id==id then return routine,index end end
end
local function copy_slot(slot)
  return {actor=slot.actor,actor_name=slot.actor_name,part=slot.part,custom=slot.custom,x=slot.x,z=slot.z,
    facing=slot.facing,delay=slot.delay}
end
local function copy(routine)
  local slots={}
  for index,slot in ipairs(routine.slots)do slots[index]=copy_slot(slot)end
  return {id=routine.id,name=routine.name,entry=routine.entry,formation=routine.formation,spacing=routine.spacing,
    slots=slots}
end

-- ---------------------------------------------------------------- queries
function M.List()
  load()
  local rows={}
  for index,routine in ipairs(state.routines)do rows[index]=copy(routine)end
  return rows
end
function M.Get(id)
  local routine=find(id)
  return routine and copy(routine)or nil
end
-- The selected routine; falls back to the first one.
function M.Selected()
  load()
  local routine=state.selected and find(state.selected)or state.routines[1]
  return routine and copy(routine)or nil
end
function M.Select(id)
  if not find(id)then return false,"编舞不存在："..tostring(id)end
  state.selected=id;save()
  return true
end

-- Stage position of every slot: the formation, or the slot's own x/z when customised.
function M.Positions(routine)
  local layout=M.Layout(routine.formation,#routine.slots,routine.spacing)
  local rows={}
  for index,slot in ipairs(routine.slots)do
    rows[index]=slot.custom and {x=slot.x,z=slot.z}or layout[index]
  end
  return rows
end

-- World placements for a performance around `anchor` = { x, y, z, yaw } (yaw in degrees,
-- 0 = +z, clockwise seen from above, as in Unity).
-- `fixed` = { x, y, z, yaw } is an optional stage chosen beforehand; it is used only for a
-- cast without the player (the player's own slot always stays under the player), and
-- the cast then faces along its yaw.
function M.Place(routine,anchor,fixed)
  assert(type(routine)=="table" and type(routine.slots)=="table","routine is invalid")
  assert(type(anchor)=="table" and finite(anchor.x)and finite(anchor.y)and finite(anchor.z)and finite(anchor.yaw),
    "stage anchor is invalid")
  assert(fixed==nil or(type(fixed)=="table" and finite(fixed.x)and finite(fixed.y)and finite(fixed.z)
    and finite(fixed.yaw)),"fixed stage is invalid")
  local positions=M.Positions(routine)
  local reference
  for index,slot in ipairs(routine.slots)do
    if slot.actor==M.PLAYER then reference=positions[index];break end
  end
  local yaw,origin_x,origin_z,height=anchor.yaw,anchor.x,anchor.z,anchor.y
  local on_stage=false
  local function axes(angle)
    local radians=math.rad(angle)
    return math.sin(radians),math.cos(radians)       -- forward = (sin, cos); right = (cos, -sin)
  end
  local forward_x,forward_z=axes(yaw)
  if reference then
    -- the player's slot lands on the player
    origin_x=anchor.x-(forward_z*reference.x+forward_x*reference.z)
    origin_z=anchor.z-(-forward_x*reference.x+forward_z*reference.z)
  elseif fixed then
    origin_x,origin_z,height,yaw=fixed.x,fixed.z,fixed.y,fixed.yaw%360
    forward_x,forward_z=axes(yaw)
    on_stage=true
  else
    -- a show for the player: in front of them, facing back
    local front=0
    for _,position in ipairs(positions)do front=math.max(front,position.z)end
    origin_x=anchor.x+forward_x*(WATCH_DISTANCE+front)
    origin_z=anchor.z+forward_z*(WATCH_DISTANCE+front)
    yaw=(yaw+180)%360
    forward_x,forward_z=axes(yaw)
  end
  local placements={}
  for index,slot in ipairs(routine.slots)do
    local position=positions[index]
    placements[index]={index=index,actor=slot.actor,actor_name=slot.actor_name,part=slot.part,delay=slot.delay,
      x=origin_x+forward_z*position.x+forward_x*position.z,y=height,
      z=origin_z-forward_x*position.x+forward_z*position.z,
      yaw=(yaw+slot.facing)%360,stage_x=position.x,stage_z=position.z,on_stage=on_stage}
  end
  return placements
end

-- nil when the routine can be performed, otherwise why not. `parts` is the number of
-- parts of the chosen dance (1 for a solo dance).
function M.Problem(routine,parts)
  if type(routine)~="table" then return "编舞不存在" end
  if not routine.entry then return "还没有选择舞蹈" end
  if #routine.slots==0 then return "还没有安排角色" end
  local seen={}
  for index,slot in ipairs(routine.slots)do
    if seen[slot.actor]then return string.format("第 %d 位和第 %d 位是同一个角色",seen[slot.actor],index)end
    seen[slot.actor]=index
    if parts and slot.part>parts then return string.format("第 %d 位的分段超出了这支舞的 %d 个分段",index,parts)end
  end
  return nil
end

-- ---------------------------------------------------------------- edits
local function edit(id,change)
  local routine=find(id)
  if not routine then return false,"编舞不存在："..tostring(id)end
  local ok,why=change(routine)
  if ok==false then return false,why end
  save()
  return true,why
end
local function slot_of(routine,index)
  local slot=routine.slots[index]
  if not slot then return nil,"没有第 "..tostring(index).." 位" end
  return slot
end
function M.Create(entry)
  load()
  if #state.routines>=MAX_ROUTINES then return false,"编舞数量已达上限（"..MAX_ROUTINES.."）" end
  local id="r"..state.next_id
  local routine={id=id,name="编舞 "..state.next_id,entry=type(entry)=="string" and entry or nil,
    formation="line",spacing=1.5,slots={{actor=M.PLAYER,actor_name="当前角色",part=1,custom=false,x=0,z=0,facing=0,delay=0}}}
  state.next_id=state.next_id+1
  state.routines[#state.routines+1]=routine
  state.selected=id;save()
  return true,id
end
function M.Duplicate(id)
  local source=find(id)
  if not source then return false,"编舞不存在："..tostring(id)end
  if #state.routines>=MAX_ROUTINES then return false,"编舞数量已达上限（"..MAX_ROUTINES.."）" end
  local routine=copy(source)
  routine.id="r"..state.next_id
  routine.name=source.name.." 副本"
  state.next_id=state.next_id+1
  state.routines[#state.routines+1]=routine
  state.selected=routine.id;save()
  return true,routine.id
end
function M.Delete(id)
  local _,index=find(id)
  if not index then return false,"编舞不存在："..tostring(id)end
  table.remove(state.routines,index)
  if state.selected==id then
    local neighbour=state.routines[math.min(index,#state.routines)]
    state.selected=neighbour and neighbour.id or nil
  end
  save()
  return true
end
function M.SetEntry(id,entry)
  return edit(id,function(routine)
    if type(entry)~="string" or entry=="" then return false,"舞蹈无效" end
    routine.entry=entry
  end)
end
function M.SetFormation(id,formation)
  return edit(id,function(routine)
    if not formation_names[formation]then return false,"队形不存在："..tostring(formation)end
    routine.formation=formation
    for _,slot in ipairs(routine.slots)do slot.custom=false;slot.x=0;slot.z=0 end
  end)
end
function M.NextFormation(id)
  local routine=find(id)
  if not routine then return false,"编舞不存在："..tostring(id)end
  local current=1
  for index,row in ipairs(FORMATIONS)do if row.id==routine.formation then current=index end end
  return M.SetFormation(id,FORMATIONS[current%#FORMATIONS+1].id)
end
function M.AdjustSpacing(id,delta)
  return edit(id,function(routine)
    routine.spacing=clamp(round(routine.spacing+delta,0.1),MIN_SPACING,MAX_SPACING)
  end)
end
function M.AddSlot(id,actor,actor_name,parts)
  return edit(id,function(routine)
    if type(actor)~="string" or actor=="" then return false,"角色无效" end
    if #routine.slots>=MAX_SLOTS then return false,"最多 "..MAX_SLOTS.." 位" end
    for index,slot in ipairs(routine.slots)do
      if slot.actor==actor then return false,"这个角色已经在第 "..index.." 位" end
    end
    local count=#routine.slots
    routine.slots[count+1]={actor=actor,actor_name=actor_name,custom=false,x=0,z=0,facing=0,delay=0,
      part=(type(parts)=="number" and parts>=1)and(count%parts+1)or 1}
  end)
end
function M.RemoveSlot(id,index)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    table.remove(routine.slots,index)
  end)
end
function M.MoveSlot(id,index,step)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    local target=index+step
    if target<1 or target>#routine.slots then return false,"已经在边上了" end
    routine.slots[index],routine.slots[target]=routine.slots[target],routine.slots[index]
    return true,target
  end)
end
function M.SetSlotActor(id,index,actor,actor_name)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    if type(actor)~="string" or actor=="" then return false,"角色无效" end
    for position,other in ipairs(routine.slots)do
      if position~=index and other.actor==actor then return false,"这个角色已经在第 "..position.." 位" end
    end
    slot.actor=actor;slot.actor_name=actor_name
  end)
end
function M.SetSlotPart(id,index,part)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    if not finite(part)or part<1 or part>64 then return false,"分段无效" end
    slot.part=math.floor(part)
  end)
end
-- Moves one dancer off the formation grid; the first nudge starts from the formation spot.
function M.NudgeSlot(id,index,dx,dz)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    if not slot.custom then
      local position=M.Positions(routine)[index]
      slot.custom=true;slot.x=position.x;slot.z=position.z
    end
    slot.x=clamp(round(slot.x+dx,0.05),-MAX_OFFSET,MAX_OFFSET)
    slot.z=clamp(round(slot.z+dz,0.05),-MAX_OFFSET,MAX_OFFSET)
  end)
end
function M.ResetSlotPosition(id,index)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    slot.custom=false;slot.x=0;slot.z=0;slot.facing=0
  end)
end
function M.TurnSlot(id,index,degrees)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    slot.facing=(slot.facing+degrees)%360
  end)
end
function M.AdjustSlotDelay(id,index,delta)
  return edit(id,function(routine)
    local slot,why=slot_of(routine,index)
    if not slot then return false,why end
    slot.delay=clamp(round(slot.delay+delta,0.05),0,MAX_DELAY)
  end)
end
return M
