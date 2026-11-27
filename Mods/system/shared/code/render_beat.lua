-- A callback on every RENDERED frame, for things that have to move smoothly.
--
-- The framework tick (beat.Update) is driven by the loader: at most ~60 calls a second,
-- in practice fewer (its 16 ms throttle meets the 15.6 ms Windows timer), and not in step
-- with rendering. A pose written there stays on screen for two or three frames, which on a
-- dancing stand-in looks like a low frame rate. Unity raises Application.onBeforeRender once
-- per frame, after LateUpdate and before drawing; this module hands one Lua function to it
-- and fans it out.
--
--   render_beat.Add(owner, fn)   fn() runs every frame from now on (one function per owner)
--   render_beat.Remove(owner)
--   render_beat.Running()        true while Unity is calling us - otherwise use the tick
--   render_beat.Has(owner)       whether that owner listens
-- The panel bridge keeps one listener on for good (ext.ui.remote_panel: it keeps the
-- framework's tick alive), so the event normally stays joined.
--
-- The event is joined only while somebody listens, and left again when the last listener
-- goes or the module is unloaded. If the client's xLua cannot turn a Lua function into a
-- UnityAction, Running() stays false and nothing else changes; joining is retried at most
-- every RETRY seconds. A listener that throws is dropped (one log line, not one per frame).
local lifecycle=require("ext.utils.lifecycle")
local logs=require("ext.services.logs")
local clock=require("ext.services.clock")
local M={}
local MODULE="ext.utils.render_beat"
local RETRY=5
local listeners,order={},{}
local joined=nil                  -- the function Unity holds, while it holds one
local alive=true
local state={frames=0,errors=0,dropped=0,reason=nil,failed_at=nil,last_error=nil}

local leave                       -- defined below; dispatch leaves when its last listener is dropped
local function rebuild()
  order={}
  for owner in pairs(listeners)do order[#order+1]=owner end
  table.sort(order,function(a,b)return tostring(a)<tostring(b)end)
end
local function dispatch()
  if not alive then return end
  state.frames=state.frames+1
  for index=1,#order do
    local owner=order[index]
    local fn=listeners[owner]
    if fn then
      local ok,err=pcall(fn)
      if not ok then
        state.errors=state.errors+1;state.dropped=state.dropped+1;state.last_error=tostring(err)
        listeners[owner]=nil
        rebuild()
        pcall(logs.Append,"warning",MODULE,"frame","每帧回调出错，已移除："..tostring(owner),tostring(err))
        if #order==0 then leave()end
      end
    end
  end
end
local function event(op,fn)
  return pcall(function()CS.UnityEngine.Application.onBeforeRender(op,fn)end)
end
local function join()
  if joined then return true end
  local now=clock.Monotonic()
  if state.failed_at and now-state.failed_at<RETRY then return false end
  local fn=function()dispatch()end
  local ok,err=event("+",fn)
  if not ok then
    state.failed_at=now;state.reason=tostring(err)
    pcall(logs.Append,"info",MODULE,"join","拿不到每帧回调，改用框架 tick",state.reason)
    return false
  end
  joined=fn;state.reason=nil;state.failed_at=nil
  return true
end
function leave()
  if not joined then return true end
  -- The event's class itself is gone (the engine was swapped, as tests do): nothing can be
  -- removed from it, and the function it may still hold does nothing once `alive` is off.
  local reachable=pcall(function()return CS.UnityEngine.Application.onBeforeRender end)
  if not reachable then joined=nil;return true end
  local ok,err=event("-",joined)
  if not ok then return false,tostring(err)end
  joined=nil
  return true
end

function M.Add(owner,fn)
  assert(owner~=nil and type(fn)=="function","render_beat.Add(owner, fn)")
  listeners[owner]=fn
  rebuild()
  join()
  return M.Running()
end
function M.Remove(owner)
  if listeners[owner]==nil then return true end
  listeners[owner]=nil
  rebuild()
  if #order==0 then leave()end
  return true
end
function M.Has(owner)return listeners[owner]~=nil end
-- Leave the event and join it again at once: for an engine whose event object was swapped
-- (tests do that; the game never does).
function M.Rejoin()
  local ok,why=leave()
  if not ok then return false,why end
  state.failed_at=nil
  if #order>0 then join()end
  return joined~=nil
end
-- Listeners are waiting but Unity is not calling: try to join again (rate limited).
function M.Running()
  if joined==nil and #order>0 then join()end
  return joined~=nil
end
function M.GetStatus()
  return {running=joined~=nil,listeners=#order,frames=state.frames,errors=state.errors,dropped=state.dropped,
    reason=state.reason,last_error=state.last_error}
end
lifecycle.AddCleanup(function()
  listeners={};order={}
  local ok,why=leave()
  if ok then alive=false end
  return ok,why
end,"leave the per-frame callback",MODULE)
return M
