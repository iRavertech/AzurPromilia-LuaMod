-- Camera arithmetic, pure Lua (no game access; tested offline in tests\system_test.lua).
--
-- A camera pose is { x, y, z, yaw, pitch, roll, fov } in Unity's world: metres, y up,
-- angles in degrees as Transform.eulerAngles has them (pitch > 0 looks down, yaw turns
-- clockwise seen from above, 0 = looking along +z).
local M={}
local rad,deg,sin,cos,sqrt,atan2=math.rad,math.deg,math.sin,math.cos,math.sqrt,math.atan

local function clamp(value,low,high)return value<low and low or(value>high and high or value)end
M.Clamp=clamp
-- An angle in (-180, 180].
function M.Wrap(angle)
  angle=angle%360
  if angle>180 then angle=angle-360 end
  return angle
end
-- From a to b the short way round.
function M.LerpAngle(a,b,t)return a+M.Wrap(b-a)*t end
function M.Smooth(t)t=clamp(t,0,1);return t*t*(3-2*t)end

-- Unity's Quaternion.Euler(pitch, yaw, roll): roll about z, then pitch about x, then yaw about y.
function M.Quat(pitch,yaw,roll)
  local hx,hy,hz=rad(pitch or 0)*0.5,rad(yaw or 0)*0.5,rad(roll or 0)*0.5
  local sx,cx,sy,cy,sz,cz=sin(hx),cos(hx),sin(hy),cos(hy),sin(hz),cos(hz)
  -- q = qy * qx * qz
  local x=cy*sx*cz+sy*cx*sz
  local y=sy*cx*cz-cy*sx*sz
  local z=cy*cx*sz-sy*sx*cz
  local w=cy*cx*cz+sy*sx*sz
  return x,y,z,w
end
-- Where the camera looks, and its right hand (level: roll does not tilt the movement).
function M.Forward(yaw,pitch)
  local y,p=rad(yaw),rad(pitch)
  return sin(y)*cos(p),-sin(p),cos(y)*cos(p)
end
function M.Right(yaw)
  local y=rad(yaw)
  return cos(y),0,-sin(y)
end
-- Yaw and pitch that look along (dx, dy, dz).
function M.LookAngles(dx,dy,dz)
  local flat=sqrt(dx*dx+dz*dz)
  if flat<1e-6 and math.abs(dy)<1e-6 then return 0,0 end
  return deg(atan2(dx,dz)),deg(atan2(-dy,flat))
end
-- (x, z) turned by `angle` degrees about the y axis (the same sense as yaw).
function M.RotateY(x,z,angle)
  local a=rad(angle)
  local c,s=cos(a),sin(a)
  return x*c+z*s,-x*s+z*c
end
function M.Copy(pose)
  return {x=pose.x,y=pose.y,z=pose.z,yaw=pose.yaw,pitch=pose.pitch,roll=pose.roll or 0,fov=pose.fov}
end

-- One frame of free flight. input: forward, right, up, roll, zoom in -1..1; look_x, look_y in
-- degrees already scaled; fast, slow booleans. options: speed (m/s), roll_speed, zoom_speed
-- (deg/s), fov_min, fov_max. The pose is changed in place and returned.
function M.Fly(pose,input,dt,options)
  dt=clamp(tonumber(dt)or 0,0,0.1)                        -- a hitch must not throw the camera away
  local speed=(options.speed or 5)*(input.fast and 4 or 1)*(input.slow and 0.25 or 1)
  pose.yaw=M.Wrap(pose.yaw+(input.look_x or 0))
  pose.pitch=clamp(pose.pitch+(input.look_y or 0),-89,89)
  pose.roll=M.Wrap((pose.roll or 0)+(input.roll or 0)*(options.roll_speed or 45)*dt)
  pose.fov=clamp(pose.fov+(input.zoom or 0)*(options.zoom_speed or 30)*dt,options.fov_min or 10,options.fov_max or 120)
  local fx,fy,fz=M.Forward(pose.yaw,pose.pitch)
  local rx,_,rz=M.Right(pose.yaw)
  local f,r,u=input.forward or 0,input.right or 0,input.up or 0
  local step=speed*dt
  pose.x=pose.x+(fx*f+rx*r)*step
  pose.y=pose.y+(fy*f+u)*step
  pose.z=pose.z+(fz*f+rz*r)*step
  return pose
end
-- Keeps the pose within `radius` metres of the anchor (streaming stops drawing far away).
function M.Leash(pose,anchor,radius)
  if not anchor or not radius then return pose,false end
  local dx,dy,dz=pose.x-anchor.x,pose.y-anchor.y,pose.z-anchor.z
  local distance=sqrt(dx*dx+dy*dy+dz*dz)
  if distance<=radius then return pose,false end
  local k=radius/distance
  pose.x,pose.y,pose.z=anchor.x+dx*k,anchor.y+dy*k,anchor.z+dz*k
  return pose,true
end
-- A camera on a sphere round `target` (yaw/pitch as seen from the camera), looking at it.
function M.Orbit(target,yaw,pitch,distance,roll,fov)
  local fx,fy,fz=M.Forward(yaw,pitch)
  return {x=target.x-fx*distance,y=target.y-fy*distance,z=target.z-fz*distance,yaw=M.Wrap(yaw),pitch=pitch,
    roll=roll or 0,fov=fov}
end

-- Moving through saved camera spots: Catmull-Rom through the positions, angles and field of
-- view eased between neighbours, `segment` seconds per hop, eased in and out over the whole
-- path. Returns the pose at `time` and whether the path is over.
local function catmull(p0,p1,p2,p3,t)
  local t2,t3=t*t,t*t*t
  return 0.5*((2*p1)+(-p0+p2)*t+(2*p0-5*p1+4*p2-p3)*t2+(-p0+3*p1-3*p2+p3)*t3)
end
function M.PathSample(spots,time,segment)
  local count=#spots
  if count==0 then return nil,true end
  if count==1 then return M.Copy(spots[1]),true end
  segment=math.max(0.2,tonumber(segment)or 3)
  local total=segment*(count-1)
  local done=time>=total
  local progress=M.Smooth(clamp(time/total,0,1))*(count-1)
  local index=math.min(count-2,math.floor(progress))   -- the last hop ends at t = 1
  local t=progress-index
  local i1,i2=index+1,index+2
  local p0,p1,p2,p3=spots[math.max(1,i1-1)],spots[i1],spots[i2],spots[math.min(count,i2+1)]
  local pose={}
  for _,key in ipairs({"x","y","z"})do pose[key]=catmull(p0[key],p1[key],p2[key],p3[key],t)end
  pose.yaw=M.Wrap(M.LerpAngle(p1.yaw,p2.yaw,t))
  pose.pitch=p1.pitch+(p2.pitch-p1.pitch)*t
  pose.roll=M.LerpAngle(p1.roll or 0,p2.roll or 0,t)
  pose.fov=p1.fov+(p2.fov-p1.fov)*t
  return pose,done
end
return M
