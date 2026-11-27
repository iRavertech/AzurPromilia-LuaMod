-- Shared byte-bounded UTF8 cut only. Caller owns sanitizing and presentation.
local M={}
function M.Truncate(value,limit,suffix)
  local text=tostring(value or "")
  if #text<=limit then return text end
  local cut=limit
  local next_byte=text:byte(cut+1)
  if next_byte and next_byte>=128 and next_byte<192 then
    while cut>0 and text:byte(cut)>=128 and text:byte(cut)<192 do cut=cut-1 end
    cut=cut-1
  end
  return text:sub(1,math.max(0,cut))..(suffix or "")
end
return M
