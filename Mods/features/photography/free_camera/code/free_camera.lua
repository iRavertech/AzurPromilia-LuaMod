-- Free camera (自由相机): fly the view around without moving the character.
--
--   fly     W/S forward-back, A/D sideways, E/Q up-down, Shift faster, Ctrl slower;
--           look with the arrow keys, or move the mouse while holding its right button;
--           Z/C roll, X levels it; [ / ] (or the wheel with the right button held) zoom
--   orbit   circles the current character: look keys / mouse turn round it, W/S nearer-farther
--   path    flies through the saved camera spots of this scene in order, then stops at the last
--
-- Only the picture moves: the camera is taken through ext.utils.camera_rig (written before
-- each frame is drawn; the game's own camera goes on underneath and is back the moment the
-- free camera is off). The game's controls are switched off while flying
-- (ext.services.input_block) so the keys do not also walk the character; the character
-- itself is never moved, and nothing is sent anywhere. The view is kept within
-- max_distance metres of the character, where the game still draws the world.
local lifecycle=require("ext.utils.lifecycle")
local listener=require("ext.foundation.lifecycle.listener")
local beat=require("ext.utils.beat")
local keyboard=require("ext.utils.keyboard")
local storage=require("ext.services.storage")
local logs=require("ext.services.logs")
local maths=require("ext.utils.camera_math")
local rig=require("ext.utils.camera_rig")
local input_block=require("ext.services.input_block")
local config=require("config.default.free_camera")
local M={}
local MODULE="ext.camera.free_camera"
local SPOTS="runtime/camera_spots.json"
local SEGMENTS={2,3,5,8}
local MODES={fly="飞行",orbit="环绕角色",path="按机位运镜"}

-- ------------------------------------------------------------------ game ports
local game={}
local mouse_last
function game.Key(name)
  local code=name and keyboard.KeyCode[name]
  return code~=nil and keyboard.GetKey(code)
end
-- Mouse movement while the right button is held (the axis works with a locked cursor; the
-- pointer delta is the fallback when the client has no axis configured), and the wheel.
function game.Mouse()
  local input=CS.UnityEngine.Input
  local ok,held=pcall(input.GetMouseButton,1)
  if not(ok and held)then mouse_last=nil;return 0,0,0,false end
  local fine,dx,dy=pcall(function()return input.GetAxisRaw("Mouse X"),input.GetAxisRaw("Mouse Y")end)
  if not fine then dx,dy=0,0 end
  local p=input.mousePosition
  if dx==0 and dy==0 and mouse_last then dx,dy=(p.x-mouse_last.x)*0.1,(p.y-mouse_last.y)*0.1 end
  mouse_last={x=p.x,y=p.y}
  local scroll=0
  pcall(function()scroll=input.mouseScrollDelta.y end)
  return dx,dy,scroll,true
end
-- Where the current character stands (nil when there is none).
function game.Anchor()
  local ok,position=pcall(function()
    local handle=require("ext.services.contracts").Require("hero.entities").ControllingHeroEntity
    if not handle:IsValid()then return nil end
    local p=handle.entity.transform.position
    return {x=p.x,y=p.y,z=p.z}
  end)
  return ok and position or nil
end
function game.Scene()
  local ok,name=pcall(function()return CS.UnityEngine.SceneManagement.SceneManager.GetActiveScene().name end)
  return ok and name or "?"
end

local port
-- nil restores the game ports (tests pass { Key(name), Mouse(), Anchor(), Scene() }).
function M.Configure(value)port=value;return true end
local function active_port()return port or game end
local function call(name,...)
  local ok,a,b,c,d=pcall(active_port()[name],...)
  if ok then return a,b,c,d end
end

-- ------------------------------------------------------------------ state
local state={active=false,mode="fly",pose=nil,token=nil,speed=math.max(1,math.min(#config.speeds,config.speed or 3)),
  segment=config.path_segment or 3,orbit=nil,path=nil,blocked=false,release_pending=false,leashed=false,
  spots={},selected=nil,message=nil}
local function say(level,text,details)
  state.message=text
  pcall(logs.Append,level,MODULE,"camera",text,details)
end

local function load_spots()
  local value=storage.ReadJson(storage.Path(SPOTS),262144)
  if type(value)=="table" and type(value.spots)=="table" then
    for _,spot in ipairs(value.spots)do
      if type(spot)=="table" and tonumber(spot.x)and tonumber(spot.y)and tonumber(spot.z)then
        state.spots[#state.spots+1]={x=spot.x,y=spot.y,z=spot.z,yaw=tonumber(spot.yaw)or 0,pitch=tonumber(spot.pitch)or 0,
          roll=tonumber(spot.roll)or 0,fov=tonumber(spot.fov)or 60,scene=tostring(spot.scene or "?"),id=tonumber(spot.id)or #state.spots+1}
      end
    end
  end
end
local function save_spots()
  local ok,err=storage.WriteJson(storage.Path(SPOTS),{schema_version=1,spots=state.spots})
  if not ok then say("warning","机位没有保存成功",tostring(err))end
  return ok
end
local function scene_spots()
  local scene=call("Scene")or "?"
  local list={}
  for _,spot in ipairs(state.spots)do if spot.scene==scene then list[#list+1]=spot end end
  return list,scene
end

-- ------------------------------------------------------------------ per frame
local function sign(a,b)return(call("Key",a)and 1 or 0)-(call("Key",b)and 1 or 0)end
local function read_input(dt)
  local keys=config.keys
  local dx,dy,scroll=call("Mouse")
  dx,dy,scroll=tonumber(dx)or 0,tonumber(dy)or 0,tonumber(scroll)or 0
  local look=config.key_look or 90
  local mouse=config.mouse_look or 2
  return {forward=sign(keys.forward,keys.back),right=sign(keys.right,keys.left),up=sign(keys.up,keys.down),
    look_x=sign(keys.look_right,keys.look_left)*look*dt+dx*mouse,
    look_y=sign(keys.look_down,keys.look_up)*look*dt-dy*mouse,
    roll=sign(keys.roll_left,keys.roll_right),zoom=sign(keys.zoom_out,keys.zoom_in),scroll=scroll,
    level=call("Key",keys.level)==true,fast=call("Key",keys.fast)==true,slow=call("Key",keys.slow)==true}
end
local function frame(dt,game_pose)
  if not state.active then return nil end
  if not state.pose then state.pose=game_pose and maths.Copy(game_pose)or nil end
  if not state.pose then return nil end
  dt=math.max(0,math.min(0.1,tonumber(dt)or 0))
  if state.mode=="path" and state.path then
    state.path.time=state.path.time+dt
    local pose,done=maths.PathSample(state.path.spots,state.path.time,state.segment)
    if pose then state.pose=pose end
    if done then state.mode="fly";state.path=nil;say("info","运镜结束，回到飞行")end
    return state.pose
  end
  local input=read_input(dt)
  local pose=state.pose
  if input.level then pose.roll=0 end
  if input.scroll~=0 then pose.fov=maths.Clamp(pose.fov-input.scroll*3,10,120)end
  local speed=config.speeds[state.speed]or 5
  if state.mode=="orbit" then
    local anchor=call("Anchor")
    if anchor then
      local orbit=state.orbit
      orbit.yaw=maths.Wrap(orbit.yaw+input.look_x+input.right*60*dt)
      orbit.pitch=maths.Clamp(orbit.pitch+input.look_y+input.up*45*dt,-80,80)
      orbit.distance=maths.Clamp(orbit.distance-input.forward*speed*dt*(input.fast and 4 or 1),0.6,40)
      pose.fov=maths.Clamp(pose.fov+input.zoom*30*dt,10,120)
      local target={x=anchor.x,y=anchor.y+orbit.height,z=anchor.z}
      local placed=maths.Orbit(target,orbit.yaw,orbit.pitch,orbit.distance,pose.roll,pose.fov)
      state.pose=placed
      return placed
    end
  end
  maths.Fly(pose,input,dt,{speed=speed,roll_speed=45,zoom_speed=30,fov_min=10,fov_max=120})
  local _,leashed=maths.Leash(pose,call("Anchor"),config.max_distance or 120)
  state.leashed=leashed
  return pose
end

-- ------------------------------------------------------------------ on / off
local function block(on)
  if on then
    if config.block_game_input==false then return end
    local ok,why=input_block.Hold(MODULE)
    state.blocked=ok==true
    if not ok then say("warning","没能暂停游戏操作：飞行时按键也会让角色走动",tostring(why))end
  else
    local ok=input_block.Release(MODULE)
    state.release_pending=not ok
    if ok then state.blocked=false end
  end
end
function M.Start()
  if state.active then return true end
  local token,holder=rig.Take(MODULE,frame)
  if not token then return false,"相机正被另一个功能使用（"..tostring(holder).."）" end
  state.token=token;state.active=true;state.mode="fly";state.path=nil
  state.pose=rig.GamePose()
  block(true)
  say("info","自由相机已开启")
  return true
end
function M.Stop()
  if not state.active then return true end
  state.active=false;state.path=nil
  if state.token then rig.Release(state.token);state.token=nil end
  block(false)
  say("info","自由相机已关闭，画面回到游戏相机")
  return true
end
function M.Toggle()if state.active then return M.Stop()end;return M.Start()end
function M.Active()return state.active end

function M.SetMode(mode)
  if not MODES[mode]then return false,"未知模式："..tostring(mode)end
  if not state.active then local ok,why=M.Start();if not ok then return false,why end end
  if mode=="orbit" then
    local anchor=call("Anchor")
    if not anchor then return false,"没有当前角色，不能环绕" end
    local pose=state.pose or rig.GamePose()or {x=anchor.x,y=anchor.y+2,z=anchor.z-4,yaw=0,pitch=10,roll=0,fov=60}
    local height=1.2
    local dx,dy,dz=anchor.x-pose.x,anchor.y+height-pose.y,anchor.z-pose.z
    local yaw,pitch=maths.LookAngles(dx,dy,dz)
    state.orbit={yaw=yaw,pitch=maths.Clamp(pitch,-80,80),distance=maths.Clamp(math.sqrt(dx*dx+dy*dy+dz*dz),0.6,40),height=height}
    state.pose=pose
  elseif mode=="path" then
    local list=scene_spots()
    if #list<2 then return false,"这个场景至少要有两个机位才能运镜" end
    state.path={spots=list,time=0}
  else
    state.path=nil
  end
  state.mode=mode
  return true,"模式："..MODES[mode]
end

-- ------------------------------------------------------------------ spots
function M.SaveSpot()
  if not state.active or not state.pose then return false,"先开启自由相机，飞到想要的位置再保存" end
  local list,scene=scene_spots()
  if #list>=(config.max_spots or 8)then return false,"这个场景的机位已满（"..(config.max_spots or 8).." 个），先删掉一个" end
  local id=0
  for _,spot in ipairs(state.spots)do id=math.max(id,spot.id or 0)end
  local spot=maths.Copy(state.pose)
  spot.scene=scene;spot.id=id+1
  state.spots[#state.spots+1]=spot
  state.selected=spot.id
  save_spots()
  return true,"已保存机位 "..spot.id
end
local function find_spot(id)
  for index,spot in ipairs(state.spots)do if spot.id==id then return spot,index end end
end
function M.GoToSpot(id)
  local spot=find_spot(id or state.selected)
  if not spot then return false,"先在列表里选一个机位" end
  if not state.active then local ok,why=M.Start();if not ok then return false,why end end
  state.mode="fly";state.path=nil
  state.pose=maths.Copy(spot)
  return true,"已到机位 "..spot.id
end
function M.DeleteSpot(id)
  local spot,index=find_spot(id or state.selected)
  if not spot then return false,"先在列表里选一个机位" end
  table.remove(state.spots,index)
  state.selected=nil
  save_spots()
  return true,"已删除机位 "..spot.id
end

-- ------------------------------------------------------------------ tick and page
local pressed=keyboard.Edge()
local function tick()
  if config.toggle_key and pressed(keyboard.KeyCode[config.toggle_key])then
    local ok,why=M.Toggle()
    if not ok then say("warning",why)end
  end
  if state.release_pending then block(false)end
  if state.active then
    if not rig.Owns(state.token)then
      -- the camera went back to the game without us (module reload, cleanup elsewhere)
      state.active=false;state.token=nil;block(false)
    else
      rig.Tick()
    end
  end
end

local function fmt(value)return string.format("%.1f",value)end
function M.GetStatus()
  local pose=state.pose
  return {active=state.active,mode=state.mode,speed=config.speeds[state.speed],pose=pose and maths.Copy(pose)or nil,
    blocked=state.blocked,leashed=state.leashed,spots=#state.spots,selected=state.selected,segment=state.segment,
    message=state.message,rig=rig.GetStatus()}
end
local function toolkit()return package.loaded["ext.tools.toolkit"]end
require("ext.ui.feature_menu").RegisterPage("free_camera",{
  Describe=function()
    local list,scene=scene_spots()
    local lines={}
    if state.active then
      local pose=state.pose
      lines[1]="自由相机：开 · "..MODES[state.mode].." · 速度 "..tostring(config.speeds[state.speed]).." 米/秒"
      if pose then
        lines[#lines+1]=string.format("位置 (%s, %s, %s) · 朝向 %d° 俯仰 %d° 滚转 %d° · 视野 %d°",fmt(pose.x),fmt(pose.y),
          fmt(pose.z),math.floor(pose.yaw+0.5),math.floor(pose.pitch+0.5),math.floor((pose.roll or 0)+0.5),
          math.floor(pose.fov+0.5))
      end
      lines[#lines+1]=state.blocked and "游戏操作已暂停：按键只移动镜头，角色不动" or "游戏操作没有暂停：按键也会让角色走动"
      if state.leashed then lines[#lines+1]="已到离角色 "..tostring(config.max_distance or 120).." 米的边界" end
    else
      lines[1]="自由相机：关（画面是游戏自己的相机）"
    end
    lines[#lines+1]="W/S/A/D 移动 · E/Q 升降 · Shift 快 · Ctrl 慢"
    lines[#lines+1]="方向键或按住右键转视角 · Z/C 滚转 · X 摆正 · [ ] 缩放"
    if config.toggle_key then lines[#lines+1]="快捷键 "..config.toggle_key.." 开关" end
    if state.message then lines[#lines+1]="最近："..state.message end
    local items={}
    for _,spot in ipairs(list)do
      items[#items+1]={id=tostring(spot.id),label=string.format("机位 %d",spot.id),selected=spot.id==state.selected,
        detail=string.format("%s, %s, %s · 视野 %d°",fmt(spot.x),fmt(spot.y),fmt(spot.z),math.floor(spot.fov+0.5))}
    end
    local kit=toolkit()
    local on=state.active
    local actions={
      {id="toggle",label=on and "自由相机：开" or "自由相机：关",group="镜头",active=on},
      {id="mode_fly",label="飞行",group="镜头",enabled=on,active=on and state.mode=="fly"},
      {id="mode_orbit",label="环绕角色",group="镜头",active=on and state.mode=="orbit"},
      {id="speed",label="速度 "..tostring(config.speeds[state.speed]),group="镜头",enabled=on},
      {id="reset_view",label="视野复位",group="镜头",enabled=on},
      {id="snap",label="回到角色视角",group="镜头",enabled=on},
      {id="save",label="保存机位",group="机位",enabled=on and #list<(config.max_spots or 8)},
      {id="goto",label="飞到选中",group="机位",enabled=state.selected~=nil},
      {id="delete",label="删除选中",group="机位",enabled=state.selected~=nil},
      {id="path",label="按机位运镜",group="机位",enabled=#list>=2,active=on and state.mode=="path"},
      {id="segment",label="每段 "..state.segment.." 秒",group="机位"},
    }
    if kit and kit.SetGameUiHidden then
      actions[#actions+1]={id="ui",label="隐藏游戏界面",group="画面",active=kit.GameUiHidden()}
    end
    return {status=lines,actions=actions,items=items,item_action="select"}
  end,
  Invoke=function(action,argument)
    if action=="toggle" then return M.Toggle()end
    if action=="mode_fly" then return M.SetMode("fly")end
    if action=="mode_orbit" then return M.SetMode("orbit")end
    if action=="path" then return M.SetMode("path")end
    if action=="speed" then
      state.speed=state.speed%#config.speeds+1
      return true,"速度 "..tostring(config.speeds[state.speed]).." 米/秒"
    end
    if action=="segment" then
      local index=1
      for i,value in ipairs(SEGMENTS)do if value==state.segment then index=i end end
      state.segment=SEGMENTS[index%#SEGMENTS+1]
      return true,"运镜每段 "..state.segment.." 秒"
    end
    if action=="reset_view" then
      if state.pose then state.pose.roll=0;state.pose.fov=(rig.GamePose()or {}).fov or 60 end
      return true
    end
    if action=="snap" then
      local game_pose=rig.GamePose()
      if not game_pose then return false,"读不到游戏相机" end
      state.mode="fly";state.path=nil;state.pose=maths.Copy(game_pose)
      return true
    end
    if action=="save" then return M.SaveSpot()end
    if action=="goto" then return M.GoToSpot()end
    if action=="delete" then return M.DeleteSpot()end
    if action=="select" then
      local id=tonumber(argument)
      if not find_spot(id)then return false,"没有这个机位" end
      state.selected=id
      return M.GoToSpot(id)
    end
    if action=="ui" then
      local kit=toolkit()
      if not kit then return false,"便捷工具没有启用" end
      return kit.SetGameUiHidden(not kit.GameUiHidden())
    end
    return false,"未知操作："..tostring(action)
  end,
},MODULE)

load_spots()
listener.New(beat.Update,tick,function(stop)
  lifecycle.AddCleanup(stop,"stop free camera listener",MODULE)
end)
lifecycle.AddCleanup(function()
  M.Stop()
  if state.release_pending then
    local ok,why=input_block.Release(MODULE)
    if not ok then return false,{cleanup_pending=true,waiting_reason="游戏操作还没有恢复："..tostring(why)}end
  end
  return true
end,"switch the free camera off",MODULE)
return M
