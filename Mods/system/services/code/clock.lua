-- Wall clock (local time) and a monotonic clock for timers.
local M = {}
local now = os.time
function M.Configure(value) now = value or os.time end
function M.Now() return now() end
function M.Format(epoch, pattern)
  return os.date(pattern or "%Y-%m-%d %H:%M:%S", epoch or now())
end
function M.Day(epoch) return M.Format(epoch, "%Y-%m-%d") end
-- Today first, then the six previous days.
function M.RecentDays(epoch)
  local result = {}
  -- Midday avoids a DST transition changing the date chosen by 24-hour steps.
  local date = os.date("*t", epoch or now())
  local noon = os.time({ year = date.year, month = date.month, day = date.day, hour = 12 })
  for i = 0, 6 do result[#result + 1] = os.date("%Y-%m-%d", noon - i * 86400) end
  return result
end
-- Seconds since the game started; falls back to CPU time while CS is not usable yet.
function M.Monotonic()
  local ok, value = pcall(function() return tonumber(CS.UnityEngine.Time.realtimeSinceStartup) end)
  return ok and value or os.clock()
end
return M
