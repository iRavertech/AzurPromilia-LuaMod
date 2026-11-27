-- Pure contract for accepting a verified core-only fallback after a failed request.
-- It does not claim game UI or native restoration acceptance.
local M = {}
function M.Evaluate(value)
  if value.requested_applied == true then
    return {requested_applied=true,runtime_available=true,recovery=nil}
  end
  local health, selection = value.health, value.selection
  local report = value.report
  local acceptable = type(health)=="table" and health.state=="fallback"
    and type(selection)=="table" and type(selection.explicit)=="table"
    and next(selection.explicit)==nil and type(selection.effective)=="table"
    and type(report)=="table" and report==value.active_report
    and report.errorCount==0 and value.verified==true
    and value.root==value.expected_root
    and type(value.allowed_core)=="table" and type(selection.order)=="table"
    and type(selection.options)=="table" and next(selection.options)==nil
  if acceptable then
    local seen={}
    for _,name in ipairs(selection.order)do
      if not value.allowed_core[name] or seen[name] then acceptable=false;break end
      seen[name]=true
    end
    for name,enabled in pairs(selection.effective)do
      if enabled and not value.allowed_core[name]then acceptable=false;break end
    end
    for name in pairs(value.allowed_core)do
      if not selection.effective[name]then acceptable=false;break end
    end
  end
  return {requested_applied=false,runtime_available=acceptable==true,
    recovery=acceptable and "blank_fallback" or nil,error=value.error}
end
return M
