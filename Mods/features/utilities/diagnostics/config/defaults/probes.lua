-- Probe registry. Read from disk on every request, so adding a task needs no reload.
-- Pure data (loaded with an empty environment).
--
-- tasks[name] = { label = "…", handler = "<file name without .lua in ../../probes>",
--                 requires = { "ext.module.that.must.be.enabled", ... } }
-- A handler file returns `function(ctx, args) ... return value end`
-- (see system/services/code/probe.lua for ctx).
return {
["schema_version"]=1,
-- Ad-hoc requests carrying their own Lua source (op = "eval"). Anyone able to write the
-- request file can already edit the Lua files next to it, so this adds no new access.
["eval_enabled"]=true,
["tasks"]={
["cs_types"]={label="CS type reachability for a given list (read-only)",handler="cs_types",requires={}},
["ui_reachability"]={label="What an in-game window layer would need: uGUI types, statics, xlua helpers (read-only)",handler="ui_reachability",requires={}},
["lua_environment"]={label="Globals, loaded packages and searchers of the game's Lua state (read-only)",handler="lua_environment",requires={}},
},
}
