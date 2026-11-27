-- Markers pinned to world positions: a small label that follows a point in the scene.
-- They are drawn on a screen overlay and re-projected every frame. World-space uGUI is
-- not rendered by this client's pipeline (probe scene\03_ground_marker, 2026-11-27), an
-- overlay is. A marker whose point is off screen or behind the camera sticks to the
-- screen edge on that side, so it also works as a direction hint.
--
--   markers.Set("owner", { { x = , y = , z = , text = "舞台 12 米", color = { r, g, b } }, ... })
--   markers.Clear("owner")
-- Each owner replaces only its own set. Colours are sRGB 0..1; the label background is
-- fixed. At most MAX markers are drawn.
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local logs=require("ext.services.logs")
local M={}
local MODULE="ext.ui.world_markers"
local ROOT_NAME="AP_LuaMod_Markers"
local MAX=24
local EDGE=48
local sets,handle,surface={},nil,nil
local warned=false
M.MAX=MAX

-- ---------------------------------------------------------------- default surface (UnityEngine)
local unity={}
local function UE()return CS.UnityEngine end
function unity.Available()
  local ok,ready=pcall(function()
    local engine=UE()
    return typeof(engine.Canvas)~=nil and typeof(engine.UI.Text)~=nil and typeof(engine.Camera)~=nil
  end)
  return ok and ready==true
end
function unity.Open()
  local engine=UE()
  local opened={pool={}}
  local root=engine.GameObject(ROOT_NAME)
  opened.root=root
  root.layer=5
  local canvas=root:AddComponent(typeof(engine.Canvas))
  canvas.renderMode=engine.RenderMode.ScreenSpaceOverlay
  canvas.sortingOrder=29990            -- under the menu window
  engine.Object.DontDestroyOnLoad(root)
  local ok,font=pcall(function()return engine.Font.CreateDynamicFontFromOSFont("Microsoft YaHei",16)end)
  if ok and font~=nil then opened.font=font;opened.owns_font=true
  else opened.font=engine.Resources.GetBuiltinResource(typeof(engine.Font),"LegacyRuntime.ttf")end
  local known,space=pcall(function()return tostring(engine.QualitySettings.activeColorSpace)end)
  opened.linear=known and space:find("Linear",1,true)~=nil
  return opened
end
function unity.Close(opened)
  local engine=UE()
  if opened.root~=nil then pcall(function()engine.Object.Destroy(opened.root)end)end
  if opened.font~=nil and opened.owns_font then pcall(function()engine.Object.Destroy(opened.font)end)end
  opened.root=nil;opened.font=nil;opened.pool={}
  return true
end
local function color_of(opened,r,g,b,a)
  local color=UE().Color(r,g,b,a or 1)
  return opened.linear and color.linear or color
end
local function slot(opened,index)
  local entry=opened.pool[index]
  if entry then return entry end
  local engine=UE()
  local object=engine.GameObject("Marker")
  object.layer=5
  local rect=object:AddComponent(typeof(engine.RectTransform))
  object.transform:SetParent(opened.root.transform,false)
  rect.anchorMin=engine.Vector2(0,0);rect.anchorMax=engine.Vector2(0,0);rect.pivot=engine.Vector2(0.5,0)
  local back=object:AddComponent(typeof(engine.UI.Image))
  back.color=color_of(opened,63/255,63/255,82/255,1);back.raycastTarget=false
  local label=engine.GameObject("Text")
  label.layer=5
  local label_rect=label:AddComponent(typeof(engine.RectTransform))
  label.transform:SetParent(object.transform,false)
  label_rect.anchorMin=engine.Vector2(0,0);label_rect.anchorMax=engine.Vector2(1,1)
  label_rect.offsetMin=engine.Vector2(0,0);label_rect.offsetMax=engine.Vector2(0,0)
  local text=label:AddComponent(typeof(engine.UI.Text))
  text.font=opened.font;text.alignment=engine.TextAnchor.MiddleCenter;text.raycastTarget=false
  entry={object=object,rect=rect,text=text,active=true}
  opened.pool[index]=entry
  return entry
end
-- markers: flat list; draws the first MAX of them.
function unity.Update(opened,markers)
  local engine=UE()
  local camera=engine.Camera.main
  local visible=camera~=nil and not camera:Equals(nil)
  local width,height=engine.Screen.width,engine.Screen.height
  local scale=math.max(1,math.min(2.5,height/1080))
  local count=visible and math.min(#markers,MAX)or 0
  for index=1,count do
    local marker=markers[index]
    local entry=slot(opened,index)
    if not entry.active then entry.object:SetActive(true);entry.active=true end
    local point=camera:WorldToScreenPoint(engine.Vector3(marker.x,marker.y,marker.z))
    local x,y=point.x,point.y
    -- off screen: the label sticks to that edge with an arrow; behind the camera it sits on
    -- the bottom edge, on the side to turn to
    local hint
    if point.z<=0 then x=width-x;y=EDGE;hint="behind"
    elseif x<EDGE then hint="left"
    elseif x>width-EDGE then hint="right" end
    local caption=tostring(marker.text or "")
    if hint=="behind" then caption=(x<width/2 and "◀ " or "")..caption..(x>=width/2 and " ▶" or "").." ▼"
    elseif hint=="left" then caption="◀ "..caption
    elseif hint=="right" then caption=caption.." ▶" end
    if entry.caption~=caption or entry.scale~=scale then
      entry.caption=caption;entry.scale=scale
      local size=math.floor(16*scale+0.5)
      entry.text.fontSize=size;entry.text.text=caption
      -- CJK glyphs are about one em wide, the rest about half
      local units=0
      for _,code in utf8.codes(caption)do units=units+(code>=0x2E80 and 1 or 0.55)end
      entry.half=math.floor(units*size+size)/2
      entry.rect.sizeDelta=engine.Vector2(entry.half*2,math.floor(size*1.7))
    end
    local margin=entry.half+8
    x=math.max(margin,math.min(width-margin,x));y=math.max(EDGE,math.min(height-EDGE*2,y))
    entry.rect.anchoredPosition=engine.Vector2(x,y)
    local tint=marker.color or{1,1,1}
    local key=tint[1]*65536+tint[2]*256+tint[3]
    if entry.tint~=key then entry.tint=key;entry.text.color=color_of(opened,tint[1],tint[2],tint[3],1)end
  end
  for index=count+1,#opened.pool do
    local entry=opened.pool[index]
    if entry.active then entry.object:SetActive(false);entry.active=false end
  end
  return count
end

-- ---------------------------------------------------------------- owners
-- nil restores the UnityEngine surface.
function M.Configure(value)
  if handle then pcall((surface or unity).Close,handle);handle=nil end
  surface=value
  return true
end
local function port()return surface or unity end
function M.Set(owner,markers)
  assert(owner~=nil,"markers need an owner")
  if type(markers)~="table" or #markers==0 then sets[owner]=nil;return true end
  local list={}
  for _,marker in ipairs(markers)do
    if type(marker)=="table" and type(marker.x)=="number" and type(marker.y)=="number" and type(marker.z)=="number" then
      list[#list+1]={x=marker.x,y=marker.y,z=marker.z,text=marker.text,color=marker.color}
    end
  end
  sets[owner]=#list>0 and list or nil
  return true
end
function M.Clear(owner)sets[owner]=nil;return true end
function M.Count()
  local total=0
  for _,list in pairs(sets)do total=total+#list end
  return total
end
local function close()
  if handle then
    local opened=handle
    handle=nil
    pcall(port().Close,opened)
  end
  return true
end
-- Takes the markers off screen without forgetting them (used while a screenshot is taken).
local suspended=false
function M.SetSuspended(value)
  suspended=value==true
  if suspended then close()end
  return true
end
local function tick()
  if suspended or next(sets)==nil then
    if handle then close()end
    return
  end
  local owners={}
  for owner in pairs(sets)do owners[#owners+1]=owner end
  table.sort(owners,function(a,b)return tostring(a)<tostring(b)end)
  local flat={}
  for _,owner in ipairs(owners)do
    for _,marker in ipairs(sets[owner])do flat[#flat+1]=marker end
  end
  local ok,err=xpcall(function()
    if not handle then
      if not port().Available()then error("这个环境里没有可用的 UnityEngine.UI",0)end
      handle=port().Open()
    end
    port().Update(handle,flat)
  end,debug.traceback)
  if not ok then
    close()
    sets={}
    if not warned then
      warned=true
      pcall(logs.Append,"warning",MODULE,"draw","场景标记无法显示，已关闭",tostring(err))
    end
  end
end
function M.GetStatus()return {open=handle~=nil,markers=M.Count()}end

listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop world marker listener",MODULE)
end)
lifecycle.AddCleanup(function()sets={};return close()end,"remove world markers",MODULE)
return M
