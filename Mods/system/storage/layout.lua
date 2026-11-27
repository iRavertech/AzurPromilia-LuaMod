-- Functional runtime layout of the AzurPromilia Lua root.
-- Pure data: it is loaded with an empty environment, so no require, no globals.
--
-- modules   stable module ID -> {"production", path under the Lua root}
-- aliases   retired/renamed module ID -> current module ID
-- files     legacy relative file -> {"production"|"workspace", current path}
-- prefixes  {virtual prefix, "production"|"workspace", real prefix}
-- features  {{keywords}, feature area}; routes runtime/<name> to <area>/state/<name>
--
-- "production" is the Lua root itself; "workspace" is <Lua root>/data (runtime state).
-- Every directory keeps at most eight direct subdirectories.
return {
["schema_version"]=2,
["aliases"]={
},
["features"]={
  {{"dance"},"features/dance/playback"},
  {{"environment","diagnostic","probe"},"features/utilities/diagnostics"},
  {{"camera"},"features/photography/free_camera"},
},
["files"]={
},
["prefixes"]={
  {"runtime/logs","workspace","system/services/logs"},
  {"runtime/panel","workspace","system/interface/panel"},
  {"runtime/probe","workspace","system/services/probe"},
  {"runtime/screenshots","workspace","screenshots"},
  {"ext/probes/tasks","production","features/utilities/diagnostics/probes"},
  {"runtime/settings","workspace","system/config/settings"},
},
["modules"]={
  ["config.default.lua_catalog"]={"production","system/loading/config/lua_catalog.lua"},
  ["config.default.panel"]={"production","system/interface/panels/config/defaults/panel.lua"},
  ["config.default.probes"]={"production","features/utilities/diagnostics/config/defaults/probes.lua"},
  ["config.default.selection"]={"production","system/config/config/defaults/selection.lua"},
  ["ext.activation.selection"]={"production","system/loading/code/selection.lua"},
  ["ext.diagnostics.environment"]={"production","features/utilities/diagnostics/code/environment.lua"},
  ["ext.entry"]={"production","system/bootstrap/code/entry.lua"},
  ["ext.foundation.activation.dependency_schema"]={"production","system/loading/code/foundation/activation/dependency_schema.lua"},
  ["ext.foundation.activation.resolver"]={"production","system/loading/code/foundation/activation/resolver.lua"},
  ["ext.foundation.lifecycle.instance_scope"]={"production","system/lifecycle/code/foundation/lifecycle/instance_scope.lua"},
  ["ext.foundation.lifecycle.listener"]={"production","system/lifecycle/code/foundation/lifecycle/listener.lua"},
  ["ext.foundation.lifecycle.slot"]={"production","system/lifecycle/code/foundation/lifecycle/slot.lua"},
  ["ext.foundation.loading.outcome"]={"production","system/bootstrap/code/foundation/loading/outcome.lua"},
  ["ext.foundation.logging.text"]={"production","system/services/code/foundation/logging/text.lua"},
  ["ext.loader"]={"production","system/bootstrap/code/loader.lua"},
  ["ext.services.clock"]={"production","system/services/code/clock.lua"},
  ["ext.services.contracts"]={"production","system/services/code/contracts.lua"},
  ["ext.services.host"]={"production","system/services/code/host.lua"},
  ["ext.services.input_block"]={"production","system/services/code/input_block.lua"},
  ["ext.services.leases"]={"production","system/services/code/leases.lua"},
  ["ext.services.logs"]={"production","system/services/code/logs.lua"},
  ["ext.services.probe"]={"production","system/services/code/probe.lua"},
  ["ext.services.reload_scope"]={"production","system/services/code/reload_scope.lua"},
  ["ext.services.storage"]={"production","system/storage/code/storage.lua"},
  ["ext.ui.feature_menu"]={"production","system/interface/f1/code/feature_menu.lua"},
  ["ext.ui.feature_registry"]={"production","system/interface/f1/code/feature_registry.lua"},
  ["ext.ui.ingame_menu"]={"production","system/interface/f1/code/ingame_menu.lua"},
  ["ext.ui.menu_layout"]={"production","system/interface/layout/code/menu_layout.lua"},
  ["ext.ui.ugui"]={"production","system/interface/layout/code/ugui.lua"},
  ["ext.ui.world_markers"]={"production","system/interface/layout/code/world_markers.lua"},
  ["ext.ui.management_pages"]={"production","system/interface/management/code/pages.lua"},
  ["ext.ui.remote_panel"]={"production","system/interface/panels/code/remote_panel.lua"},
  ["ext.ui.navigation_model"]={"production","system/interface/navigation/code/model.lua"},
  ["ext.ui.options"]={"production","system/interface/management/code/options.lua"},
  ["ext.utils.beat"]={"production","system/shared/code/beat.lua"},
  ["ext.utils.config"]={"production","system/config/code/config.lua"},
  ["ext.utils.json"]={"production","system/shared/code/json.lua"},
  ["ext.utils.keyboard"]={"production","system/shared/code/keyboard.lua"},
  ["ext.utils.lifecycle"]={"production","system/shared/code/lifecycle.lua"},
  ["ext.utils.render_beat"]={"production","system/shared/code/render_beat.lua"},
  ["ext.utils.camera_math"]={"production","system/shared/code/camera_math.lua"},
  ["ext.utils.camera_rig"]={"production","system/shared/code/camera_rig.lua"},
  ["ext.utils.paths"]={"production","system/storage/code/paths.lua"},
  -- >>> features (generated by tools/registry/build_registry.py from features/*/*/module.lua; edit those)
  ["ext.dances.dance_cast"]={"production","features/dance/cast/code/dance_cast.lua"},
  ["ext.dances.choreography"]={"production","features/dance/choreography/code/choreography.lua"},
  ["ext.dances.actors"]={"production","features/dance/choreography/code/actors.lua"},
  ["ext.dances.stage"]={"production","features/dance/choreography/code/stage.lua"},
  ["ext.dances.choreography_page"]={"production","features/dance/choreography/code/choreography_page.lua"},
  ["ext.dances.motion"]={"production","features/dance/native/code/motion.lua"},
  ["ext.dances.standin_policy"]={"production","features/dance/native/code/standin_policy.lua"},
  ["ext.dances.native_actors"]={"production","features/dance/native/code/native_actors.lua"},
  ["ext.dances.dance_media"]={"production","features/dance/native/code/dance_media.lua"},
  ["ext.dances.native_adapter"]={"production","features/dance/native/code/native_adapter.lua"},
  ["config.default.local_dances"]={"production","features/dance/playback/config/defaults/local_dances.lua"},
  ["ext.dances.playback_clock"]={"production","features/dance/playback/code/playback_clock.lua"},
  ["ext.dances.backend"]={"production","features/dance/playback/code/backend.lua"},
  ["ext.dances.packages"]={"production","features/dance/playback/code/packages.lua"},
  ["ext.dances.registry"]={"production","features/dance/playback/code/registry.lua"},
  ["ext.dances.world"]={"production","features/dance/venue/code/world.lua"},
  ["ext.dances.venue"]={"production","features/dance/venue/code/venue.lua"},
  ["ext.dances.venue_page"]={"production","features/dance/venue/code/venue_page.lua"},
  ["config.default.free_camera"]={"production","features/photography/free_camera/config/defaults/free_camera.lua"},
  ["ext.camera.free_camera"]={"production","features/photography/free_camera/code/free_camera.lua"},
  ["ext.tools.toolkit"]={"production","features/utilities/toolkit/code/toolkit.lua"},
  ["ext.dances.test_motion_package"]={"production","features/dance/songs/test_motion/code/package.lua"},
  -- <<< features
},
["retired_modules"]={
},
}
