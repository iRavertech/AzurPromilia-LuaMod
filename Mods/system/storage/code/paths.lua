-- One path service for the functional layout and the stable public module IDs.
local existing=rawget(_G,"__EXT_LAYOUT")
if existing then return existing end
local M={}
local definition,root,workspace
local function readable(path)
  local file=io.open(path,"rb")
  if file then file:close();return true end
  return false
end
local function normalize(value)
  return (tostring(value or ""):gsub("\\","/"):gsub("/+","/"):gsub("/+$",""))
end
local function parent(value)return value:match("^(.*)/[^/]+$")end
local function join(base,relative)return base..(relative~="" and "/"..relative or "")end
local function absolute(entry)
  if entry[1]=="production"then return join(root,entry[2])end
  return join(workspace,entry[2])
end
function M.Initialize(value,layout)
  root=normalize(value);definition=layout
  -- Runtime state lives in <root>/data. The directories ship with the root (.keep
  -- files) because the deploy step is an additive copy and plain Lua cannot mkdir.
  workspace=join(root,"data")
  M.root=root;M.workspace=workspace;M.schema_version=2;M.definition=definition
  rawset(_G,"__EXT_LAYOUT",M)
  return M
end
function M.Module(name)
  local alias=definition.aliases[name]
  if alias then return nil,alias end
  local entry=definition.modules[name]
  if entry then return absolute(entry)end
end
function M.Feature(value)
  value=tostring(value or ""):lower()
  for _,rule in ipairs(definition.features)do
    for _,word in ipairs(rule[1])do if value:find(word,1,true)then return rule[2]end end
  end
  return "system/services"
end
function M.Resolve(value,write)
  if type(value)~="string"then return value end
  if value:match("^%a+://")or value:match("^[/\\][/\\]")then return value end
  if not value:find("/",1,true)and not value:find("\\",1,true)then return value end
  local path=normalize(value)
  local relative=path
  if path:sub(1,#root+1):lower()==(root.."/"):lower()then relative=path:sub(#root+2)end
  local entry=definition.files[relative]
  if entry then return absolute(entry)end
  if relative:sub(-4)==".lua"then
    local name=relative:sub(1,-5):gsub("/",".")
    name=definition.aliases[name]or name
    if definition.modules[name]then return absolute(definition.modules[name])end
  end
  for _,prefix in ipairs(definition.prefixes)do
    if relative==prefix[1]then return absolute({prefix[2],prefix[3]})end
    if relative:sub(1,#prefix[1]+1)==prefix[1].."/"then
      return absolute({prefix[2],prefix[3]..relative:sub(#prefix[1]+1)})
    end
  end
  if relative=="runtime"or relative:sub(1,8)=="runtime/"then
    local tail=relative=="runtime"and""or relative:sub(9)
    if tail:find("..",1,true)then error("relative runtime escape refused")end
    return join(join(workspace,M.Feature(tail).."/state"),tail)
  end
  if relative:match("^[A-Za-z]:/")or relative:sub(1,1)=="/"then return path end
  if relative:match("^features/")or relative:match("^system/")or relative:match("^data/")then return join(root,relative)end
  if relative~=path then return join(root,relative)end
  return value
end
function M.LuaRoot()return root end
function M.Runtime(name)return M.Resolve("runtime/"..tostring(name or ""))end
function M.Workspace(relative)return join(workspace,relative or "")end
-- os.rename onto itself succeeds for an existing directory and changes nothing.
local function directory_exists(path)
  local ok,_,code=os.rename(path,path)
  return ok==true or code==13
end
local function create_directory(path)
  local ok=pcall(function()CS.System.IO.Directory.CreateDirectory((path:gsub("/","\\")))end)
  return ok and directory_exists(path)
end
function M.DirectoryExists(value)return directory_exists(normalize(M.Resolve(value,true)))end
function M.EnsureDirectory(value)
  local path=normalize(M.Resolve(value,true))
  if directory_exists(path)then return true end
  if path:sub(1,#root+1):lower()==(root.."/"):lower()then
    local relative=path:sub(#root+2)
    if not(relative:match("^system/")or relative:match("^features/")or relative=="data"or relative:match("^data/"))then
      return false,"unregistered production directory refused: "..relative
    end
  end
  local function ensure(current)
    if directory_exists(current)then return true end
    local above=parent(current)
    if not above or not ensure(above)then return false end
    return create_directory(current)
  end
  if ensure(path)then return true end
  return false,"directory is missing and could not be created from Lua (ship it with a .keep file): "..path
end
function M.PreparedDirectory(path)
  path=M.Resolve(path);local ok,err=M.EnsureDirectory(path);assert(ok,err);return path
end
function M.Open(path,mode)
  mode=mode or "r";local write=mode:find("[wa+]")~=nil
  path=M.Resolve(path,true)
  if write then
    local folder=parent(normalize(path))
    if folder then
      local ok,err=M.EnsureDirectory(folder)
      if not ok then return nil,err end
    end
  end
  return io.open(path,mode)
end
function M.ExistsExact(path)return readable(M.Resolve(path,true))end
function M.Remove(path)return os.remove(M.Resolve(path,true))end
function M.Rename(source,target)return os.rename(M.Resolve(source,true),M.Resolve(target,true))end
function M.LoadFile(path,...)return loadfile(M.Resolve(path),...)end
function M.DoFile(path)return dofile(M.Resolve(path))end
return M
