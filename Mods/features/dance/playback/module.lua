-- Module manifest (pure data; read by LuaMod\tools\registry\build_registry.py, never loaded
-- in the game). The registries in system/ carry what this declares, inside their generated
-- "features" blocks: edit here, then run the tool. Fields: see tools\registry\README.md.
return {
  area = "dance",
  notes = {
    "Dance playback. Song packages (features/dance/songs/**/code/package.lua) need no entry here:",
    "build_registry.py gives each one a layout row.",
  },
  modules = {
    { id = "config.default.local_dances", file = "config/defaults/local_dances.lua" },
    { id = "ext.dances.playback_clock", file = "code/playback_clock.lua" },
    { id = "ext.dances.backend", file = "code/backend.lua", requires = { "ext.dances.native_adapter" } },
    { id = "ext.dances.packages", file = "code/packages.lua", requires = { "ext.utils.lifecycle" } },
    { id = "ext.dances.registry", file = "code/registry.lua",
      requires = { "config.default.local_dances", "ext.dances.playback_clock", "ext.dances.backend",
        "ext.dances.packages", "ext.utils.lifecycle", "ext.foundation.lifecycle.listener" } },
  },
}
