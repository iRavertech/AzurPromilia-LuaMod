-- Module manifest (pure data; see features\dance\playback\module.lua).
return {
  area = "utilities",
  notes = { "Handy tools: screenshots, hiding the game interface, frame rate." },
  modules = {
    { id = "ext.tools.toolkit", file = "code/toolkit.lua", selectable = true, label = "便捷工具", default = true,
      requires = { "ext.utils.lifecycle", "ext.foundation.lifecycle.listener", "ext.ui.feature_menu",
        "ext.ui.remote_panel" } },
  },
  pages = {
    { id = "toolkit", label = "便捷工具", caption = "便捷工具", summary = "截图、隐藏游戏界面、帧率。只影响本机画面。",
      requires_any = { "ext.tools.toolkit" } },
  },
}
