-- Injected scalar/reference slot ownership. No native, globals, or UI lookup.
local M = {}
function M.New(lifecycle, owner, get, set)
  assert(lifecycle and type(owner)=='string' and type(get)=='function' and type(set)=='function',
    'slot ownership needs lifecycle, owner and accessors')
  local owned = {pending=false,disposed=false}
  function owned.Restore()
    if not owned.pending then return true end
    local current = get()
    if current == owned.original then
      -- A setter may have thrown after completing its write.
    elseif current == owned.replacement then
      assert(set(owned.original) ~= false,'slot restoration rejected')
      assert(get() == owned.original,'slot restoration not confirmed')
    else
      error('slot restore conflict; preserving unknown current value',0)
    end
    owned.pending=false;owned.original=nil;owned.replacement=nil
    return true
  end
  function owned.Use(replacement)
    assert(not owned.disposed,'slot owner was unloaded')
    assert(replacement~=nil,'slot replacement must not be nil')
    if owned.pending then
      assert(replacement==owned.replacement and get()==owned.replacement,'pending slot override cannot be replaced')
      return true
    end
    owned.original=get();owned.replacement=replacement;owned.pending=true
    assert(set(replacement) ~= false,'slot installation rejected')
    assert(get() == replacement,'slot installation not confirmed')
    return true
  end
  lifecycle.AddCleanup(function()
    owned.disposed=true
    return owned.Restore()
  end,'restore owned slot',owner)
  return owned
end
return M
