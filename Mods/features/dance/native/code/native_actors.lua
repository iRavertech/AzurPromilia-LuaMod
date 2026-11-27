-- Actor adapter of this client (see ext.dances.actors for the contract).
--
-- A dancer is a STAND-IN: a copy of a team member's model object with every game script,
-- the animator, colliders and rigid body removed - a bare skinned skeleton that only this
-- framework moves. The cloth simulation of hair and clothes stays (ext.dances.standin_policy).
-- It is a plain local object under its own root: no game entity is
-- created, nothing is sent anywhere, and destroying the root removes all of it.
-- (Verified with probes\scripts\animation\03_standin_clone, 2026-11-27: the copy renders
-- correctly and keeps a pose that is written to its bones.)
--
-- The player's own slot works the same way: a stand-in at the player's spot dances while
-- the real character's renderers are switched off, and they are switched back on when the
-- stand-in leaves. The real character is never moved or animated by this module.
--
-- Who can be cast today: copies of the controlled character ("clone:n") and the other
-- members of the current team ("hero:<config id>"). Characters outside the team would
-- need their models loaded through the game's asset system; that is not done yet.
local lifecycle=require("ext.utils.lifecycle")
local logs=require("ext.services.logs")
local leases=require("ext.services.leases")
local config=require("config.default.local_dances")
local M={}
local MODULE="ext.dances.native_actors"
local CLONES=5
local live={}                     -- handle -> true, every stand-in that still exists
local serial=0
local function UE()return CS.UnityEngine end
local contracts=require("ext.services.contracts")
local function manager()return contracts.Require("hero.entities")end

local function controlled()
  local handle=manager().ControllingHeroEntity
  if handle==nil or not handle:IsValid()then return nil end
  return handle.entity
end
-- "名字-107001-90008: …" -> name, config id
local function describe(entity)
  local text=tostring(entity)
  local name,config=text:match("^(.-)%-(%d+)%-%d+")
  return name and name~="" and name or "角色",config
end
local function team()
  local rows={}
  local list=manager().GetAllLocalHeroes()
  for index=0,list.Count-1 do
    local entity=list[index].entity
    if entity~=nil then
      local name,config=describe(entity)
      if config then rows[#rows+1]={entity=entity,name=name,config=config}end
    end
  end
  return rows
end

function M.Available()
  local ok,entity=pcall(controlled)
  if ok and entity~=nil then return true end
  return false,"还没有进入场景（找不到当前操控的角色）"
end
function M.Anchor()
  local entity=controlled()
  if entity==nil then return nil,"找不到当前操控的角色" end
  local transform=entity.transform
  local position=transform.position
  return {x=position.x,y=position.y,z=position.z,yaw=transform.rotation.eulerAngles.y}
end
function M.Roster()
  local rows={}
  local ok,members=pcall(team)
  local _,own=nil,nil
  pcall(function()_,own=describe(controlled())end)
  for _,member in ipairs(ok and members or {})do
    if member.config~=own then
      rows[#rows+1]={id="hero:"..member.config,name=member.name,group="队伍"}
    end
  end
  for index=1,CLONES do rows[#rows+1]={id="clone:"..index,name="分身 "..index,group="当前角色的复制"}end
  return rows
end

local function source_of(actor)
  if actor=="player" or actor:match("^clone:%d+$")then return controlled()end
  local config=actor:match("^hero:(%d+)$")
  if config then
    for _,member in ipairs(team())do if member.config==config then return member.entity end end
    return nil,"这个角色不在当前队伍里"
  end
  return nil,"不认识的角色："..tostring(actor)
end
-- What a copy keeps (cloth scripts, not weapons, ...) is decided by ext.dances.standin_policy;
-- this file only applies it. A copy keeps the cloth blend weight its original had;
-- config.standin.cloth_weight overrides it.
local policy=require("ext.dances.standin_policy")
local options=type(config.standin)=="table" and config.standin or {}
local function type_name(component)return policy.TypeName(tostring(component))end
-- Destroys the components of `kind`; returns how many were removed.
local function strip(object,kind,spare_cloth)
  local list=object:GetComponentsInChildren(typeof(kind),true)
  local count=0
  for index=0,list.Length-1 do
    local component=list[index]
    if component~=nil and not component:Equals(nil)
      and not(spare_cloth and policy.KeepScript(type_name(component),options))then
      UE().Object.Destroy(component)
      count=count+1
    end
  end
  return count
end
local function tune_cloth(model)
  local weight=policy.ClothWeight(options)
  if options.cloth==false or not weight then return end
  local list=model:GetComponentsInChildren(typeof(UE().MonoBehaviour),true)
  for index=0,list.Length-1 do
    local component=list[index]
    if policy.IsCloth(type_name(component))then
      pcall(function()
        component.SerializeData.blendWeight=weight
        component:SetParameterChange()
      end)
    end
  end
end
-- Weapons. On the real character game scripts carry the weapon along; on a copy it would
-- hang in the air where it was copied. Everything below a weapon socket is switched off, and
-- so is any other object whose name says it is a weapon. config.standin.weapons = true keeps them.
local function drop_weapons(model)
  if options.weapons==true then return {}end
  local dropped={}
  local nodes=model:GetComponentsInChildren(typeof(UE().Transform),true)
  for index=0,nodes.Length-1 do
    local node=nodes[index]
    local name=node.name
    if policy.IsWeaponSocket(name)then
      for child=node.childCount-1,0,-1 do
        local object=node:GetChild(child).gameObject
        if object.activeSelf then object:SetActive(false);dropped[#dropped+1]=object.name end
      end
    elseif policy.LooksLikeWeapon(name)and node~=model.transform then
      local object=node.gameObject
      if object.activeSelf then object:SetActive(false);dropped[#dropped+1]=name end
    end
  end
  return dropped
end
local function collect_bones(node,bones,budget)
  bones[node.name]=bones[node.name]or node          -- first (shallowest) wins on duplicate names
  budget.left=budget.left-1
  if budget.left<=0 then return end
  for index=0,node.childCount-1 do collect_bones(node:GetChild(index),bones,budget)end
end
-- A team member that is not on the field keeps its model with every renderer switched
-- off and on a hidden layer; its copy inherits that and would be invisible. Such a copy
-- gets its renderers back (except the expression overlays "mesh_exp_*", which are off on
-- a visible character too) and moves to the layer of the character on the field.
local function reveal(model)
  local engine=UE()
  local renderers=model:GetComponentsInChildren(typeof(engine.Renderer),true)
  for index=0,renderers.Length-1 do
    if renderers[index].enabled then return false end        -- copied from a visible character
  end
  for index=0,renderers.Length-1 do
    local renderer=renderers[index]
    if policy.RevealRenderer(renderer.name)then renderer.enabled=true end
  end
  local layer=controlled().model.gameObject.layer
  local nodes=model:GetComponentsInChildren(typeof(engine.Transform),true)
  for index=0,nodes.Length-1 do nodes[index].gameObject.layer=layer end
  return true
end
-- The real character while its stand-in dances. The game keeps running it, hidden or not:
-- its idle animation draws the weapon and switches parts on and off (seen in game
-- 2026-11-27 - the hidden character showed up idling, weapon out). So it is hidden with
-- Renderer.forceRenderingOff, a switch the game does not use: whatever the game does with
-- `enabled` meanwhile stays the game's, and switching our flag back off at the end leaves
-- the character exactly as the game has it then. Every rendered frame the flag is put back
-- where something cleared it, and every RESCAN seconds the character is looked through for
-- renderers that are new (a weapon the game has just attached).
-- A client whose xLua cannot reach forceRenderingOff falls back to `enabled` (the old way:
-- what the game switches on meanwhile is switched off again, and on again at the end).
local RESCAN=0.25
local render_beat=require("ext.utils.render_beat")
local clock=require("ext.services.clock")
local HIDE_OWNER=MODULE..".hide"
local force_flag=nil                  -- nil = not tried yet, true / false = forceRenderingOff usable
local function concealed(renderer)
  if force_flag then return renderer.forceRenderingOff end
  return not renderer.enabled
end
local function conceal(renderer,on)
  if force_flag==nil then
    force_flag=pcall(function()local _=renderer.forceRenderingOff end)
    if not force_flag then pcall(logs.Append,"info",MODULE,"hide","拿不到 forceRenderingOff，改用 enabled 隐藏本体")end
  end
  if force_flag then renderer.forceRenderingOff=on else renderer.enabled=not on end
end
-- Where the real character's renderers are: its model, and the entity's own object when the
-- model hangs below it (things the game attaches beside the model).
local function hide_scopes(handle)
  local scopes={handle.source}
  if handle.entity_object~=nil then scopes[2]=handle.entity_object end
  return scopes
end
local function hide_new(handle)
  local engine=UE()
  for _,scope in ipairs(hide_scopes(handle))do
    local ok,list=pcall(function()return scope:GetComponentsInChildren(typeof(engine.Renderer),true)end)
    if ok and list~=nil then
      for index=0,list.Length-1 do
        local renderer=list[index]
        local id=renderer:GetInstanceID()
        if not handle.hidden_ids[id]and not concealed(renderer)then
          conceal(renderer,true)
          handle.hidden_ids[id]=true
          handle.hidden[#handle.hidden+1]=renderer
          if handle.hide_ready then handle.hide_found=handle.hide_found+1 end
        end
      end
    end
  end
  handle.scanned_at=clock.Monotonic()
end
local function keep_hidden()
  local now=clock.Monotonic()
  for handle in pairs(live)do
    if handle.hidden then
      for _,renderer in ipairs(handle.hidden)do
        if not renderer:Equals(nil)and not concealed(renderer)then
          conceal(renderer,true);handle.hide_restored=handle.hide_restored+1
        end
      end
      if now-(handle.scanned_at or 0)>=RESCAN then hide_new(handle)end
    end
  end
end
local function follow_hiding()
  for handle in pairs(live)do
    if handle.hidden then render_beat.Add(HIDE_OWNER,keep_hidden);return end
  end
  render_beat.Remove(HIDE_OWNER)
end
local function set_renderers(handle,visible)
  if visible then
    for _,renderer in ipairs(handle.hidden or {})do
      pcall(function()if not renderer:Equals(nil)then conceal(renderer,false)end end)
    end
    handle.hidden=nil;handle.hidden_ids=nil
    follow_hiding()
    return
  end
  handle.hidden,handle.hidden_ids,handle.hide_found,handle.hide_restored={},{},0,0
  hide_new(handle)
  handle.hide_ready=true
  follow_hiding()
end
-- Without the per-frame callback the tick keeps the character hidden (see the listener below).
function M.KeepHidden()
  if not render_beat.Running()then keep_hidden()end
end

function M.Acquire(actor,placement)
  local entity,why=source_of(actor)
  if entity==nil then return nil,why or "找不到这个角色" end
  local model=entity.model
  if model==nil or model:Equals(nil)then return nil,"这个角色现在没有模型" end
  local engine=UE()
  serial=serial+1
  local handle={id=serial,actor=actor,player=actor=="player",placement=placement,phase="strip",passes=0,
    source=model.gameObject}
  if handle.player then
    pcall(function()
      local own=entity.transform
      if own~=nil and not own:Equals(model.transform)and model.transform:IsChildOf(own)then
        handle.entity_object=own.gameObject
      end
    end)
  end
  local built,err=xpcall(function()
    handle.root=engine.GameObject("AP_LuaMod_Standin_"..serial)
    handle.root:SetActive(false)           -- nothing on the copy wakes up while it is stripped
    handle.model=engine.Object.Instantiate(handle.source,handle.root.transform)
    handle.model.name="standin"
    strip(handle.model,engine.MonoBehaviour,true)
  end,debug.traceback)
  if not built then
    if handle.root~=nil then pcall(function()engine.Object.Destroy(handle.root)end)end
    pcall(logs.Append,"warning",MODULE,"acquire","替身创建失败："..tostring(actor),tostring(err))
    return nil,"替身创建失败"
  end
  live[handle]=true
  return handle
end
-- One step per call: components are destroyed at the end of a frame, and scripts that
-- depend on each other need more than one pass.
function M.Ready(handle)
  if handle.phase=="ready" then return true end
  if handle.phase=="gone" then return false,"替身已经移除" end
  local engine=UE()
  local ok,result=xpcall(function()
    if handle.phase=="strip" then
      handle.passes=handle.passes+1
      local left=strip(handle.model,engine.MonoBehaviour,true)
      if left==0 or handle.passes>=4 then
        strip(handle.model,engine.Animator)
        strip(handle.model,engine.Collider)
        strip(handle.model,engine.Rigidbody)
        handle.phase="place"
      end
      return nil
    end
    local placement=handle.placement
    local transform=handle.model.transform
    transform.position=engine.Vector3(placement.x,placement.y,placement.z)
    transform.rotation=engine.Quaternion.Euler(0,placement.yaw,0)
    handle.bones={}
    collect_bones(transform,handle.bones,{left=600})
    handle.weapons=drop_weapons(handle.model)
    reveal(handle.model)
    if handle.player then
      -- the real character goes invisible: only one module may do that to it at a time
      local key=handle.source:GetInstanceID()
      local token,holder=leases.Acquire(key,MODULE)
      if not token then return {busy=holder}end
      handle.lease={key=key,token=token}
      set_renderers(handle,false)
    end
    handle.root:SetActive(true)
    tune_cloth(handle.model)
    handle.phase="ready"
    return true
  end,debug.traceback)
  if not ok then
    pcall(logs.Append,"warning",MODULE,"ready","替身准备失败："..tostring(handle.actor),tostring(result))
    return false,"替身准备失败"
  end
  if type(result)=="table" and result.busy then
    return false,"当前角色正被另一个功能接管（"..tostring(result.busy).."）"
  end
  return result
end
function M.Release(handle)
  if handle.phase=="gone" then return true end
  handle.phase="gone"
  live[handle]=nil
  set_renderers(handle,true)
  if handle.lease then leases.Release(handle.lease.key,MODULE,handle.lease.token);handle.lease=nil end
  local root=handle.root
  handle.root=nil;handle.model=nil;handle.bones=nil
  if root~=nil then pcall(function()UE().Object.Destroy(root)end)end
  return true
end
function M.Count()
  local count=0
  for _ in pairs(live)do count=count+1 end
  return count
end
-- How the hidden real character is doing: renderers hidden at the start, renderers found
-- later (a weapon attached meanwhile), and how often something had switched one back on.
function M.HideStatus()
  for handle in pairs(live)do
    if handle.hidden then
      return {hiding=true,renderers=#handle.hidden,found_later=handle.hide_found,restored=handle.hide_restored,
        method=force_flag==false and "enabled" or "forceRenderingOff",per_frame=render_beat.Running()}
    end
  end
  return {hiding=false}
end
local listener=require("ext.foundation.lifecycle.listener")
listener.New(require("ext.utils.beat").Update,M.KeepHidden,function(stop)
  lifecycle.AddCleanup(stop,"stop keeping the real character hidden",MODULE)
end)
-- Whatever is still on stage when this module goes: the stand-ins are destroyed and the
-- real character is shown again.
lifecycle.AddCleanup(function()
  local handles={}
  for handle in pairs(live)do handles[#handles+1]=handle end
  for _,handle in ipairs(handles)do M.Release(handle)end
  leases.ReleaseAll(MODULE)              -- anything a previous load of this module lost track of
  return true
end,"remove dance stand-ins",MODULE)
return M
