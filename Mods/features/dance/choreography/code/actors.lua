-- Actor port of the dance feature: which characters can be put on a stage, and how one
-- gets there. Like ext.dances.backend, everything that touches the game lives in ONE
-- adapter plugged in here; the choreography, the stage and the menu only talk to this.
--
-- adapter = {
--   Available()                 -> true | false, reason
--   Anchor()                    -> { x, y, z, yaw } | nil, reason     where the player stands (yaw in degrees)
--   Roster()                    -> { { id = "hero:1040", name = "名字", group = "角色" }, ... }
--                                  every character that can be placed besides the player; cheap, may be cached
--   Acquire(actor, placement)   -> handle | nil, reason
--                                  "player" borrows the player's own character (never moved);
--                                  anything else puts a local stand-in at placement = { x, y, z, yaw }
--   Ready(handle)               -> true | false, reason | nil         nil = still loading
--   Release(handle)             -> true | false, reason               false = not gone yet (retried)
-- }
-- A handle is opaque here; the playback adapter receives it as options.actor and knows
-- how to animate it. Stand-ins are local display objects: they exist only on this client
-- and are removed when the performance ends.
--
-- No adapter exists for this client yet. Register it as the module below (layout.lua +
-- lua_catalog.lua) and it is picked up automatically.
local paths=require("ext.utils.paths")
local M={}
local ADAPTER_MODULE="ext.dances.native_actors"
local REQUIRED={"Available","Anchor","Roster","Acquire","Ready","Release"}
local PLAYER={id="player",name="当前角色",group="自己"}
local adapter,adapter_error

function M.Configure(value)
  if value~=nil then
    assert(type(value)=="table","舞蹈演员后端必须是表")
    for _,name in ipairs(REQUIRED)do
      assert(type(value[name])=="function","舞蹈演员后端缺少接口："..name)
    end
  end
  adapter=value;adapter_error=nil
  return true
end
function M.Configured()return adapter~=nil end
function M.Available()
  if not adapter then return false,adapter_error or "本客户端的舞蹈演员后端尚未接入" end
  local ok,ready,reason=pcall(adapter.Available)
  if not ok then return false,tostring(ready)end
  if ready~=true then return false,reason or "舞蹈演员后端未就绪" end
  return true
end
-- The player first, then whatever the adapter offers. Always usable for editing, even
-- before an adapter exists: a routine can be laid out now and performed later.
function M.Roster()
  local rows={{id=PLAYER.id,name=PLAYER.name,group=PLAYER.group}}
  if adapter then
    local ok,list=pcall(adapter.Roster)
    if ok and type(list)=="table" then
      local seen={[PLAYER.id]=true}
      for _,row in ipairs(list)do
        if type(row)=="table" and type(row.id)=="string" and row.id~="" and not seen[row.id]then
          seen[row.id]=true
          rows[#rows+1]={id=row.id,name=type(row.name)=="string" and row.name or row.id,
            group=type(row.group)=="string" and row.group or nil}
        end
      end
    end
  end
  return rows
end
function M.Name(id)
  for _,row in ipairs(M.Roster())do if row.id==id then return row.name end end
  return nil
end
function M.Anchor()
  local ready,reason=M.Available()
  if not ready then return nil,reason end
  local ok,anchor,why=pcall(adapter.Anchor)
  if not ok then return nil,tostring(anchor)end
  if type(anchor)~="table" then return nil,why or "找不到当前角色的位置" end
  return anchor
end
function M.Acquire(actor,placement)
  local ready,reason=M.Available()
  if not ready then return nil,reason end
  local ok,handle,why=pcall(adapter.Acquire,actor,placement)
  if not ok then return nil,tostring(handle)end
  if handle==nil then return nil,why or "角色未能上场" end
  return handle
end
function M.Ready(handle)
  if not adapter then return false,"舞蹈演员后端已卸下" end
  local ok,ready,reason=pcall(adapter.Ready,handle)
  if not ok then return false,tostring(ready)end
  return ready,reason
end
-- An actor that outlives its adapter has nothing left to be released through.
function M.Release(handle)
  if not adapter then return true end
  local ok,done,reason=pcall(adapter.Release,handle)
  if not ok then return false,tostring(done)end
  if done==false then return false,reason or "等待角色离场" end
  return true
end
if paths.Module(ADAPTER_MODULE)then
  local ok,value=pcall(require,ADAPTER_MODULE)
  if ok then ok,value=pcall(M.Configure,value)end
  if not ok then adapter=nil;adapter_error="舞蹈演员后端加载失败："..tostring(value)end
end
return M
