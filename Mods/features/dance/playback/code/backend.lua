-- Playback port of the dance feature. The registry and the entry talk only to this
-- module; everything that touches the game (finding the character, loading and driving
-- an animation clip, putting the character back) lives in ONE adapter plugged in here.
--
-- adapter = {
--   Available()                     -> true | false, reason
--   Members()                       -> { { id = "self", name = "自己" }, ... }      (optional)
--   Begin(entry, member, options)   -> handle | nil, reason    start loading / playing
--   Update(handle, seconds, paused) -> "loading" | "playing" | "finished" | "failed", reason
--                                      called every frame; `seconds` is the clip time to show
--   End(handle)                     -> true | false, reason    false = not restored yet (retried)
-- }
-- `entry` is a registry entry: key, song, action, name, duration, loop, loop_start, plus
-- the action's own declaration table in entry.declaration (clip names, resources ...).
--
-- No adapter exists for this client yet. Register it as the module below (layout.lua +
-- lua_catalog.lua) and it is picked up automatically; until then every Play is refused
-- with the reason from Available().
local paths=require("ext.utils.paths")
local M={}
local ADAPTER_MODULE="ext.dances.native_adapter"
local REQUIRED={"Available","Begin","Update","End"}
local adapter,adapter_error
local function validate(value)
  assert(type(value)=="table","舞蹈播放后端必须是表")
  for _,name in ipairs(REQUIRED)do
    assert(type(value[name])=="function","舞蹈播放后端缺少接口："..name)
  end
  assert(value.Members==nil or type(value.Members)=="function","舞蹈播放后端 Members 必须是函数")
end
-- nil detaches the adapter.
function M.Configure(value)
  if value~=nil then validate(value)end
  adapter=value;adapter_error=nil
  return true
end
function M.Configured()return adapter~=nil end
function M.Available()
  if not adapter then return false,adapter_error or "本客户端的舞蹈播放后端尚未接入" end
  local ok,ready,reason=pcall(adapter.Available)
  if not ok then return false,tostring(ready)end
  if ready~=true then return false,reason or "舞蹈播放后端未就绪" end
  return true
end
function M.Members()
  if adapter and adapter.Members then
    local ok,members=pcall(adapter.Members)
    if ok and type(members)=="table" and #members>0 then return members end
  end
  return {{id="self",name="自己"}}
end
function M.Begin(entry,member,options)
  local ready,reason=M.Available()
  if not ready then return nil,reason end
  return adapter.Begin(entry,member,options or {})
end
function M.Update(handle,seconds,paused)
  if not adapter then return "failed","舞蹈播放后端已卸下" end
  return adapter.Update(handle,seconds,paused==true)
end
-- A session that outlives its adapter has nothing left to restore through.
function M.End(handle)
  if not adapter then return true end
  return adapter.End(handle)
end
if paths.Module(ADAPTER_MODULE)then
  local ok,value=pcall(require,ADAPTER_MODULE)
  if ok then ok,value=pcall(M.Configure,value)end
  if not ok then adapter=nil;adapter_error="舞蹈播放后端加载失败："..tostring(value)end
end
return M
