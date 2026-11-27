-- Navigation data only. Availability is supplied by the feature controller.
local M = {}
local groups,contexts=require("ext.ui.feature_registry").Navigation()
function M.Rows(available, current, expanded, selected_group)
  local rows = {}
  for _, group in ipairs(groups) do
    local children, active = {}, contexts[current]==group.id or selected_group==group.id
    for _, child in ipairs(group.children or {}) do
      if available(child.page) then children[#children+1]=child end
      if child.page == current then active=true end
    end
    if #children>0 then
      local open = expanded[group.id]
      if open == nil then open=active end
      rows[#rows+1]={id=group.id,label=group.label,
        branch=true,open=open,active=active,contains_current=active}
      if open then
        for _, child in ipairs(children) do
          rows[#rows+1]={id=child.page,label=child.label,page=child.page,depth=1,active=child.page==current}
        end
      end
    end
  end
  return rows
end
function M.Select(item, expanded)
  if item.branch then
    -- One expanded category keeps the complete second level clickable without
    -- squeezing a growing menu into progressively smaller hit areas.
    for _, group in ipairs(groups) do expanded[group.id]=false end
    expanded[item.id]=not item.open
    return "home",item.id
  end
  return item.page,nil
end
return M
