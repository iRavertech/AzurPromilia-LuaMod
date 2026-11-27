-- Owned Beat listener protocol; Beat and cleanup registration are injected.
-- No globals, game lookup, UI, lifecycle require or registration at module load.
local M = {}
function M.New(beat, callback, register_cleanup)
  assert(beat and type(callback)=="function" and type(register_cleanup)=="function", "owned listener requires beat, callback and cleanup registrar")
  local owned={beat=beat,handle=nil,active=false}
  function owned.Stop()
    owned.active=false
    if owned.handle then
      local removed=owned.beat:RemoveListener(owned.handle)
      assert(removed~=false, "owned listener removal not confirmed")
      owned.handle=nil
    end
    return true
  end
  -- Preserve this owner even when Create/Add fails during initialization.
  register_cleanup(owned.Stop)
  owned.handle=assert(beat:CreateListener(function(...)
    if owned.active then return callback(...) end
  end,nil), "owned listener was not created")
  assert(beat:AddListener(owned.handle)~=false, "owned listener registration not confirmed")
  owned.active=true
  return owned
end
return M
