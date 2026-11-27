-- Module manifest (pure data; see features\dance\playback\module.lua).
return {
  area = "dance",
  notes = {
    "Venue finder. Tick \"ext.dances.venue_page\" (舞台); it reads the selected routine for the",
    "room the cast needs, but works without the choreography page.",
  },
  modules = {
    { id = "ext.dances.world", file = "code/world.lua" },
    { id = "ext.dances.venue", file = "code/venue.lua",
      requires = { "ext.ui.world_markers", "ext.dances.choreography", "ext.utils.lifecycle",
        "ext.foundation.lifecycle.listener" },
      runtime_requires = { "ext.dances.world" } },
    { id = "ext.dances.venue_page", file = "code/venue_page.lua", selectable = true, label = "舞台", default = true,
      requires = { "ext.dances.venue", "ext.ui.feature_menu" } },
  },
  pages = {
    { id = "venue", label = "舞台", caption = "舞台",
      summary = "看脚下平不平、在附近找平地、记住好位置。只测量和标记，不会移动角色。",
      requires_any = { "ext.dances.venue_page" } },
  },
}
