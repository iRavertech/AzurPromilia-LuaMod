-- Instance lifetime protocol. Injected lifecycle/Beat; no native or UI access.
local listener = require('ext.foundation.lifecycle.listener')
local M = {}
function M.New(lifecycle, owner)
  assert(lifecycle and type(owner) == 'string', 'instance scope requires lifecycle and owner')
  local closed = false
  local scope = {}
  lifecycle.AddCleanup(function() closed = true; return true end, 'close instance factory', owner)
  function scope.AssertOpen(instance)
    assert(not closed and not (instance and instance.disposed), 'instance scope was unloaded: '..owner)
  end
  function scope.Create(fields, metatable)
    scope.AssertOpen()
    local instance = setmetatable(fields, metatable)
    assert(type(instance.Stop) == 'function', 'instance scope needs Stop')
    -- One registration per instance, before any later native setup or listener.
    lifecycle.AddCleanup(function()
      instance.disposed = true
      return instance:Stop()
    end, 'stop owned instance', owner)
    return instance
  end
  function scope.Start(instance, beat, callback, initialize)
    scope.AssertOpen(instance)
    assert(not instance.stopPending, 'instance cleanup remains pending: '..owner)
    if instance.running and not initialize then return true end
    assert(not instance.stopListener or instance.running, 'partial listener cleanup remains pending: '..owner)
    instance.running = false
    if not instance.stopListener then
      local owned = listener.New(beat, function(...)
        if instance.running then return callback(...) end
      end, function(stop) instance.stopListener = stop end)
      instance.timerHandle = owned.handle
    end
    if initialize then
      local ok, result, detail = xpcall(initialize, debug.traceback)
      if not ok or result == false then
        instance.stopPending = true
        error(tostring(detail or result), 0)
      end
    end
    instance.running = true
    return true
  end
  function scope.Stop(instance, actions)
    instance.running = false
    local failures = {}
    local function attempt(label, fn)
      local ok, result, detail = xpcall(fn, debug.traceback)
      if not ok or result == false then failures[#failures+1] = label..': '..tostring(detail or result) end
    end
    if instance.stopListener then
      attempt('listener', function()
        instance.stopListener()
        instance.stopListener = nil
        instance.timerHandle = nil
      end)
    end
    for _, action in ipairs(actions or {}) do attempt(action[1], action[2]) end
    instance.stopPending = #failures > 0
    if instance.stopPending then error(table.concat(failures, '\n'), 0) end
    return true
  end
  return scope
end
return M
