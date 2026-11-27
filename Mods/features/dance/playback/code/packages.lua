-- Optional song packages own their declarations, controllers and resources.
-- A package is the folder features/dance/songs/<id>/ ; it exists for the feature as soon
-- as its declaration features/dance/songs/<id>/code/package.lua has a module ID in
-- system/storage/layout.lua. Load/Unload/Reload take a package ID; Refresh detects
-- registered or removed packages. A failed cleanup keeps its module handles and shows
-- up in Errors() for a retry.
--
-- Declaration (pure data):
--   return { id = "<folder name>", name = "显示名", order = 1,
--     controller = "ext.dances.<id>",        -- optional module with OnStart/Tick/OnStop
--     bundle = "<resource bundle id>",       -- optional, must be unique
--     actions = { { id = "main", name = "动作名", duration = 123.4,
--                   loop = false, loop_start = nil, ... backend-specific fields ... } } }
local paths=require('ext.utils.paths')
local lifecycle=require('ext.utils.lifecycle')
local M={}
local roots=rawget(_G,'__EXT_DANCE_PACKAGE_CONTROL')or{}
local root=paths.LuaRoot()
roots[root]=roots[root]or{disabled={}}
local control=roots[root]
rawset(_G,'__EXT_DANCE_PACKAGE_CONTROL',roots)
local songs,initialized,refreshing={},false,false
local removing,issues={},{}
local by_bundle,ordered,ordered_revision={},nil,-1
local revision=0
local function token(value)
 return type(value)=='string'and #value>0 and #value<=96 and value:match('^[a-z0-9_%-]+$')~=nil
end
local function readable(path)
 if not path then return false end
 local file=paths.Open(path,'rb');if not file then return false end
 file:close();return true
end
local function validate(id,song)
 assert(type(song)=='table'and song.id==id,'舞蹈包标识必须与目录名一致')
 assert(type(song.name)=='string'and song.name~=''and #song.name<=160,'舞蹈包名称无效')
 assert(song.controller==nil or type(song.controller)=='string','舞蹈包控制器无效')
 assert(song.bundle==nil or(type(song.bundle)=='string'and song.bundle~=''and not song.bundle:find('[%c]')),'舞蹈资源包标识无效')
 assert(song.order==nil or type(song.order)=='number','舞蹈包排序无效')
 assert(type(song.actions)=='table'and #song.actions>=1 and #song.actions<=64,'舞蹈包需要 1-64 个动作')
 local ids={}
 for _,action in ipairs(song.actions)do
  assert(type(action)=='table'and token(action.id)and not ids[action.id],'动作标识无效或重复')
  ids[action.id]=true
  assert(type(action.name)=='string'and action.name~=''and #action.name<=160,'动作名称无效：'..action.id)
  assert(type(action.duration)=='number'and action.duration==action.duration and action.duration>0
   and action.duration<=1800,'动作时长无效：'..action.id)
  assert(action.loop==nil or type(action.loop)=='boolean','loop 必须是布尔值：'..action.id)
  assert(action.loop_start==nil or(action.loop==true and type(action.loop_start)=='number'
   and action.loop_start>=0 and action.loop_start<action.duration),'循环起点无效：'..action.id)
 end
end
-- A package folder is features/dance/songs/<id> or, one level down so that no folder
-- grows past eight entries, features/dance/songs/<group>/<id>.
local function descriptors()
 local result,folders={},{}
 for name,row in pairs(paths.definition.modules)do
  if row[1]=='production'then
   local folder,id=row[2]:match('^(features/dance/songs/([%w_%-]+))/code/package%.lua$')
   if not id then folder,id=row[2]:match('^(features/dance/songs/[%w_%-]+/([%w_%-]+))/code/package%.lua$')end
   if id then result[id]=name;folders[id]=folder end
  end
 end
 return result,folders
end
-- Folder of a package under the Lua root ("features/dance/songs/…/<id>"), or nil.
function M.Folder(id)
 local _,folders=descriptors()
 return folders[id]
end
function M.ModuleNames(id)
 local prefix=(M.Folder(id)or('features/dance/songs/'..id))..'/'
 local names={}
 for name,row in pairs(paths.definition.modules)do
  if row[1]=='production'and row[2]:sub(1,#prefix)==prefix then names[name]=true end
 end
 return names
end
-- Loads a package module with its catalog prerequisites, each under lifecycle tracking.
function M.Require(name)
 local catalog=require('config.default.lua_catalog')
 local visiting={}
 local function load_module(module)
  if package.loaded[module]then return package.loaded[module]end
  assert(not visiting[module],'舞蹈模块依赖成环：'..module);visiting[module]=true
  local entry=catalog.entries[module]
  for _,dependency in ipairs(entry and entry.requires or{})do load_module(dependency)end
  local ok,value=lifecycle.RequireTracked(module)
  visiting[module]=nil;assert(ok,value);return value
 end
 return load_module(name)
end
function M.Unload(id,automatic)
 assert(type(id)=='string'and id:match('^[%w_%-]+$'),'舞蹈包标识无效')
 local song=songs[id]
 if not automatic then control.disabled[id]=true end
 removing[id]=true
 local ok,why=xpcall(function()
  local registry=package.loaded['ext.dances.registry']
  if registry and song then
   local detached,error_message=registry.DetachPackage(song);assert(detached,error_message)
  end
  local names=M.ModuleNames(id)
  local complete,message=lifecycle.UnloadOwners(names);assert(complete,message)
  local cast=package.loaded['ext.dances.dance_cast']
  if cast and cast.PackageDetached then
   local released,release_message=cast.PackageDetached(id);assert(released~=false,release_message)
  end
  for name in pairs(names)do package.loaded[name]=nil end
  for bundle,owner in pairs(by_bundle)do if owner==id then by_bundle[bundle]=nil end end
  songs[id]=nil;removing[id]=nil;issues[id]=nil;revision=revision+1
 end,debug.traceback)
 if not ok then issues[id]=tostring(why)end
 return ok,not ok and tostring(why)or nil
end
function M.Refresh()
 if refreshing then return true end
 refreshing=true
 local ok,why=xpcall(function()
  local found=descriptors()
  local missing={}
  for id,song in pairs(songs)do
   if removing[id]or not found[id]or not readable(paths.Module(found[id]))
     or(song.controller and not readable(paths.Module(song.controller)))then missing[#missing+1]=id end
  end
  for _,id in ipairs(missing)do
   local stopped,message=M.Unload(id,true)
   if not stopped then issues[id]=message end
  end
  for id,name in pairs(found)do
   if not control.disabled[id]and not removing[id]and not songs[id]and readable(paths.Module(name))then
    local loaded,song=pcall(require,name)
    local valid,reason=false,song
    if loaded then valid,reason=pcall(validate,id,song)end
    if valid and song.controller and not readable(paths.Module(song.controller))then
     valid=false;reason='舞蹈包控制器未登记或文件缺失：'..song.controller
    end
    if valid and song.bundle and by_bundle[song.bundle]and by_bundle[song.bundle]~=id then
     valid=false;reason='舞蹈资源包标识已占用：'..song.bundle
    end
    if valid then
     songs[id]=song
     if song.bundle then by_bundle[song.bundle]=id end
     issues[id]=nil;revision=revision+1
    else
     local message='舞蹈包声明无效：'..id..' '..tostring(reason)
     if issues[id]~=message then
      pcall(function()require('ext.services.logs').Append('warning',name,'dance_package',message)end)
     end
     issues[id]=message;package.loaded[name]=nil
    end
   end
  end
  initialized=true
 end,debug.traceback)
 refreshing=false;return ok,not ok and tostring(why)or nil
end
local function ready()
 if not initialized then local ok,why=M.Refresh();assert(ok,why)end
end
function M.List(include_inactive)
 ready();local rows={}
 if ordered_revision~=revision then
  ordered={};for _,song in pairs(songs)do ordered[#ordered+1]=song end
  table.sort(ordered,function(a,b)return(a.order or 100)==(b.order or 100)and a.id<b.id or(a.order or 100)<(b.order or 100)end)
  ordered_revision=revision
 end
 for _,song in ipairs(ordered)do
  if include_inactive or not control.disabled[song.id]and not removing[song.id]then rows[#rows+1]=song end
 end
 return rows
end
function M.Get(id)ready();return not control.disabled[id]and not removing[id]and songs[id]or nil end
function M.ForBundle(bundle)
 ready();local id=by_bundle[bundle];return id and M.Get(id)or nil
end
function M.Revision()return revision end
function M.Errors()local result={};for id,why in pairs(issues)do result[id]=why end;return result end
function M.Load(id)
 control.disabled[id]=nil
 local ok,why=M.Refresh();if not ok then return false,why end
 local song=M.Get(id);if not song then return false,issues[id]or'舞蹈包文件缺失：'..tostring(id)end
 local value=song
 if song.controller then
  local loaded,controller=pcall(M.Require,song.controller)
  if not loaded then return false,tostring(controller)end
  value=controller
 end
 local registry=package.loaded['ext.dances.registry']
 if registry then local discovered,message=pcall(registry.Discover);if not discovered then return false,tostring(message)end end
 return true,value
end
function M.Reload(id)
 local ok,why=M.Unload(id);if not ok then return false,why end
 return M.Load(id)
end
local initialized_ok,initialize_error=M.Refresh();assert(initialized_ok,initialize_error)
return M
