-- Pure Lua JSON codec. The client's xlua.dll ships no cjson, so this stands in for it.
-- encode: object keys are sorted (stable files); an empty table is an object unless it
--         was created by M.array() or decoded from a JSON array.
-- decode: null becomes nil.
local M = {}
local ARRAY = {}

function M.array(value) return setmetatable(value or {}, ARRAY) end
function M.is_array(value) return type(value) == "table" and getmetatable(value) == ARRAY end

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
local function quote(value)
  return '"' .. value:gsub('[%c"\\]', function(char)
    return escapes[char] or string.format("\\u%04x", char:byte())
  end) .. '"'
end

local function array_length(value)
  if getmetatable(value) == ARRAY then return #value end
  local count = 0
  for key in pairs(value) do
    if math.type(key) ~= "integer" or key < 1 then return nil end
    count = count + 1
  end
  if count == 0 or count ~= #value then return nil end
  return count
end

local function encode(value, seen, out)
  local kind = type(value)
  if value == nil then out[#out + 1] = "null"
  elseif kind == "boolean" then out[#out + 1] = value and "true" or "false"
  elseif kind == "number" then
    if value ~= value or value == math.huge or value == -math.huge then out[#out + 1] = "null"
    elseif math.type(value) == "integer" then out[#out + 1] = string.format("%d", value)
    else out[#out + 1] = string.format("%.14g", value) end
  elseif kind == "string" then out[#out + 1] = quote(value)
  elseif kind == "table" then
    if seen[value] then error("circular reference cannot be encoded", 0) end
    seen[value] = true
    local length = array_length(value)
    if length then
      out[#out + 1] = "["
      for index = 1, length do
        if index > 1 then out[#out + 1] = "," end
        encode(value[index], seen, out)
      end
      out[#out + 1] = "]"
    else
      local keys = {}
      for key in pairs(value) do
        if type(key) ~= "string" and type(key) ~= "number" then
          error("object key must be a string or a number", 0)
        end
        keys[#keys + 1] = key
      end
      table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      out[#out + 1] = "{"
      for index, key in ipairs(keys) do
        if index > 1 then out[#out + 1] = "," end
        out[#out + 1] = quote(tostring(key)); out[#out + 1] = ":"
        encode(value[key], seen, out)
      end
      out[#out + 1] = "}"
    end
    seen[value] = nil
  else
    error("cannot encode a " .. kind, 0)
  end
end

function M.encode(value)
  local out = {}
  encode(value, {}, out)
  return table.concat(out)
end

local unescapes = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

function M.decode(text)
  assert(type(text) == "string", "JSON text must be a string")
  local position = 1
  local function fail(message)
    error(string.format("invalid JSON at byte %d: %s", position, message), 0)
  end
  local function skip() position = text:find("[^ \t\r\n]", position) or #text + 1 end
  local function peek() return text:sub(position, position) end

  local function parse_string()
    position = position + 1
    local parts = {}
    while true do
      local stop = text:find('["\\]', position)
      if not stop then fail("unterminated string") end
      parts[#parts + 1] = text:sub(position, stop - 1)
      if text:sub(stop, stop) == '"' then position = stop + 1; break end
      local escape = text:sub(stop + 1, stop + 1)
      if escape == "u" then
        local hex = text:match("^%x%x%x%x", stop + 2)
        if not hex then position = stop; fail("bad unicode escape") end
        local code = tonumber(hex, 16)
        position = stop + 6
        if code >= 0xD800 and code <= 0xDBFF then
          local low = text:match("^\\u(%x%x%x%x)", position)
          local value = low and tonumber(low, 16)
          if value and value >= 0xDC00 and value <= 0xDFFF then
            code = 0x10000 + (code - 0xD800) * 0x400 + (value - 0xDC00)
            position = position + 6
          end
        end
        parts[#parts + 1] = utf8.char(code)
      else
        local value = unescapes[escape]
        if not value then position = stop; fail("bad escape") end
        parts[#parts + 1] = value
        position = stop + 2
      end
    end
    return table.concat(parts)
  end

  local parse_value
  function parse_value(depth)
    if depth > 128 then fail("nesting too deep") end
    skip()
    local char = peek()
    if char == "{" then
      position = position + 1
      local result = {}
      skip()
      if peek() == "}" then position = position + 1; return result end
      while true do
        skip()
        if peek() ~= '"' then fail("object key expected") end
        local key = parse_string()
        skip()
        if peek() ~= ":" then fail("':' expected") end
        position = position + 1
        result[key] = parse_value(depth + 1)
        skip()
        local separator = peek()
        position = position + 1
        if separator == "}" then return result end
        if separator ~= "," then position = position - 1; fail("',' or '}' expected") end
      end
    elseif char == "[" then
      position = position + 1
      local result, count = M.array({}), 0
      skip()
      if peek() == "]" then position = position + 1; return result end
      while true do
        count = count + 1
        result[count] = parse_value(depth + 1)
        skip()
        local separator = peek()
        position = position + 1
        if separator == "]" then return result end
        if separator ~= "," then position = position - 1; fail("',' or ']' expected") end
      end
    elseif char == '"' then
      return parse_string()
    elseif text:sub(position, position + 3) == "true" then position = position + 4; return true
    elseif text:sub(position, position + 4) == "false" then position = position + 5; return false
    elseif text:sub(position, position + 3) == "null" then position = position + 4; return nil
    else
      local number = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", position)
      local value = number and tonumber(number)
      if not value then fail("value expected") end
      position = position + #number
      return value
    end
  end

  local value = parse_value(1)
  skip()
  if position <= #text then fail("trailing data") end
  return value
end

return M
