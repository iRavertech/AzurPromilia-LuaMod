-- Dependency phases shared by resolution and explanations. No runtime access.
local M={}
local sections={
  {key="requires",phase="initialization",label="必需前置"},
  {key="ui_requires",phase="page",label="页面按需前置"},
  {key="runtime_requires",phase="operation",label="运行按需前置"},
}
function M.InitializationKey()return sections[1].key end
function M.DeferredFields()
  local result={};for i=2,#sections do result[#result+1]=sections[i].key end;return result
end
function M.DisplaySections()
  local result={}
  for _,section in ipairs(sections)do
    result[#result+1]={section.key,section.label,phase=section.phase}
  end
  return result
end
return M
