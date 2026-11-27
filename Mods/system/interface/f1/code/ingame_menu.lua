-- In-game window of the feature menu. It follows the same show/hide flag as the
-- external panel (the ";" key, read by ext.ui.remote_panel), draws ext.ui.feature_menu's
-- snapshot through a drawing surface and turns mouse clicks into menu operations.
--
-- The surface is the only game-specific part (default: ext.ui.ugui). Anything with
--   Available() Open(w, h) Draw(handle, commands) Close(handle)
--   Pointer(handle) -> x, y, down, scroll     SetCursorFree(handle, free)  KeepCursorFree(handle)
-- can stand in for it; the tests use a recording fake. A surface that also has
--   SetShown(handle, shown)
-- keeps its window between two shows: hiding only switches it off, and the window is
-- built once in the background shortly after load, so the first key press answers at once.
-- A surface that also has
--   BlockGameInput(handle, blocked)
-- is told when the game must not see the mouse and keys (config.default.panel
-- block_game_input: "hover" while the mouse is over the window, "open", or "off").
--
-- Clicks: a page in the navigation selects it; a button runs its action; a list item is
-- armed by the first click and runs on the second click within DOUBLE_CLICK seconds.
local menu=require("ext.ui.feature_menu")
local panel=require("ext.ui.remote_panel")
local layout=require("ext.ui.menu_layout")
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local clock=require("ext.services.clock")
local logs=require("ext.services.logs")
local M={}
local MODULE="ext.ui.ingame_menu"
local REFRESH_INTERVAL=0.25
local DOUBLE_CLICK=0.5
local SCROLL_ROWS=3
local PREWARM_AFTER=1.5
-- the result of a click stays in the footer this long (a failure a little longer), then goes
local MESSAGE_SECONDS,FAILURE_SECONDS=8,15
-- Page, scroll and the last message survive the reload a click may cause.
local session=rawget(_G,"__EXT_INGAME_MENU_SESSION")
if type(session)~="table" then
  session={scroll=0}
  rawset(_G,"__EXT_INGAME_MENU_SESSION",session)
end
local surface
local handle,hits,list_box=nil,{},nil
local signature,next_refresh,max_scroll=nil,0,0
local armed_at=0
local shown=false                 -- the window exists and is on screen
local pointer,hover=nil,nil       -- where the mouse is, and which click region it is over
local loaded_at,prewarmed=nil,false
-- A surface that failed is not retried every frame, only at the next show request.
local failed_for_this_request=false
local blocking=false              -- the game's own controls are switched off for the window
local WINDOW={x=0,y=0,w=layout.Width,h=layout.Height}
local function block_mode()
  local mode=require("config.default.panel").block_game_input
  if mode=="open" or mode=="off" then return mode end
  return "hover"
end
local refused=false               -- the game said no: not asked again until the wish changes
local function set_block(drawing,wanted)
  if not drawing.BlockGameInput or not handle then blocking=false;return end
  if not wanted then refused=false end
  if wanted==blocking or(wanted and refused)then return end
  local ok,done=pcall(drawing.BlockGameInput,handle,wanted)
  if ok and done~=false then blocking=wanted
  elseif wanted then refused=true end            -- a failed release stays "blocking" and is retried
end

function M.Configure(value)
  if value~=nil then
    for _,name in ipairs({"Available","Open","Draw","Close","Pointer","SetCursorFree","KeepCursorFree"})do
      assert(type(value[name])=="function","drawing surface lacks "..name)
    end
  end
  if handle then pcall(M.Close)end
  surface=value;failed_for_this_request=false;prewarmed=false;loaded_at=nil
  return true
end
local function active_surface()
  if not surface then surface=require("ext.ui.ugui")end
  return surface
end
local function title()
  local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP")
  local key=require("config.default.panel").toggle_key
  return string.format("LuaMod %s",bootstrap and tostring(bootstrap.version)or""),
    key=="Semicolon" and "按 ; 关闭" or(type(key)=="string" and("按 "..key.." 关闭")or"")
end
local function refresh(time,force)
  next_refresh=time+REFRESH_INTERVAL
  local name,hint=title()
  -- only the page on screen is asked for its content
  local message=session.message
  if message and session.message_at and time-session.message_at>(session.message_ok and MESSAGE_SECONDS or FAILURE_SECONDS)then
    message=nil
  end
  local built=layout.Build(menu.Snapshot({current=session.page or false}),{page=session.page,scroll=session.scroll,
    armed=session.armed,message=message,message_ok=session.message_ok,title=name,hint=hint,pointer=pointer})
  hits=built.hits;list_box=built.list;max_scroll=built.max_scroll
  session.page=built.page;session.scroll=built.scroll or 0
  local current=layout.Signature(built.commands)
  if force or current~=signature then
    active_surface().Draw(handle,built.commands)
    signature=current
  end
end
function M.Close()
  if not handle then return true end
  local closing=handle
  handle=nil;hits={};signature=nil;session.armed=nil;shown=false;pointer=nil;hover=nil;blocking=false
  local ok,err=pcall(active_surface().Close,closing)
  if not ok then pcall(logs.Append,"warning",MODULE,"close","游戏内界面关闭时出错",tostring(err))end
  return true
end
local function open(time)
  local drawing=active_surface()
  if not handle then
    handle=drawing.Open(layout.Width,layout.Height)
    signature=nil
  elseif drawing.SetShown then
    drawing.SetShown(handle,true)
  end
  shown=true
  drawing.SetCursorFree(handle,true)
  refresh(time,true)
end
-- Off screen: with a surface that can keep its window the objects stay for the next show.
local function hide()
  local drawing=active_surface()
  if not handle or not drawing.SetShown then return M.Close()end
  shown=false;session.armed=nil;pointer=nil;hover=nil
  set_block(drawing,false)
  local ok,err=pcall(function()
    drawing.SetCursorFree(handle,false)
    drawing.SetShown(handle,false)
  end)
  if not ok then
    pcall(logs.Append,"warning",MODULE,"hide","游戏内界面隐藏时出错",tostring(err))
    M.Close()
  end
end
-- Builds the window once while nothing is shown, so the first show has nothing to wait for
-- (creating the canvas, the font and ~150 objects is what made the first press feel slow).
local function prewarm(time)
  prewarmed=true
  local drawing=active_surface()
  if not drawing.SetShown or not drawing.Available()then return end
  local ok,err=xpcall(function()
    handle=drawing.Open(layout.Width,layout.Height)
    signature=nil
    drawing.SetShown(handle,false)
    refresh(time,true)
  end,debug.traceback)
  if not ok then
    pcall(logs.Append,"warning",MODULE,"prewarm","游戏内界面预建失败，改为呼出时再建",tostring(err))
    M.Close()
  end
end
local function say(ok,message)
  session.message_ok=ok==true
  session.message=(ok and "✔ " or "✘ ")..(message and tostring(message)or(ok and "已执行" or "未执行"))
  session.message_at=clock.Monotonic()
end
local function act(action,time)
  if action.kind=="close" then
    panel.SetVisible(false)
    return
  end
  if action.kind=="page" then
    if session.page~=action.page then session.page=action.page;session.scroll=0;session.armed=nil end
  elseif action.kind=="invoke" then
    session.armed=nil
    say(menu.Invoke(action.page,action.action))
  elseif action.kind=="item" then
    if session.armed==action.id and time-armed_at<=DOUBLE_CLICK then
      session.armed=nil
      say(menu.Invoke(action.page,action.action,action.id))
    else
      session.armed=action.id;armed_at=time
    end
  end
  refresh(time,true)
end
local function fail(stage,err)
  failed_for_this_request=true
  pcall(logs.Append,"warning",MODULE,stage,"游戏内界面不可用，已停用到下次呼出",tostring(err))
  M.Close()
end
local function tick()
  local wanted=panel.IsVisible()
  if not wanted then
    failed_for_this_request=false
    if shown then hide()
    elseif not prewarmed then
      local time=clock.Monotonic()
      loaded_at=loaded_at or time
      if time-loaded_at>=PREWARM_AFTER then prewarm(time)end
    end
    return
  end
  if failed_for_this_request then return end
  local time=clock.Monotonic()
  if not shown then
    local ready,reason=active_surface().Available()
    if not ready then fail("open",reason or "绘制环境不可用");return end
    local ok,err=xpcall(open,debug.traceback,time)
    if not ok then fail("open",err)end
    return
  end
  local ok,err=xpcall(function()
    local drawing=active_surface()
    drawing.KeepCursorFree(handle)
    local x,y,down,scroll=drawing.Pointer(handle)
    pointer={x=x,y=y}
    local mode=block_mode()
    set_block(drawing,mode=="open" or(mode=="hover" and layout.Inside(WINDOW,x,y)))
    local _,over=layout.HitTest(hits,x,y)
    if over~=hover then
      hover=over
      if not down then refresh(time,true)end      -- the highlight follows the mouse
    end
    if scroll~=0 and max_scroll>0 and layout.Inside(list_box,x,y)then
      local target=math.max(0,math.min(max_scroll,session.scroll+(scroll>0 and -SCROLL_ROWS or SCROLL_ROWS)))
      if target~=session.scroll then session.scroll=target;refresh(time,true)end
    end
    if down then
      local action=layout.HitTest(hits,x,y)
      if action then act(action,time)end
    end
    if handle and time>=next_refresh then
      if session.armed and time-armed_at>DOUBLE_CLICK then session.armed=nil end
      refresh(time,false)
    end
  end,debug.traceback)
  if not ok then fail("draw",err)end
end

function M.GetStatus()
  local regions={}
  for index,region in ipairs(hits)do
    regions[index]={x=region.x,y=region.y,w=region.w,h=region.h,action=region.action}
  end
  return {open=shown,built=handle~=nil,failed=failed_for_this_request,page=session.page,scroll=session.scroll,
    armed=session.armed,message=session.message,message_ok=session.message_ok,hits=regions,max_scroll=max_scroll,
    game_input_blocked=blocking}
end

listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop in-game menu listener",MODULE)
end)
-- Registered after the listener, so it runs first: the window goes (and the cursor
-- state comes back) before anything else of this module is torn down.
lifecycle.AddCleanup(function()
  local drawing=surface
  M.Close()
  -- the game's controls must never stay switched off because of this window
  if drawing and drawing.ReleaseGameInput then pcall(drawing.ReleaseGameInput)end
  return true
end,"close in-game menu window",MODULE)
return M
