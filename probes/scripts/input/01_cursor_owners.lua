-- 问题：游戏里是谁在管鼠标指针的锁定和显示（哪些类型、有哪些方法），现在指针是什么状态？
-- 级别：L0（只读：类型元数据和几个静态属性）
-- 参数：words（要搜索的类型名子串清单，默认 Cursor / MouseLock / InputMode）；limit（每个子串最多描述几个类型，默认 12）
-- 可见影响：无
local ctx, args = ...
local N = ctx.Native
local U = CS.UnityEngine
local words = type(args.words) == "table" and args.words or { "Cursor", "MouseLock", "InputMode" }
local limit = math.max(1, math.min(40, tonumber(args.limit) or 12))
local out = { state = {}, types = {} }
local function read(label, fn)
  local ok, value = ctx.Try(fn)
  out.state[label] = ok and ctx.SafeValue(value) or ("ERR " .. tostring(value):match("^[^\n]*"))
end
read("lock_state", function() return tostring(U.Cursor.lockState) end)
read("visible", function() return U.Cursor.visible end)
read("mouse", function() local p = U.Input.mousePosition; return string.format("(%.0f, %.0f)", p.x, p.y) end)
read("left_alt_held", function() return U.Input.GetKey(U.KeyCode.LeftAlt) end)
if type(N) == "table" and type(N.scan_types) == "function" then
  for _, word in ipairs(words) do
    local ok, list = ctx.Try(function() return N.scan_types(word) end)
    local described = 0
    out.types[word] = { count = ok and type(list) == "table" and #list or 0, rows = {} }
    for index = 1, (ok and type(list) == "table") and #list or 0 do
      local name = tostring(list[index])
      local row = { name = name }
      if described < limit and not name:find("UnityEngine", 1, true) and not name:find("<", 1, true) then
        described = described + 1
        local class = N.class(name)
        if class ~= nil then
          local methods, signatures = N.methods(class) or {}, {}
          for method in pairs(methods) do
            for argc = 0, 4 do
              local got, text = ctx.Try(function() return N.signature(name, method, argc) end)
              if got and type(text) == "string" and text:find("%(") then
                signatures[#signatures + 1] = method .. " " .. text
              end
            end
          end
          table.sort(signatures)
          row.methods = signatures
          local fields = N.fields(class) or {}
          row.fields = {}
          for position = 1, #fields do row.fields[position] = tostring(fields[position]) end
        end
        ctx.Yield()
      end
      out.types[word].rows[#out.types[word].rows + 1] = row
    end
  end
end
ctx.Log("lock=%s visible=%s", tostring(out.state.lock_state), tostring(out.state.visible))
return out
