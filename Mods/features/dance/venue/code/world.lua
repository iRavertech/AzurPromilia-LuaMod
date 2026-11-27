-- What the venue finder reads from the game. Read-only: the controlled hero's position
-- and facing, the scene name, and the ground height under a point (a physics query).
-- Verified in the client with probes\scripts\scene\ (2026-11-27):
--   EntityManager.ControllingHeroEntity.entity.transform.position / rotation.eulerAngles
--   Physics.RaycastAll(origin, direction, distance)   (Raycast with an out hit cannot be
--   selected from xLua: the call resolves to the overload without the hit)
-- Both are contracts of ext.services.contracts ("hero.entities", "physics.raycast_all").
local contracts=require("ext.services.contracts")
local M={}
local REACH_UP,REACH=3,12
local function UE()return CS.UnityEngine end
local function hero()
  local handle=contracts.Require("hero.entities").ControllingHeroEntity
  if handle==nil or not handle:IsValid()then return nil end
  return handle.entity
end
function M.Available()
  local ok,entity=pcall(hero)
  if ok and entity~=nil then return true end
  return false,"还没有进入场景（找不到当前操控的角色）"
end
-- { x, y, z, yaw } of the controlled hero (yaw in degrees), or nil, reason.
function M.Hero()
  local ok,value=pcall(function()
    local entity=hero()
    if entity==nil then return nil end
    local transform=entity.transform
    local position=transform.position
    return {x=position.x,y=position.y,z=position.z,yaw=transform.rotation.eulerAngles.y}
  end)
  if ok and value then return value end
  return nil,"找不到当前操控的角色"
end
function M.Scene()
  local ok,name=pcall(function()return UE().SceneManagement.SceneManager.GetActiveScene().name end)
  return ok and type(name)=="string" and name or "?"
end
local character_layer
local function hero_layer()
  if character_layer==nil then
    local ok,layer=pcall(function()return hero().model.gameObject.layer end)
    if ok and type(layer)=="number" then character_layer=layer end
  end
  return character_layer
end
-- Height of the highest solid surface between y + 3 and y - 9 at (x, z): the ground, or
-- whatever stands on it there (rocks, trees). Trigger volumes and characters are ignored.
-- nil when there is nothing.
function M.Ground(x,y,z)
  local ok,height=pcall(function()
    local engine=UE()
    local hits=contracts.Require("physics.raycast_all").RaycastAll(engine.Vector3(x,y+REACH_UP,z),
      engine.Vector3.down,REACH)
    local skip=hero_layer()
    local best
    for index=0,hits.Length-1 do
      local hit=hits[index]
      local collider=hit.collider
      if not collider.isTrigger and collider.gameObject.layer~=skip then
        local top=hit.point.y
        if best==nil or top>best then best=top end
      end
    end
    return best
  end)
  if ok then return height end
  return nil
end
return M
