-- What a stand-in keeps of the model it is copied from. Pure rules on names, no game access,
-- so they are tested offline; ext.dances.native_actors applies them to the copy.
--
-- Facts behind them (client of 2026-11-27, probes\scripts\animation\):
--   * cloth (hair, skirts, ribbons) is MagicaCloth2 and works without any game script
--   * the rig has weapon sockets ending in "Weapon" and no bone below any of them
--   * "mesh_exp_*" are expression overlays that are switched off on a visible character too
local M={}
M.CLOTH_PREFIX="MagicaCloth2."

-- "Name (Namespace.Type) : 123" / "Name (Namespace.Type)" -> "Namespace.Type"
function M.TypeName(text)
  text=tostring(text)
  return text:match("%(([^()]+)%)%s*:%s*%-?%d+$")or text:match("%(([^()]+)%)")or "?"
end
-- Whether a script component of this type survives the strip.
function M.KeepScript(type_name,options)
  options=options or {}
  return options.cloth~=false and type_name:sub(1,#M.CLOTH_PREFIX)==M.CLOTH_PREFIX
end
function M.IsCloth(type_name)return type_name=="MagicaCloth2.MagicaCloth"end
-- A weapon socket: everything below it is the weapon.
function M.IsWeaponSocket(name)return name:match("Weapon$")~=nil end
-- An object that is a weapon by its own name (wherever it hangs).
function M.LooksLikeWeapon(name)
  if M.IsWeaponSocket(name)then return false end
  local lower=name:lower()
  return lower:find("weapon",1,true)~=nil or lower:match("^pre_wp")~=nil or lower:match("^wp_")~=nil
    or lower:match("^mesh_wp")~=nil
end
-- Whether a renderer of an off-field copy is switched back on.
function M.RevealRenderer(name)return name:match("^mesh_exp_")==nil end
-- Clamped cloth blend weight from the config, or nil to keep the game's own.
function M.ClothWeight(options)
  local weight=type(options)=="table" and tonumber(options.cloth_weight)or nil
  if not weight then return nil end
  return math.max(0,math.min(1,weight))
end
return M
