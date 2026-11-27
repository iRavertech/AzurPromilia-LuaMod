-- Elapsed game time for an owned clip, with pause, seek and intro/loop boundaries.
local M={}
local function finite(x)return type(x)=="number" and x==x and math.abs(x)<math.huge end
function M.New(duration,now,position,loop,loop_start)
  assert(finite(duration) and duration>0 and finite(now) and finite(position),"invalid owned clip clock")
  assert(loop_start==nil or (loop==true and finite(loop_start) and loop_start>=0 and loop_start<duration),"invalid intro/loop boundary")
  local c={duration=duration,anchor=now,position=position,paused=false,loop=loop==true,loop_start=loop_start}
  function c:Sample(time)
    assert(finite(time),"invalid game clock time")
    local t=self.position+(self.paused and 0 or math.max(0,time-self.anchor))
    if self.loop_start~=nil then
      if t<self.duration then return math.max(0,t) end
      return self.loop_start+(t-self.loop_start)%(self.duration-self.loop_start)
    end
    if self.loop then return t%self.duration end
    return math.max(0,math.min(self.duration,t))
  end
  function c:Set(position,time,paused)
    assert(finite(position) and finite(time),"invalid clip clock seek")
    self.position=math.max(0,math.min(self.duration,position));self.anchor=time;self.paused=paused==true
  end
  return c
end
return M
