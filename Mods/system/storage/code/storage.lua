local __layout_paths=require("ext.utils.paths")
local json=require("ext.utils.json")
local M = {}
local counter = 0

function M.Root()
  return assert(rawget(_G, "__EXT_LUA_ROOT"), "Lua root is not initialized")
end

function M.Path(relative)
  assert(type(relative) == "string" and not relative:find("..", 1, true)
      and not relative:match("^[/\\]") and not relative:find(":", 1, true),
      "invalid relative storage path")
  return __layout_paths.Resolve(relative)
end

function M.EnsureDirectory(path)
  return __layout_paths.EnsureDirectory(path)
end

function M.Exists(path)
  local file = __layout_paths.Open(path, "rb")
  if file then file:close(); return true end
  return false
end

function M.Read(path, limit)
  local file, err = __layout_paths.Open(path, "rb")
  if not file then return nil, err end
  local raw = file:read((limit or 2097152) + 1) or ""
  file:close()
  if #raw > (limit or 2097152) then return nil, "file is too large" end
  return raw
end

function M.Remove(path)
  return __layout_paths.Remove(path)
end

function M.Move(source, destination)
  return __layout_paths.Rename(source, destination)
end

-- Write beside the target, then swap. The C runtime rename refuses an existing target
-- on Windows, so the previous file is removed first; a crash in between leaves the
-- complete new content in the ".tmp-N" file.
function M.AtomicWrite(path, raw)
  local parent = path:match("^(.*)[/\\][^/\\]+$")
  if parent then
    local made, err = M.EnsureDirectory(parent)
    if made == false then return false, err end
  end
  counter = counter + 1
  local temporary = path .. ".tmp-" .. tostring(counter)
  local file, open_error = __layout_paths.Open(temporary, "wb")
  if not file then return false, open_error end
  local wrote, write_error = file:write(raw)
  local flushed, flush_error = file:flush()
  local closed, close_error = file:close()
  if not wrote or not flushed or not closed then
    M.Remove(temporary)
    return false, write_error or flush_error or close_error
  end
  if __layout_paths.ExistsExact(path) then
    local removed, remove_error = M.Remove(path)
    if not removed then M.Remove(temporary); return false, remove_error end
  end
  local ok, replace_error = M.Move(temporary, path)
  if not ok then M.Remove(temporary); return false, replace_error end
  return true
end

function M.WriteJson(path, value)
  local ok, raw = pcall(json.encode, value)
  if not ok then return false, raw end
  return M.AtomicWrite(path, raw .. "\n")
end

function M.ReadJson(path, limit)
  local raw, err = M.Read(path, limit)
  if not raw then return nil, err end
  local ok, value = pcall(json.decode, raw)
  if not ok or type(value) ~= "table" then return nil, "invalid JSON document" end
  return value
end

return M
