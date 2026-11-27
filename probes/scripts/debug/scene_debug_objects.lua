-- 问题：当前这一帧的游戏世界里，有没有任何名字像调试/GM/控制台的对象（也就是"游戏自己弹出的调试窗口"）？
-- 级别：L0（只读：遍历已加载对象读名字，不创建、不修改、不调用游戏逻辑）
-- 参数：keywords（逗号分隔的关键字，默认 debug,gm,console,cheat，按词首匹配，不匹配 bgmask 这类误命中）；
--       limit（最多返回多少条，默认 60）
-- 可见影响：无（约 1 秒，会分帧让出）
--
-- 运行：python LuaMod\probes\probe.py eval LuaMod\probes\scripts\debug\scene_debug_objects.lua
-- 说明：Resources.FindObjectsOfTypeAll 会包含未激活对象，所以"没找到"等于这个类型根本没被实例化。
-- 规范：LuaMod\probes\PROBE_RULES.md
local ctx, args = ...

local CS = rawget(_G, "CS")
local keywords = { "debug", "gm", "console", "cheat" }
if args and type(args.keywords) == "string" and args.keywords ~= "" then
  keywords = {}
  for word in string.gmatch(args.keywords, "[^,]+") do keywords[#keywords + 1] = string.lower(word) end
end
local limit = (args and tonumber(args.limit)) or 60

-- keyword must start at a word boundary: start of string, or after a non-alphanumeric character
local function hits_word(name, keyword)
  local low = string.lower(name)
  local from = 1
  while true do
    local s = string.find(low, keyword, from, true)
    if not s then return false end
    local before = s > 1 and string.sub(low, s - 1, s - 1) or ""
    if before == "" or not string.match(before, "%w") then
      -- "gm" alone is too short: require it to be a standalone token (GM, Gm, gm_)
      if keyword ~= "gm" or string.match(string.sub(name, s, s + 1), "^[Gg][Mm]$") then return true end
    end
    from = s + 1
  end
end

local report = { keywords = keywords, matches = {} }
local type_obj = typeof(CS.UnityEngine.GameObject)
local objects = CS.UnityEngine.Resources.FindObjectsOfTypeAll(type_obj)
if objects == nil then
  ctx.Log("FindObjectsOfTypeAll returned nil")
  return { error = "FindObjectsOfTypeAll returned nil" }
end
report.total_objects = objects.Length

local seen, hits = {}, {}
for index = 0, objects.Length - 1 do
  local go = objects[index]
  if go ~= nil then
    report.scanned = (report.scanned or 0) + 1
    local ok, name = pcall(function() return go.name end)
    if ok and type(name) == "string" then
      local matched = nil
      for _, word in ipairs(keywords) do
        if hits_word(name, word) then matched = word break end
      end
      if matched then
        local path = name
        pcall(function() path = go.transform.parent and (go.transform.parent.name .. "/" .. name) or name end)
        local active = "?"
        pcall(function() active = go.activeInHierarchy end)
        local key = path .. "|" .. tostring(active)
        if not seen[key] then
          seen[key] = true
          if #hits < limit then hits[#hits + 1] = { name = path, keyword = matched, active = active } end
        end
      end
    end
    if index % 2000 == 1999 then ctx.Yield({ stage = "scan", index = index }) end
  end
end

table.sort(hits, function(a, b) return a.name < b.name end)
report.matches = hits
ctx.Log("%d objects, %d debug-ish names", report.total_objects, #hits)
return report
