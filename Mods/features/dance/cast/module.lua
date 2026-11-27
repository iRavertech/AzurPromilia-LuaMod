-- Module manifest (pure data; see features\dance\playback\module.lua).
return {
  area = "dance",
  notes = { "Dance. Tick \"ext.dances.dance_cast\"; everything else follows as a prerequisite." },
  modules = {
    { id = "ext.dances.dance_cast", file = "code/dance_cast.lua", selectable = true, label = "舞蹈控制",
      default = true,
      requires = { "ext.dances.registry", "ext.utils.keyboard", "ext.utils.lifecycle",
        "ext.foundation.lifecycle.listener", "ext.ui.feature_menu" } },
  },
  pages = {
    { id = "dance", label = "舞蹈", caption = "舞蹈", summary = "选择本地舞蹈并控制播放。",
      requires_any = { "ext.dances.dance_cast" } },
  },
}
