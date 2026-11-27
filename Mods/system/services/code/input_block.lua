-- Switching the game's own controls off while something of ours needs the mouse and keys
-- (the in-game menu while the pointer is over it, the free camera while it flies).
--
-- The game has a reason-counted switch, InputManager.ForbidInput(on, reason, map). We use one
-- reason the running game does not use itself (its runtime debug window). Several of our
-- features can want the controls off at the same time, so they do not talk to the game
-- directly: each one holds or releases here under its own owner, the game's switch is set
-- when the first owner holds and lifted only when the last one lets go. (Before this module
-- the menu lifted the reason when the pointer left the window - which would have handed WASD
-- back to the character in the middle of a free-camera flight.)
--
--   input_block.Hold(owner)     true | false, reason
--   input_block.Release(owner)  true | false, reason  (a failed lift keeps the hold; call again)
--   input_block.Held(owner) / Blocked() / Holders()
-- Module unload lifts the switch whatever is held.
local lifecycle=require("ext.utils.lifecycle")
local M={}
local MODULE="ext.services.input_block"
local REASON="RuntimeDebugWindow"

local game={}
local function contracts()return require("ext.services.contracts")end
local function manager()return contracts().Require("input.forbid")end
local function reason()return contracts().Require("input.forbid_reasons")[REASON]end
-- Switches the controls off on the current input map; returns the map it used.
function game.Forbid()
  local input=manager()
  local map=input.GetCurrentInputMapType()
  input.ForbidInput(true,reason(),map)
  return map
end
-- Lifts our reason on that map (and clears it outright if it is still set); true when gone.
function game.Lift(map)
  local input=manager()
  local why=reason()
  if map~=nil then pcall(input.ForbidInput,false,why,map)end
  if input.GetForbidInput(why)then input.ForceCleanForbidInput(why)end
  return input.GetForbidInput(why)~=true
end

local port
local holders={}                  -- owner -> true
local map=nil                     -- the map the switch was set on, while it is set
local set=false
-- nil restores the game port (tests pass { Forbid() -> map, Lift(map) -> bool }).
function M.Configure(value)port=value;return true end
local function active()return port or game end
local function count()local n=0;for _ in pairs(holders)do n=n+1 end;return n end

function M.Hold(owner)
  assert(owner~=nil,"input_block.Hold(owner)")
  if holders[owner]then return true end
  if not set then
    local ok,result=pcall(active().Forbid)
    if not ok then return false,tostring(result)end
    map=result;set=true
  end
  holders[owner]=true
  return true
end
local function lift()
  local ok,done=pcall(active().Lift,map)
  if not(ok and done)then return false,ok and "游戏的操作开关没有恢复" or tostring(done)end
  set=false;map=nil
  return true
end
function M.Release(owner)
  if not holders[owner]then
    -- nothing held, but a lift that failed earlier is still owed
    if set and count()==0 then return lift()end
    return true
  end
  if count()>1 then holders[owner]=nil;return true end
  local ok,why=lift()
  if not ok then return false,why end          -- kept: the caller tries again
  holders[owner]=nil
  return true
end
function M.Held(owner)return holders[owner]==true end
function M.Blocked()return set end
function M.Holders()
  local list={}
  for owner in pairs(holders)do list[#list+1]=tostring(owner)end
  table.sort(list)
  return list
end
-- Lets every owner go (a window that is gone, module unload).
function M.ReleaseAll()
  if not set then holders={};return true end
  local ok,why=lift()
  if ok then holders={}end
  return ok,why
end
function M.GetStatus()return {blocked=set,holders=M.Holders(),reason=REASON}end
lifecycle.AddCleanup(function()
  local ok,why=M.ReleaseAll()
  if not ok then return false,{cleanup_pending=true,waiting_reason="游戏操作还没有恢复："..tostring(why)}end
  return true
end,"give the game its controls back",MODULE)
return M
