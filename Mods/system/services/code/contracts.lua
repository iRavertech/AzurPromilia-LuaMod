-- The game's own interfaces this framework uses, in one place.
--
-- A contract names a CS type and the members a feature relies on. Features ask for it by
-- name instead of spelling CS.Lens... themselves:
--   local manager, why = contracts.Resolve("hero.entities")
-- When a client update renames or removes something, Resolve says which contract broke and
-- why, the feature that needs it switches itself off with that reason, and everything else
-- goes on (the idea of Better-Endfield's per-capability contracts, see docs\INDEX.md).
--
-- Resolution is lazy: nothing is touched while this module loads (reading a type while the
-- game's LuaEnv is still being built breaks that type for the whole VM). A success is kept;
-- a failure is tried again after RETRY seconds, so a type that appears later is picked up.
-- `verified` records where the contract was last checked against the running client.
local clock=require("ext.services.clock")
local M={}
local RETRY=5

local CONTRACTS={
  ["hero.entities"]={
    path="Lens.Gameplay.Modules.BigWorld.EntityManager",
    members={"ControllingHeroEntity","GetAllLocalHeroes"},
    used_by={"ext.dances.native_actors","ext.dances.world"},
    verified="2026-11-27 probes/scripts/scene/02_hero_access_from_lua",
  },
  ["input.mouse"]={
    path="Lens.Framework.Managers.InputManager",
    members={"SetCameraFollowMouse"},
    used_by={"ext.ui.ugui"},
    verified="2026-11-27 probes/scripts/input/03_camera_follow_mouse",
  },
  ["input.forbid"]={
    path="Lens.Framework.Managers.InputManager",
    members={"ForbidInput","GetForbidInput","ForceCleanForbidInput","GetCurrentInputMapType"},
    used_by={"ext.services.input_block"},
    -- members present and GetForbidInput / GetCurrentInputMapType answer (MainInputMap: 2);
    -- what ForbidInput(true, ...) does to MainInput's MainAttack is still to be seen (apply=true)
    verified="2026-11-27 read-only run of probes/scripts/input/04_forbid_input",
  },
  ["input.forbid_reasons"]={
    path="Lens.Framework.Managers.InputManager.EForbidInputReason",
    members={"RuntimeDebugWindow"},
    used_by={"ext.services.input_block"},
    verified="2026-11-27 enum listing (probe result p20261127-100110)",
  },
  ["camera.main"]={
    path="UnityEngine.Camera",
    members={"main"},
    used_by={"ext.utils.camera_rig"},
    -- moved in Application.onBeforeRender: 190 of 193 frames called back, the game camera
    -- writes its own pose again every frame, so letting go needs no restore
    verified="2026-11-27 probes/scripts/camera/02_override_and_freeze (camera=true)",
  },
  ["physics.raycast_all"]={
    path="UnityEngine.Physics",
    members={"RaycastAll"},
    used_by={"ext.dances.world"},
    verified="2026-11-27 probes/scripts/scene/03_ground_marker (Raycast's out overload misresolves)",
  },
}
local results={}                  -- name -> {ok, value, reason, at}

local function walk(path)
  local value=CS
  for part in path:gmatch("[^%.]+")do
    local ok,next_value=pcall(function()return value[part]end)
    if not ok then return nil,"读取 "..part.." 出错："..tostring(next_value):match("^[^\n]*")end
    if next_value==nil then return nil,"找不到 "..part end
    value=next_value
  end
  return value
end
local function resolve(contract)
  local value,why=walk(contract.path)
  if value==nil then return nil,contract.path.."："..why end
  for _,member in ipairs(contract.members)do
    local ok,found=pcall(function()return value[member]end)
    if not ok or found==nil then return nil,contract.path.." 没有 "..member end
  end
  return value
end

-- The CS type of a contract, or nil and a reason in Chinese.
function M.Resolve(name)
  local contract=CONTRACTS[name]
  if not contract then return nil,"未登记的游戏接口："..tostring(name)end
  local result=results[name]
  local now=clock.Monotonic()
  if result and(result.ok or now-result.at<RETRY)then
    if result.ok then return result.value end
    return nil,result.reason
  end
  local value,why=resolve(contract)
  local reason=value==nil and("游戏接口不可用（"..name.."）："..why)or nil
  results[name]={ok=value~=nil,value=value,reason=reason,at=now}
  if value==nil then return nil,reason end
  return value
end
-- Like Resolve, but raises: for code that already runs inside pcall/xpcall.
function M.Require(name)
  local value,why=M.Resolve(name)
  if value==nil then error(why,2)end
  return value
end
-- Every contract with what is known about it; nothing is resolved by asking.
function M.Status()
  local rows={}
  for name,contract in pairs(CONTRACTS)do
    local result=results[name]
    rows[#rows+1]={name=name,path=contract.path,members=contract.members,used_by=contract.used_by,
      verified=contract.verified,state=result==nil and "unchecked" or(result.ok and "ok" or "missing"),
      reason=result and not result.ok and result.reason or nil}
  end
  table.sort(rows,function(a,b)return a.name<b.name end)
  return rows
end
function M.Names()
  local names={}
  for name in pairs(CONTRACTS)do names[#names+1]=name end
  table.sort(names)
  return names
end
-- Forget what was resolved (after a client restart in place, and for the tests).
function M.Reset()results={}end
return M
