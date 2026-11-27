-- Renderer-independent feature menu: which pages exist, what each one shows and what
-- can be invoked on it. A renderer (the external panel today, an in-game window later)
-- only draws Snapshot() and forwards clicks to Invoke(); it never touches features.
--
-- A feature gives its page a provider:
--   menu.RegisterPage("dance", {
--     Describe = function() return {
--       status  = { "one line of text", ... },
--       actions = { { id = "toggle", label = "播放", enabled = true,
--                     group = "播放",     -- optional: buttons of one group sit together under this label
--                     active = true },   -- optional: a switch that is on (drawn highlighted)
--                   ... },
--       items   = { { id = "demo:main", label = "…", selected = true, checked = nil }, ... },
--       item_action = "select",          -- action invoked with the item's id
--     } end,
--     Invoke = function(action, argument) return true | false, "message" end,
--   }, "ext.owner.module")
-- The page itself must be declared in ext.ui.feature_registry. Describe is called a few
-- times per second while a renderer is attached: it must only read cheap state.
local registry=require("ext.ui.feature_registry")
local lifecycle=require("ext.utils.lifecycle")
local logs=require("ext.services.logs")
local M={}
local MODULE="ext.ui.feature_menu"
local providers={}
local revision=0
local function selection()return require("ext.activation.selection")end

function M.RegisterPage(page,provider,owner)
  assert(type(page)=="string" and type(provider)=="table" and type(provider.Describe)=="function",
    "menu page needs an id and a provider with Describe")
  assert(provider.Invoke==nil or type(provider.Invoke)=="function","menu page Invoke must be a function")
  assert(registry.Rendering()[page],"menu page is not declared in the feature registry: "..page)
  assert(providers[page]==nil,"menu page already has a provider: "..page)
  local entry={provider=provider,owner=owner or lifecycle.CurrentModule()or"unknown"}
  providers[page]=entry;revision=revision+1
  lifecycle.AddCleanup(function()
    if providers[page]==entry then providers[page]=nil;revision=revision+1 end
    return true
  end,"unregister menu page "..page,entry.owner)
  return true
end
function M.PageAvailable(page)return registry.PageAvailable(page,selection().HasAny)end

local function text(value)return type(value)=="string" and value or tostring(value)end
local function normalize(value)
  local result={status={},actions={},items={}}
  if type(value.item_action)=="string" then result.item_action=value.item_action end
  for _,line in ipairs(value.status or {})do result.status[#result.status+1]=text(line)end
  for _,action in ipairs(value.actions or {})do
    if type(action)=="table" and action.id~=nil then
      local row={id=text(action.id),label=text(action.label or action.id),enabled=action.enabled~=false}
      if type(action.group)=="string" and action.group~="" then row.group=action.group end
      if action.active==true then row.active=true end
      result.actions[#result.actions+1]=row
    end
  end
  for _,item in ipairs(value.items or {})do
    if type(item)=="table" and item.id~=nil then
      local row={id=text(item.id),label=text(item.label or item.id),selected=item.selected==true}
      if item.detail~=nil then row.detail=text(item.detail)end
      if type(item.checked)=="boolean" then row.checked=item.checked end
      result.items[#result.items+1]=row
    end
  end
  return result
end
function M.Describe(page)
  local entry=providers[page]
  if not entry then return {status={"这个页面的功能模块没有提供界面内容"},actions={},items={}}end
  local ok,value=xpcall(entry.provider.Describe,debug.traceback)
  if ok and type(value)=="table" then
    local normalized,result=pcall(normalize,value)
    if normalized then return result end
    value=result
  end
  pcall(logs.Append,"warning",MODULE,"describe","页面状态读取失败："..page,tostring(value))
  return {status={"页面状态读取失败，请查看日志"},actions={},items={},failed=true}
end
function M.Invoke(page,action,argument)
  if type(page)~="string" or type(action)~="string" then return false,"指令格式不正确" end
  if not registry.Rendering()[page]or not M.PageAvailable(page)then return false,"页面不可用："..tostring(page)end
  local entry=providers[page]
  if not entry or not entry.provider.Invoke then return false,"这个页面没有可执行的操作" end
  local operation=logs.BeginOperation("menu")
  local ok,result,message=xpcall(entry.provider.Invoke,debug.traceback,action,argument)
  logs.EndOperation(operation)
  revision=revision+1
  if not ok then
    pcall(logs.Append,"error",MODULE,"invoke","菜单操作失败："..page.."/"..action,tostring(result))
    return false,"操作失败，请查看日志"
  end
  if result==false then return false,message and text(message)or"操作未执行" end
  return true,message and text(message)or nil
end
-- Everything a renderer needs: categories in navigation order, each with its available
-- pages and their current content.
-- Describing a page can cost something (a page may measure, or count as "being looked
-- at"), so a renderer that shows one page asks for that one only:
--   Snapshot()                      every page with its content (the external panel)
--   Snapshot({ current = "page" })  content for that page only (the first available page
--                                   when it is false or not available); the others carry
--                                   just their labels and deferred = true
--   Snapshot({ light = true })      labels only
--   Snapshot({ background = true }) every page, but nobody is looking: while it runs
--                                   Background() is true, and a page that does work only
--                                   for a viewer (measuring, keeping a reading fresh) skips it
local EMPTY={status={},actions={},items={}}
local background=false
function M.Background()return background end
local build_snapshot
function M.Snapshot(options)
  options=options or {}
  local before=background
  background=options.background==true
  local ok,value=xpcall(build_snapshot,debug.traceback,options)
  background=before
  if not ok then error(value,0)end
  return value
end
build_snapshot=function(options)
  local groups=registry.Navigation()
  local built=registry.Build(function(names)return names end,{})
  local only=options.current~=nil or options.light==true
  local target
  if options.current~=nil and not options.light then
    local first
    for _,group in ipairs(groups)do
      for _,child in ipairs(group.children or {})do
        if M.PageAvailable(child.page)then
          first=first or child.page
          if child.page==options.current then target=child.page end
        end
      end
    end
    target=target or first
  end
  local categories={}
  for _,group in ipairs(groups)do
    local pages={}
    for _,child in ipairs(group.children or {})do
      if M.PageAvailable(child.page)then
        local described=not only or child.page==target
        local content=described and M.Describe(child.page)or EMPTY
        pages[#pages+1]={id=child.page,label=child.label,caption=built.labels[child.page]or child.label,
          summary=built.pages[child.page]and built.pages[child.page].summary or nil,
          status=content.status,actions=content.actions,items=content.items,item_action=content.item_action,
          deferred=(not described)or nil}
      end
    end
    if #pages>0 then categories[#categories+1]={id=group.id,label=group.label,pages=pages}end
  end
  return {categories=categories}
end
-- Compatibility points used by the loader and the option registry.
function M.Refresh()revision=revision+1 end
function M.Revision()return revision end
function M.OptionBindings()return {}end
function M.RecoverAfterCleanup()return true end
return M
