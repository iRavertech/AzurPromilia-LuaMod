-- Drawing surface on the game's own uGUI (through xLua): one overlay canvas, one window,
-- rectangles (optionally with rounded corners) and text. This is the only file of the
-- menu that touches UnityEngine.
-- Verified in the client with the probes in LuaMod\probes\scripts\ui\ and \input\:
-- GameObject / Canvas / Image / legacy UI.Text with an OS font all work, Chinese renders;
-- in the open world the game re-captures the cursor every frame, so the cursor is freed
-- through the game's own switch (InputManager.SetCameraFollowMouse, what holding Alt does).
--
-- A handle is { root, window, content, scale, x, y, width, height, font, cursor, pool }.
-- Window-local coordinates: UI units, origin top-left, y down (see ext.ui.menu_layout).
--
-- Draw() reuses the objects of the previous frame: command i updates object i when the
-- kind is the same, and only what changed is written. A refresh that changes a few texts
-- costs a few property writes instead of rebuilding ~150 objects.
local M={}
local MODULE="ext.ui.ugui"
local function logs()return require("ext.services.logs")end
local ROOT_NAME="AP_LuaMod_Menu"
local MARGIN_X,MARGIN_Y=40,70
local ROUND_TEXTURE=16            -- corner radius of the generated sprite, in texels
local function UE()return CS.UnityEngine end

function M.Available()
  local ok,ready=pcall(function()
    local engine=UE()
    return typeof(engine.GameObject)~=nil and typeof(engine.Canvas)~=nil and typeof(engine.UI.Text)~=nil
      and typeof(engine.UI.Image)~=nil
  end)
  if ok and ready then return true end
  return false,"这个环境里没有可用的 UnityEngine.UI"
end
function M.ScreenSize()
  local engine=UE()
  return engine.Screen.width,engine.Screen.height
end

local function place(rect,x,y,w,h)
  local engine=UE()
  rect.anchoredPosition=engine.Vector2(x,-y);rect.sizeDelta=engine.Vector2(w,h)
end
local function child(name,parent,x,y,w,h)
  local engine=UE()
  local object=engine.GameObject(name)
  object.layer=5
  local rect=object:AddComponent(typeof(engine.RectTransform))
  object.transform:SetParent(parent.transform,false)
  rect.anchorMin=engine.Vector2(0,1);rect.anchorMax=engine.Vector2(0,1);rect.pivot=engine.Vector2(0,1)
  place(rect,x,y,w,h)
  return object,rect
end
-- Layout colours are authored as sRGB. This client renders in linear space and does not
-- convert UI vertex colours, so they are converted here (otherwise everything looks
-- washed out: 0.10 showed up as 0.35 on screen). Dark values survive only at a few
-- levels; the palette in ext.ui.menu_layout is chosen on them.
local function color_of(value,linear)
  local color=UE().Color(value[1],value[2],value[3],value[4]or 1)
  if linear then return color.linear end
  return color
end
local function color_key(value)
  return value[1]*1000003+value[2]*10007+value[3]*101+(value[4]or 1)
end
local function load_font()
  local engine=UE()
  local ok,font=pcall(function()return engine.Font.CreateDynamicFontFromOSFont("Microsoft YaHei",16)end)
  if ok and font~=nil then return font,true end
  return engine.Resources.GetBuiltinResource(typeof(engine.Font),"LegacyRuntime.ttf"),false
end
-- A white disc quarter in every corner, nine-sliced: one sprite gives every rounded
-- rectangle of the menu. Returns sprite, texture or nil when the client cannot build it
-- (rectangles then simply stay square).
local function make_round_sprite()
  local engine=UE()
  local radius=ROUND_TEXTURE
  local size=radius*2+2
  local texture=engine.Texture2D(size,size,engine.TextureFormat.RGBA32,false)
  texture.wrapMode=engine.TextureWrapMode.Clamp
  texture.filterMode=engine.FilterMode.Bilinear
  for y=0,size-1 do
    for x=0,size-1 do
      -- distance from the nearest corner circle's centre, in texel centres
      local cx=x<radius and radius or(x>=size-radius and size-radius or x+0.5)
      local cy=y<radius and radius or(y>=size-radius and size-radius or y+0.5)
      local distance=math.sqrt((x+0.5-cx)^2+(y+0.5-cy)^2)
      local alpha=math.max(0,math.min(1,radius-distance+0.5))
      texture:SetPixel(x,y,engine.Color(1,1,1,alpha))
    end
  end
  texture:Apply()
  local sprite=engine.Sprite.Create(texture,engine.Rect(0,0,size,size),engine.Vector2(0.5,0.5),100,0,
    engine.SpriteMeshType.FullRect,engine.Vector4(radius,radius,radius,radius))
  return sprite,texture
end

function M.Open(width,height)
  local engine=UE()
  local screen_w,screen_h=M.ScreenSize()
  local scale=math.max(1,math.min(2.5,screen_h/1080))
  -- keep the whole window on screen on small resolutions
  scale=math.min(scale,(screen_w-20)/(width+MARGIN_X),(screen_h-20)/(height+MARGIN_Y))
  local handle={scale=scale,x=MARGIN_X,y=MARGIN_Y,width=width,height=height,pool={},shown=true}
  local built,err=xpcall(function()
    local root=engine.GameObject(ROOT_NAME)
    handle.root=root
    root.layer=5
    local canvas=root:AddComponent(typeof(engine.Canvas))
    canvas.renderMode=engine.RenderMode.ScreenSpaceOverlay
    canvas.sortingOrder=30000
    local scaler=root:AddComponent(typeof(engine.UI.CanvasScaler))
    scaler.scaleFactor=scale
    root:AddComponent(typeof(engine.UI.GraphicRaycaster))
    engine.Object.DontDestroyOnLoad(root)
    -- the window background takes the raycasts, so game buttons behind it are not clicked
    handle.window=child("Window",root,handle.x,handle.y,width,height)
    local blocker=handle.window:AddComponent(typeof(engine.UI.Image))
    blocker.color=engine.Color(0,0,0,0);blocker.raycastTarget=true
    handle.content=child("Content",handle.window,0,0,width,height)
    handle.font,handle.owns_font=load_font()
    local known,space=pcall(function()return tostring(engine.QualitySettings.activeColorSpace)end)
    handle.linear=known and space:find("Linear",1,true)~=nil
    local rounded,sprite,texture=pcall(make_round_sprite)
    if rounded and sprite~=nil then handle.round=sprite;handle.round_texture=texture end
    handle.anchors={left=engine.TextAnchor.MiddleLeft,center=engine.TextAnchor.MiddleCenter,
      right=engine.TextAnchor.MiddleRight,wrap=engine.HorizontalWrapMode.Wrap,
      truncate=engine.VerticalWrapMode.Truncate,sliced=engine.UI.Image.Type.Sliced,simple=engine.UI.Image.Type.Simple}
  end,debug.traceback)
  if not built then
    M.Close(handle)
    error(err,0)
  end
  return handle
end

local function make(handle,command,index)
  local engine=UE()
  local object,rect=child(command.kind,handle.content,command.x,command.y,command.w,command.h)
  object.transform:SetSiblingIndex(index-1)
  local entry={object=object,rect=rect,kind=command.kind,x=command.x,y=command.y,w=command.w,h=command.h,active=true}
  if command.kind=="rect" then
    entry.image=object:AddComponent(typeof(engine.UI.Image))
    entry.image.raycastTarget=false
  else
    entry.text=object:AddComponent(typeof(engine.UI.Text))
    entry.text.font=handle.font
    entry.text.horizontalOverflow=handle.anchors.wrap;entry.text.verticalOverflow=handle.anchors.truncate
    entry.text.raycastTarget=false
  end
  return entry
end
function M.Draw(handle,commands)
  local engine=UE()
  local pool=handle.pool
  for index,command in ipairs(commands)do
    local entry=pool[index]
    if entry and entry.kind~=command.kind then
      engine.Object.Destroy(entry.object)
      entry=nil
    end
    if not entry then
      entry=make(handle,command,index)
      pool[index]=entry
    else
      if not entry.active then entry.object:SetActive(true);entry.active=true end
      if entry.x~=command.x or entry.y~=command.y or entry.w~=command.w or entry.h~=command.h then
        place(entry.rect,command.x,command.y,command.w,command.h)
        entry.x,entry.y,entry.w,entry.h=command.x,command.y,command.w,command.h
      end
    end
    local tint=color_key(command.color)
    if command.kind=="rect" then
      if entry.tint~=tint then entry.tint=tint;entry.image.color=color_of(command.color,handle.linear)end
      local radius=handle.round and command.radius or nil
      if entry.radius~=radius then
        entry.radius=radius
        if radius then
          entry.image.sprite=handle.round
          entry.image.type=handle.anchors.sliced
          entry.image.pixelsPerUnitMultiplier=ROUND_TEXTURE/radius
        else
          entry.image.sprite=nil
          entry.image.type=handle.anchors.simple
        end
      end
    else
      if entry.tint~=tint then entry.tint=tint;entry.text.color=color_of(command.color,handle.linear)end
      if entry.size~=command.size then entry.size=command.size;entry.text.fontSize=command.size end
      if entry.align~=command.align then
        entry.align=command.align
        entry.text.alignment=handle.anchors[command.align]or handle.anchors.left
      end
      if entry.caption~=command.text then entry.caption=command.text;entry.text.text=command.text end
    end
  end
  for index=#commands+1,#pool do
    local entry=pool[index]
    if entry.active then entry.object:SetActive(false);entry.active=false end
  end
end
-- Hides or shows the whole window without rebuilding it.
function M.SetShown(handle,shown)
  shown=shown==true
  if handle.root~=nil and handle.shown~=shown then
    handle.root:SetActive(shown)
    handle.shown=shown
  end
  return true
end
function M.Close(handle)
  local engine=UE()
  if handle.input_block and not M.BlockGameInput(handle,false)then M.ReleaseGameInput()end
  M.SetCursorFree(handle,false)
  if handle.root~=nil then pcall(function()engine.Object.Destroy(handle.root)end)end
  if handle.font~=nil and handle.owns_font then pcall(function()engine.Object.Destroy(handle.font)end)end
  if handle.round~=nil then pcall(function()engine.Object.Destroy(handle.round)end)end
  if handle.round_texture~=nil then pcall(function()engine.Object.Destroy(handle.round_texture)end)end
  handle.root=nil;handle.window=nil;handle.content=nil;handle.font=nil;handle.round=nil;handle.round_texture=nil
  handle.pool={}
  return true
end
-- Mouse in window-local units, whether the left button went down since the last call,
-- wheel steps. The caller does not run every frame, so the click is an edge of the
-- held state (GetMouseButtonDown alone is true for one frame and was often missed).
function M.Pointer(handle)
  local engine=UE()
  local position=engine.Input.mousePosition
  local _,screen_h=M.ScreenSize()
  local x=position.x/handle.scale-handle.x
  local y=(screen_h-position.y)/handle.scale-handle.y
  local held=engine.Input.GetMouseButton(0)==true
  local down=(held or engine.Input.GetMouseButtonDown(0)==true)and not handle.button_held
  handle.button_held=held
  local scroll=0
  local ok,delta=pcall(function()return engine.Input.mouseScrollDelta.y end)
  if ok and type(delta)=="number" then scroll=delta end
  return x,y,down,scroll
end
-- While the window is open the cursor has to be free; the previous state comes back on close.
-- In the open world the game owns the cursor: it is asked to let go (and to stop turning
-- the camera with the mouse) through its own switch, and asked to take it back on close.
-- Where the cursor was already free (a game page is open) nothing is switched.
local function contracts()return require("ext.services.contracts")end
local function game_follow_mouse(follow)
  return pcall(function()contracts().Require("input.mouse").SetCameraFollowMouse(follow)end)
end
function M.SetCursorFree(handle,free)
  local engine=UE()
  if free then
    if not handle.cursor then
      local saved={lock=engine.Cursor.lockState,visible=engine.Cursor.visible}
      saved.captured=saved.lock~=engine.CursorLockMode.None or saved.visible~=true
      if saved.captured then saved.game=game_follow_mouse(false)end
      handle.cursor=saved
    end
    engine.Cursor.lockState=engine.CursorLockMode.None
    engine.Cursor.visible=true
  elseif handle.cursor then
    local saved=handle.cursor
    handle.cursor=nil
    if saved.game then
      game_follow_mouse(true)        -- the game captures the cursor again by itself
    else
      pcall(function()engine.Cursor.lockState=saved.lock;engine.Cursor.visible=saved.visible end)
    end
  end
end
-- A click on the window must not also reach the game (in the open world a left click is an
-- attack). The game's controls are switched off through ext.services.input_block, which
-- other features (the free camera) share: the window holds it under its handle and lets go
-- of its own hold only, so leaving the window never hands the controls back while another
-- feature still needs them off.
local function input_block()return require("ext.services.input_block")end
local block_owners={}             -- handles that hold the switch
function M.BlockGameInput(handle,blocked)
  blocked=blocked==true
  if blocked==(handle.input_block~=nil)then return true end
  if blocked then
    local ok,why=input_block().Hold(handle)
    if not ok then
      if not handle.block_warned then
        handle.block_warned=true
        pcall(logs().Append,"warning",MODULE,"block","无法暂停游戏操作，菜单上的点击可能会传到游戏",tostring(why))
      end
      return false,tostring(why)
    end
    handle.input_block=true;block_owners[handle]=true
    return true
  end
  local ok,why=input_block().Release(handle)
  if not ok then
    -- kept, so the next call (every tick while the window says "not blocked") tries again
    pcall(logs().Append,"warning",MODULE,"block","恢复游戏操作时出错，会继续重试",tostring(why))
    return false,tostring(why)
  end
  handle.input_block=nil;block_owners[handle]=nil
  return true
end
function M.GameInputBlocked(handle)return handle.input_block~=nil end
-- Last resort when the window is gone: lets go of every hold a window of this surface has.
function M.ReleaseGameInput()
  local all=true
  for owner in pairs(block_owners)do
    if input_block().Release(owner)then block_owners[owner]=nil;owner.input_block=nil else all=false end
  end
  return all
end
function M.KeepCursorFree(handle)
  if not handle.cursor then return end
  local engine=UE()
  if engine.Cursor.visible~=true or engine.Cursor.lockState~=engine.CursorLockMode.None then
    -- something took the cursor back (a page closed, focus returned): ask again
    handle.cursor.game=game_follow_mouse(false)
    engine.Cursor.lockState=engine.CursorLockMode.None
    engine.Cursor.visible=true
  end
end
return M
