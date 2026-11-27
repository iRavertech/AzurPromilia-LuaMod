-- Module manifest (pure data; see features\dance\playback\module.lua).
return {
  area = "dance",
  notes = {
    "Choreography. Tick \"ext.dances.choreography_page\" (编舞); it works next to or without",
    "the simple dance page.",
  },
  modules = {
    { id = "ext.dances.choreography", file = "code/choreography.lua" },
    { id = "ext.dances.actors", file = "code/actors.lua", requires = { "ext.dances.native_actors" } },
    { id = "ext.dances.stage", file = "code/stage.lua",
      requires = { "ext.dances.choreography", "ext.dances.actors", "ext.dances.registry",
        "ext.utils.lifecycle", "ext.foundation.lifecycle.listener" } },
    { id = "ext.dances.choreography_page", file = "code/choreography_page.lua", selectable = true, label = "编舞",
      default = true, requires = { "ext.dances.stage", "ext.ui.feature_menu" } },
  },
  pages = {
    { id = "choreography", label = "编舞", caption = "编舞", summary = "安排谁跳哪一段、站在哪里，然后整组演出。",
      requires_any = { "ext.dances.choreography_page" } },
  },
}
