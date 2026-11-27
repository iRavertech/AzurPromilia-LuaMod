-- Venue finder (找舞台): is the ground here flat enough for the cast, where is the nearest
-- flat spot, and where were the good spots found earlier.
--
-- Everything here is read-only towards the game: it measures the ground with physics
-- queries and shows markers; it never moves the player. Getting to a spot is walking.
--   Survey()      flatness of the ground around a point (height range over 13 samples)
--   StartSearch() scans rings around the hero, a few rays per frame, for the nearest spot
--                 whose height range is within SEARCH_LIMIT; the result gets a guide marker
--   spots         saved places ("舞台 N"), per scene, with a guide marker on request
--   stage         one saved spot can be the place where casts WITHOUT the player perform
--   Placements()  world placements of a routine, each dancer on the ground under them
--
-- The game is read through one provider (ext.dances.world):
--   { Available(), Hero() -> {x,y,z,yaw}, Scene() -> name, Ground(x,y,z) -> height | nil }
local storage=require("ext.services.storage")
local logs=require("ext.services.logs")
local json=require("ext.utils.json")
local clock=require("ext.services.clock")
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local markers=require("ext.ui.world_markers")
local choreography=require("ext.dances.choreography")
local M={}
local MODULE="ext.dances.venue"
local SETTINGS="runtime/dance_venues.json"
local MAX_SPOTS=24
local FLAT,FAIR=0.15,0.4           -- height range in metres: flat / usable
local SEARCH_LIMIT=0.25
local RING_STEP,RINGS=3,12         -- candidates every 3 m, out to 36 m
local MAX_CLIMB=8                  -- a spot this much higher or lower than the hero is not offered
local RAYS_PER_TICK=16
local STAGE_RANGE=40
local ARRIVE=1.2
local GUIDE_COLOR,SLOT_COLOR={0.45,1,0.85},{1,0.9,0.5}
M.FLAT,M.FAIR,M.STAGE_RANGE=FLAT,FAIR,STAGE_RANGE

local world,world_error
local state={spots={},selected=nil,stage=nil,next_id=1,loaded=false}
local search={state="idle"}
local guide,preview=nil,false
local survey,survey_at,viewed_at,markers_at=nil,-1,-1,-1
local last_message
local save_warned=false

local function finite(value)return type(value)=="number" and value==value and math.abs(value)<math.huge end
local function now()return clock.Monotonic()end
local function say(level,text)
  last_message=text
  pcall(logs.Append,level,MODULE,"venue",text)
end
-- nil detaches the provider (the default one is looked up again).
function M.Configure(value)world=value;world_error=nil;return true end
local function provider()
  if world then return world end
  local ok,value=pcall(require,"ext.dances.world")
  if ok and type(value)=="table" then world=value;return world end
  world_error="读取场景的模块不可用："..tostring(value)
  return nil
end
function M.Available()
  local source=provider()
  if not source then return false,world_error end
  local ok,ready,reason=pcall(source.Available)
  if not ok then return false,tostring(ready)end
  if ready~=true then return false,reason or "还没有进入场景" end
  return true
end
local function hero()
  local source=provider()
  if not source then return nil,world_error end
  local ok,value,reason=pcall(source.Hero)
  if ok and type(value)=="table" and finite(value.x)and finite(value.y)and finite(value.z)and finite(value.yaw)then
    return value
  end
  return nil,ok and reason or tostring(value)
end
local function scene()
  local source=provider()
  if not source then return "?" end
  local ok,name=pcall(source.Scene)
  return ok and type(name)=="string" and name or "?"
end
-- Ground height at (x, z) near height y, or nil.
function M.Ground(x,y,z)
  local source=provider()
  if not source then return nil end
  local ok,height=pcall(source.Ground,x,y,z)
  if ok and finite(height)then return height end
  return nil
end
local function distance(a,b)
  local dx,dz=a.x-b.x,a.z-b.z
  return math.sqrt(dx*dx+dz*dz)
end

-- ---------------------------------------------------------------- flatness
-- How much room the cast needs: the radius around the stage centre that should be flat.
function M.Radius()
  local routine=choreography.Selected()
  if not routine or #routine.slots<2 then return 2,nil end
  local positions=choreography.Positions(routine)
  local cx,cz=0,0
  for _,position in ipairs(positions)do cx=cx+position.x;cz=cz+position.z end
  cx,cz=cx/#positions,cz/#positions
  local reach=0
  for _,position in ipairs(positions)do
    reach=math.max(reach,math.sqrt((position.x-cx)^2+(position.z-cz)^2))
  end
  return math.max(1.5,math.min(6,reach+0.6)),routine.name
end
local RING={{1,0},{0.7071,0.7071},{0,1},{-0.7071,0.7071},{-1,0},{-0.7071,-0.7071},{0,-1},{0.7071,-0.7071}}
local INNER={{0.5,0},{0,0.5},{-0.5,0},{0,-0.5}}
-- Samples the ground around centre = {x,y,z}. `limit` stops early once the height range
-- exceeds it (the search uses that). -> { center, range, low, high, samples, missing, rays }
function M.Survey(centre,radius,limit)
  local result={samples=0,missing=0,rays=1,radius=radius}
  local middle=M.Ground(centre.x,centre.y,centre.z)
  result.center=middle
  if not middle then result.missing=1;return result end
  local low,high=middle,middle
  result.samples=1
  local function sample(offset)
    result.rays=result.rays+1
    local height=M.Ground(centre.x+offset[1]*radius,middle,centre.z+offset[2]*radius)
    if not height then result.missing=result.missing+1;return false end
    result.samples=result.samples+1
    if height<low then low=height end
    if height>high then high=height end
    return true
  end
  for _,offsets in ipairs({RING,INNER})do
    for _,offset in ipairs(offsets)do
      local found=sample(offset)
      if limit and(not found or high-low>limit)then
        result.low,result.high,result.range=low,high,high-low
        result.stopped=true
        return result
      end
    end
  end
  result.low,result.high,result.range=low,high,high-low
  return result
end
-- "flat" | "fair" | "rough" | "unknown", and a sentence for the page.
function M.Verdict(value)
  if type(value)~="table" or not value.center then return "unknown","脚下没有检测到地面" end
  if value.missing>0 then
    return "rough",string.format("周围 %.1f 米内有 %d 处没有地面（悬空或落差很大）",value.radius,value.missing)
  end
  if value.range<=FLAT then return "flat",string.format("平整（%.1f 米范围内高低差 %.2f 米）",value.radius,value.range)end
  if value.range<=FAIR then return "fair",string.format("基本平整（%.1f 米范围内高低差 %.2f 米）",value.radius,value.range)end
  return "rough",string.format("不平（%.1f 米范围内高低差 %.2f 米，可能有坡或障碍物）",value.radius,value.range)
end

-- ---------------------------------------------------------------- search
function M.StartSearch()
  local ready,reason=M.Available()
  if not ready then return false,reason end
  local origin,why=hero()
  if not origin then return false,why end
  search={state="running",origin=origin,radius=(M.Radius()),ring=0,index=0,count=1,checked=0,rays=0}
  say("info","开始在附近找平地")
  return true
end
function M.CancelSearch()
  if search.state=="running" then search={state="idle"};say("info","已取消找平地")end
  return true
end
local function candidate(origin,ring,index,count)
  if ring==0 then return {x=origin.x,y=origin.y,z=origin.z}end
  local angle=2*math.pi*index/count
  return {x=origin.x+math.sin(angle)*ring*RING_STEP,y=origin.y,z=origin.z+math.cos(angle)*ring*RING_STEP}
end
local function advance_search()
  local budget=RAYS_PER_TICK
  while budget>0 and search.state=="running" do
    local point=candidate(search.origin,search.ring,search.index,search.count)
    local result=M.Survey(point,search.radius,SEARCH_LIMIT)
    budget=budget-result.rays
    search.rays=search.rays+result.rays;search.checked=search.checked+1
    if result.center and not result.stopped and result.missing==0 and result.range<=SEARCH_LIMIT
      and math.abs(result.center-search.origin.y)<=MAX_CLIMB then
      if not search.best or result.range<search.best.range then
        search.best={x=point.x,y=result.center,z=point.z,range=result.range,distance=search.ring*RING_STEP}
      end
    end
    search.index=search.index+1
    if search.index>=search.count then
      if search.best then
        local spot=search.best
        search={state="found",spot=spot,checked=search.checked,rays=search.rays}
        if spot.distance==0 then
          say("info",string.format("你脚下就是平地（高低差 %.2f 米）",spot.range))
        else
          guide={x=spot.x,y=spot.y,z=spot.z,label="平地"}
          say("info",string.format("找到平地：距离 %d 米，高低差 %.2f 米，跟着标记走过去",spot.distance,spot.range))
        end
      elseif search.ring>=RINGS then
        search={state="none",checked=search.checked,rays=search.rays}
        say("warning",string.format("附近 %d 米内没有找到够大的平地",RINGS*RING_STEP))
      else
        search.ring=search.ring+1;search.index=0;search.count=search.ring*8
      end
    end
  end
end
function M.SearchState()
  local copy={state=search.state,checked=search.checked,ring=search.ring}
  if search.spot then
    copy.spot={x=search.spot.x,y=search.spot.y,z=search.spot.z,range=search.spot.range,distance=search.spot.distance}
  end
  if search.state=="running" then copy.progress=math.min(1,search.ring/RINGS)end
  return copy
end

-- ---------------------------------------------------------------- saved spots
local function sanitize(value)
  if type(value)~="table" or type(value.id)~="string" or not value.id:match("^v%d+$")then return nil end
  if not(finite(value.x)and finite(value.y)and finite(value.z))then return nil end
  return {id=value.id,name=type(value.name)=="string" and value.name~="" and #value.name<=96 and value.name or value.id,
    scene=type(value.scene)=="string" and #value.scene<=128 and value.scene or "?",
    x=value.x,y=value.y,z=value.z,yaw=finite(value.yaw)and value.yaw%360 or 0,
    range=finite(value.range)and value.range or nil}
end
local function load()
  if state.loaded then return end
  state.loaded=true
  local path=storage.Path(SETTINGS)
  if not storage.Exists(path)then return end
  local value=storage.ReadJson(path,262144)
  if type(value)~="table" or value.schema_version~=1 then
    pcall(logs.Append,"warning",MODULE,"settings","舞台存档无法识别，已忽略（文件保留）")
    return
  end
  local seen={}
  for _,row in ipairs(type(value.spots)=="table" and value.spots or {})do
    local spot=sanitize(row)
    if spot and not seen[spot.id]and #state.spots<MAX_SPOTS then
      seen[spot.id]=true
      state.spots[#state.spots+1]=spot
      state.next_id=math.max(state.next_id,tonumber(spot.id:match("%d+"))+1)
    end
  end
  if type(value.selected)=="string" and seen[value.selected]then state.selected=value.selected end
  if type(value.stage)=="string" and seen[value.stage]then state.stage=value.stage end
end
local function save()
  local spots=json.array({})
  for index,spot in ipairs(state.spots)do
    spots[index]={id=spot.id,name=spot.name,scene=spot.scene,x=spot.x,y=spot.y,z=spot.z,yaw=spot.yaw,range=spot.range}
  end
  local ok,err=storage.WriteJson(storage.Path(SETTINGS),{schema_version=1,selected=state.selected,stage=state.stage,spots=spots})
  if ok~=true and not save_warned then
    save_warned=true
    pcall(logs.Append,"warning",MODULE,"settings","舞台位置未能保存",tostring(err))
  end
end
local function find(id)
  load()
  for index,spot in ipairs(state.spots)do if spot.id==id then return spot,index end end
end
-- Saved spots; in the current scene each one carries its distance from the hero.
function M.Spots()
  load()
  local here,current=hero(),scene()
  local rows={}
  for index,spot in ipairs(state.spots)do
    local row={id=spot.id,name=spot.name,scene=spot.scene,x=spot.x,y=spot.y,z=spot.z,yaw=spot.yaw,range=spot.range,
      selected=spot.id==state.selected,stage=spot.id==state.stage,here=spot.scene==current}
    if here and row.here then row.distance=distance(here,spot)end
    rows[index]=row
  end
  return rows
end
function M.Selected()
  load()
  return state.selected and find(state.selected)and state.selected or nil
end
function M.Select(id)
  if not find(id)then return false,"舞台位置不存在："..tostring(id)end
  state.selected=id;save()
  return true
end
function M.SaveHere()
  load()
  local ready,reason=M.Available()
  if not ready then return false,reason end
  if #state.spots>=MAX_SPOTS then return false,"舞台位置已达上限（"..MAX_SPOTS.."）" end
  local here,why=hero()
  if not here then return false,why end
  local measured=M.Survey(here,(M.Radius()))
  local spot={id="v"..state.next_id,name="舞台 "..state.next_id,scene=scene(),x=here.x,y=measured.center or here.y,
    z=here.z,yaw=here.yaw%360,range=measured.missing==0 and measured.range or nil}
  state.next_id=state.next_id+1
  state.spots[#state.spots+1]=spot
  state.selected=spot.id;save()
  say("info","已保存："..spot.name.."（"..select(2,M.Verdict(measured)).."）")
  return true,spot.id
end
function M.Delete(id)
  local _,index=find(id)
  if not index then return false,"舞台位置不存在："..tostring(id)end
  table.remove(state.spots,index)
  if state.stage==id then state.stage=nil end
  if guide and guide.spot==id then guide=nil end
  if state.selected==id then
    local neighbour=state.spots[math.min(index,#state.spots)]
    state.selected=neighbour and neighbour.id or nil
  end
  save()
  return true
end

-- ---------------------------------------------------------------- guide, stage, preview
function M.GuideTo(id)
  local spot=find(id)
  if not spot then return false,"舞台位置不存在："..tostring(id)end
  if spot.scene~=scene()then return false,"这个位置在另一个场景（"..spot.scene.."）" end
  guide={x=spot.x,y=spot.y,z=spot.z,label=spot.name,spot=spot.id}
  markers_at=-1
  return true
end
function M.StopGuide()guide=nil;markers_at=-1;return true end
function M.Guide()return guide and {x=guide.x,y=guide.y,z=guide.z,label=guide.label,spot=guide.spot}or nil end
-- nil clears it.
function M.SetStage(id)
  if id~=nil and not find(id)then return false,"舞台位置不存在："..tostring(id)end
  state.stage=id;save()
  return true
end
function M.StageSpot()
  load()
  return state.stage and find(state.stage)and state.stage or nil
end
-- The fixed stage for casts without the player: { x, y, z, yaw }, or nil and why it does
-- not apply right now (none chosen, another scene, too far away to be seen).
function M.Stage()
  load()
  local spot=state.stage and find(state.stage)
  if not spot then return nil,"没有指定舞台" end
  if spot.scene~=scene()then return nil,spot.name.." 在另一个场景" end
  local here=hero()
  if not here then return nil,"找不到当前角色" end
  local away=distance(here,spot)
  if away>STAGE_RANGE then return nil,string.format("%s 太远（%d 米），这次在你面前演出",spot.name,math.floor(away))end
  return {x=spot.x,y=spot.y,z=spot.z,yaw=spot.yaw,name=spot.name}
end
-- World placements of a routine around `anchor`, every dancer on the ground under them.
-- The second result names the fixed stage when one was used.
function M.Placements(routine,anchor)
  local fixed=M.Stage()
  local placements=choreography.Place(routine,anchor,fixed)
  local used=false
  for _,placement in ipairs(placements)do
    if placement.on_stage then used=true end
    if placement.actor~=choreography.PLAYER then
      local ground=M.Ground(placement.x,placement.y,placement.z)
      if ground then placement.y=ground end
    end
  end
  return placements,used and fixed and fixed.name or nil
end
function M.SetPreview(enabled)preview=enabled==true;markers_at=-1;return true end
function M.Preview()return preview end

-- ---------------------------------------------------------------- tick
local function refresh_markers(here)
  if guide then
    local away=here and distance(here,guide)or nil
    if away and away<=ARRIVE then
      say("info","已到达："..guide.label)
      guide=nil
    end
  end
  if guide then
    local away=here and distance(here,guide)
    markers.Set(MODULE..".guide",{{x=guide.x,y=guide.y+0.3,z=guide.z,color=GUIDE_COLOR,
      text=away and string.format("%s %d 米",guide.label,math.floor(away+0.5))or guide.label}})
  else
    markers.Clear(MODULE..".guide")
  end
  local routine=preview and choreography.Selected()
  if routine and here and #routine.slots>0 then
    local ok,placements=pcall(M.Placements,routine,here)
    local list={}
    for _,placement in ipairs(ok and placements or {})do
      list[#list+1]={x=placement.x,y=placement.y+0.1,z=placement.z,color=SLOT_COLOR,
        text=placement.index.." "..tostring(placement.actor_name or placement.actor)}
    end
    markers.Set(MODULE..".formation",list)
  else
    markers.Clear(MODULE..".formation")
  end
end
local function tick()
  local time=now()
  local watching=time-viewed_at<1.5
  if search.state~="running" and not guide and not preview and not watching then
    if markers_at~=-2 then markers.Clear(MODULE..".guide");markers.Clear(MODULE..".formation");markers_at=-2 end
    return
  end
  if search.state=="running" then
    local ok,err=xpcall(advance_search,debug.traceback)
    if not ok then
      search={state="idle"}
      say("warning","找平地时出错，已停止")
      pcall(logs.Append,"warning",MODULE,"search","找平地失败",tostring(err))
    end
  end
  local here
  if watching and time-survey_at>=0.5 then
    survey_at=time
    here=hero()
    survey=here and M.Survey(here,(M.Radius()))or nil
  end
  if time-markers_at>=0.2 or markers_at<0 then
    markers_at=time
    refresh_markers(here or hero())
  end
end

-- What the page shows. Unless `background` is true, calling it marks the page as being
-- looked at, which keeps the flatness reading fresh.
function M.Status(background)
  if not background then viewed_at=now()end
  local ready,reason=M.Available()
  local here=ready and hero()or nil
  local kind,text
  if survey then kind,text=M.Verdict(survey)end
  local stage,stage_reason=M.Stage()
  return {available=ready,reason=reason,hero=here,scene=ready and scene()or nil,radius=(M.Radius()),
    routine=select(2,M.Radius()),verdict=kind,verdict_text=text,search=M.SearchState(),guide=M.Guide(),
    stage_spot=M.StageSpot(),stage=stage,stage_reason=stage_reason,preview=preview,last_message=last_message}
end

listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop venue listener",MODULE)
end)
lifecycle.AddCleanup(function()
  guide=nil;preview=false;search={state="idle"}
  markers.Clear(MODULE..".guide");markers.Clear(MODULE..".formation")
  return true
end,"remove venue markers",MODULE)
return M
