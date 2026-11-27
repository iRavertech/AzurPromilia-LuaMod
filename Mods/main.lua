-- Mods\main.lua -- loader entry.
-- The injected loader (and the xlua proxy) runs this file once per Lua VM and again on
-- F8, then runs every Mods\mods\*.lua in name order. All logic lives in the managed
-- bootstrap; this shim only hands over.
--
-- Provided by the loader:
--   LUA_MOD_DIR    absolute path of the Mods folder (the Lua root)
--   LUAMOD_NATIVE  il2cpp bridge (injected variant only)
-- Installed by the bootstrap:
--   LUAMOD_TICK    called ~60x/s on the main thread; drives UpdateBeat / LateUpdateBeat
--   LUAMOD         legacy mod API used by Mods\mods\*.lua
local root = assert(rawget(_G, "LUA_MOD_DIR"), "LUA_MOD_DIR was not provided by the loader")
local chunk = assert(loadfile(root .. "\\ext_preload.lua"))
return chunk()
