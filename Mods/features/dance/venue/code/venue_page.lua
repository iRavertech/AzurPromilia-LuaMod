-- Venue page (舞台): find a flat place for the cast and remember the good ones.
-- The page only reads ext.dances.venue; everything it shows in the scene is a marker.
local venue=require("ext.dances.venue")
local M={}
local MODULE="ext.dances.venue_page"

local function bearing(hero,target)
  -- where the target is, relative to the way the character faces
  local dx,dz=target.x-hero.x,target.z-hero.z
  local angle=(math.deg(math.atan(dx,dz))-hero.yaw)%360
  local names={"正前方","右前方","右边","右后方","正后方","左后方","左边","左前方"}
  return names[math.floor((angle+22.5)/45)%8+1]
end
function M.Describe()
  local status=venue.Status(require("ext.ui.feature_menu").Background())
  local lines={}
  if not status.available then
    lines[1]="舞台功能暂时不可用："..tostring(status.reason)
  else
    local hero=status.hero
    lines[1]=hero and string.format("位置：%s（%.1f, %.1f, %.1f）朝向 %d°",status.scene,hero.x,hero.y,hero.z,
      math.floor(hero.yaw+0.5))or "位置：读取中"
    lines[2]="脚下："..(status.verdict_text or "测量中")
      ..(status.routine and("　按「"..status.routine.."」的队形")or"")
    local search=status.search
    if search.state=="running" then
      lines[#lines+1]=string.format("找平地：搜索中，已到 %d 米外（查了 %d 处）",(search.ring or 0)*3,search.checked or 0)
    elseif search.state=="found" and search.spot then
      lines[#lines+1]=search.spot.distance==0 and "找平地：你脚下就是"
        or string.format("找平地：%s约 %d 米，高低差 %.2f 米",hero and bearing(hero,search.spot)or"",
          search.spot.distance,search.spot.range)
    elseif search.state=="none" then
      lines[#lines+1]="找平地：附近没有够大的平地，换个地方再试"
    end
    if status.guide then lines[#lines+1]="引导中："..status.guide.label.."（走到标记处自动结束）" end
    if status.stage_spot then
      lines[#lines+1]=status.stage and("指定舞台："..status.stage.name.."（没有当前角色的编舞在这里演出）")
        or("指定舞台暂不生效："..tostring(status.stage_reason))
    end
  end
  if status.last_message then lines[#lines+1]="最近："..status.last_message end
  local spots=venue.Spots()
  local selected=venue.Selected()
  local items={}
  for _,spot in ipairs(spots)do
    local label=spot.name.." · "..spot.scene
    if spot.distance then label=label..string.format(" · %d 米",math.floor(spot.distance+0.5))
    elseif not spot.here then label=label.." · 其他场景" end
    if spot.range then label=label..string.format(" · 高低差 %.2f",spot.range)end
    if spot.stage then label=label.." · 指定舞台" end
    items[#items+1]={id=spot.id,label=label,selected=spot.selected}
  end
  local ready=status.available==true
  local stage_here=selected~=nil and status.stage_spot==selected
  return {status=lines,items=items,item_action="select",actions={
    {id="search",label=status.search.state=="running" and "停止搜索" or "找平地",enabled=ready},
    {id="save",label="保存这里",enabled=ready},
    {id="preview",label=status.preview and "隐藏站位" or "显示站位",enabled=ready},
    {id="guide",label=status.guide and "停止引导" or "引导到选中",enabled=status.guide~=nil or(ready and selected~=nil)},
    {id="stage",label=stage_here and "取消指定舞台" or "设为指定舞台",enabled=selected~=nil},
    {id="delete",label="删除选中",enabled=selected~=nil},
  }}
end
function M.Invoke(action,argument)
  local selected=venue.Selected()
  if action=="select" then return venue.Select(argument)end
  if action=="search" then
    if venue.SearchState().state=="running" then return venue.CancelSearch()end
    return venue.StartSearch()
  end
  if action=="save" then return venue.SaveHere()end
  if action=="preview" then
    local on=not venue.Preview()
    venue.SetPreview(on)
    if on and not require("ext.dances.choreography").Selected()then
      return true,"还没有编舞：先在「编舞」页建一个，站位才会显示"
    end
    return true
  end
  if action=="guide" then
    if venue.Guide()then return venue.StopGuide()end
    if not selected then return false,"先在下面选一个舞台位置" end
    return venue.GuideTo(selected)
  end
  if not selected then return false,"先在下面选一个舞台位置" end
  if action=="stage" then
    if venue.StageSpot()==selected then return venue.SetStage(nil)end
    return venue.SetStage(selected)
  end
  if action=="delete" then return venue.Delete(selected)end
  return false,"未知操作："..tostring(action)
end
require("ext.ui.feature_menu").RegisterPage("venue",{Describe=M.Describe,Invoke=M.Invoke},MODULE)
return M
