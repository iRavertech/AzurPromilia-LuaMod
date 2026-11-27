-- Module manifest (pure data; see features\dance\playback\module.lua).
return {
  area = "dance",
  notes = { "The game-bound halves: ext.dances.backend and ext.dances.actors plug these in by name." },
  modules = {
    { id = "ext.dances.motion", file = "code/motion.lua" },
    { id = "ext.dances.standin_policy", file = "code/standin_policy.lua" },
    { id = "ext.dances.native_actors", file = "code/native_actors.lua",
      requires = { "ext.utils.lifecycle", "config.default.local_dances", "ext.dances.standin_policy",
        "ext.utils.render_beat" } },
    { id = "ext.dances.dance_media", file = "code/dance_media.lua",
      requires = { "ext.dances.motion", "ext.utils.camera_rig", "ext.utils.camera_math", "config.default.local_dances",
        "ext.utils.lifecycle" } },
    { id = "ext.dances.native_adapter", file = "code/native_adapter.lua",
      requires = { "ext.dances.motion", "ext.dances.actors", "ext.utils.render_beat", "ext.utils.lifecycle",
        "config.default.local_dances" },
      runtime_requires = { "ext.dances.world", "ext.dances.dance_media" } },
  },
}
