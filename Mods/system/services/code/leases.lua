-- Who drives a character right now. A module that takes over what a character shows (its
-- pose, its visibility) first takes the lease on it; a second module asking for the same
-- character is told who has it instead of fighting it frame by frame. Only the holder, with
-- its token, can give it back. (After Better-Endfield's PoseLeaseRegistry.)
--
--   local token, holder = leases.Acquire(key, owner)   key: any stable value, e.g. an instance id
--   leases.Owns(key, owner, token)  leases.Release(key, owner, token)  leases.Holder(key)
--   leases.ReleaseAll(owner)        what a module still holds when it is unloaded
--
-- The table lives in a global, so a module that is reloaded finds its old leases (and gives
-- them back in its cleanup) instead of having lost track of them.
local M={}
local MAX=64
local state=rawget(_G,"__EXT_LEASES")
if type(state)~="table" then
  state={entries={},serial=0}
  rawset(_G,"__EXT_LEASES",state)
end

function M.Acquire(key,owner)
  if key==nil or type(owner)~="string" or owner=="" then return nil,"无效的租约请求" end
  local entry=state.entries[key]
  if entry then return nil,entry.owner end
  local count=0
  for _ in pairs(state.entries)do count=count+1 end
  if count>=MAX then return nil,"租约已满" end
  state.serial=state.serial+1
  state.entries[key]={owner=owner,token=state.serial}
  return state.serial
end
function M.Owns(key,owner,token)
  local entry=key~=nil and state.entries[key]
  return entry and entry.owner==owner and entry.token==token or false
end
function M.Release(key,owner,token)
  if not M.Owns(key,owner,token)then return false end
  state.entries[key]=nil
  return true
end
function M.Holder(key)
  local entry=key~=nil and state.entries[key]
  return entry and entry.owner or nil
end
function M.ReleaseAll(owner)
  local count=0
  for key,entry in pairs(state.entries)do
    if entry.owner==owner then state.entries[key]=nil;count=count+1 end
  end
  return count
end
function M.Count()
  local count=0
  for _ in pairs(state.entries)do count=count+1 end
  return count
end
return M
