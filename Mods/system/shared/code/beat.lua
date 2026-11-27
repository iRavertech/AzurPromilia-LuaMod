-- The frame beats owned by the managed bootstrap (tolua-compatible listener API).
-- They are also published as the globals UpdateBeat / LateUpdateBeat when the client
-- does not define those names itself.
--   local handle = beat.Update:CreateListener(fn, optional_self)
--   beat.Update:AddListener(handle) ... beat.Update:RemoveListener(handle)
-- Prefer ext.foundation.lifecycle.listener, which also registers the cleanup.
local bootstrap = assert(rawget(_G, "__EXT_MANAGED_BOOTSTRAP"), "managed bootstrap is not running")
return { Update = bootstrap.beats.update, Late = bootstrap.beats.late }
