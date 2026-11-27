-- Module manifest (pure data; see features\dance\playback\module.lua).
return {
  area = "photography",
  notes = { "Free camera. Tick \"ext.camera.free_camera\" (自由相机); moves only the picture." },
  modules = {
    { id = "config.default.free_camera", file = "config/defaults/free_camera.lua" },
    { id = "ext.camera.free_camera", file = "code/free_camera.lua", selectable = true, label = "自由相机", default = true,
      requires = { "config.default.free_camera", "ext.utils.camera_rig", "ext.utils.camera_math", "ext.utils.keyboard",
        "ext.utils.lifecycle", "ext.foundation.lifecycle.listener", "ext.ui.feature_menu" } },
  },
  pages = {
    { id = "free_camera", label = "自由相机", caption = "自由相机",
      summary = "让镜头离开角色自由飞行、环绕角色、按保存的机位运镜。只动画面，角色不动。",
      requires_any = { "ext.camera.free_camera" } },
  },
}
