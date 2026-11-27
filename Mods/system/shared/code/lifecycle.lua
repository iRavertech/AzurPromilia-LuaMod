-- Ownership of everything a module changes: replaced functions (hooks) and cleanups.
-- Unload restores hooks newest-first, runs cleanups, and keeps every unconfirmed entry
-- so a failed cleanup stays reachable and retryable instead of being forgotten.
local M = {}

local entries = {}
local currentModule = nil
local capture = nil
local report = nil
local MAX_REPORT_EVENTS = 512

local function appendLog(level, phase, moduleName, message, trace)
  require("ext.services.logs").Append(level,moduleName,phase,message,trace)
end

local function newReport(profileId)
  return {
    profile = profileId or "",
    loadedModules = {},
    loadedCount = 0,
    errorCount = 0,
    warningCount = 0,
    restoredHooks = 0,
    activeHooks = 0,
    hookConflicts = 0,
    cleanupCount = 0,
    events = {},
    event_capacity = MAX_REPORT_EVENTS,
    events_evicted = 0,
  }
end

local function ensureReport()
  if report == nil then report = newReport() end
  return report
end

local function addEvent(level, phase, moduleName, message, trace)
  local value = ensureReport()
  value.events[#value.events + 1] = {
    level = level,
    phase = phase,
    module = moduleName,
    message = tostring(message),
    trace = trace,
  }
  if #value.events > MAX_REPORT_EVENTS then
    table.remove(value.events,1)
    value.events_evicted=value.events_evicted+1
  end
  if level == "error" then
    value.errorCount = value.errorCount + 1
  elseif level == "warning" then
    value.warningCount = value.warningCount + 1
  end
  local logged,log_error=pcall(appendLog,level,phase,moduleName,message,trace)
  if not logged then value.log_delivery_error=tostring(log_error)end
end

local function getFunctionFields(target)
  local fields = {}
  if type(target) ~= "table" then
    return fields
  end
  local ok, err = pcall(function()
    for key, value in pairs(target) do
      if type(value) == "function" then
        fields[key] = value
      end
    end
  end)
  if not ok then
    addEvent("warning", "capture", currentModule, "无法遍历函数表", err)
  end
  return fields
end

local function trackTable(target, label)
  if capture == nil or type(target) ~= "table" or capture.tables[target] ~= nil then
    return target
  end
  capture.tables[target] = {
    label = label or "table",
    fields = getFunctionFields(target),
  }
  return target
end

local function markManual(target, key)
  if capture == nil or type(target) ~= "table" then
    return
  end
  local keys = capture.manual[target]
  if keys == nil then
    keys = {}
    capture.manual[target] = keys
  end
  keys[key] = true
end

-- Globals owned by the loader or the bootstrap are never treated as module hooks.
local function isCoreGlobal(target, key)
  return target == _G and (
    key == "require"
    or key == "LUAMOD_TICK"
    or tostring(key):sub(1, 6) == "__EXT_"
  )
end

-- The module whose replacement of target[key] is live (the newest hook entry), or nil.
local function hookHolder(target, key)
  for index = #entries, 1, -1 do
    local entry = entries[index]
    if entry.kind == "hook" and entry.target == target and entry.key == key then return entry.owner, entry end
  end
  return nil
end
local function addHookEntry(target, key, original, replacement, owner, label)
  entries[#entries + 1] = {
    kind = "hook",
    target = target,
    key = key,
    original = original,
    replacement = replacement,
    owner = owner or currentModule or "unknown",
    label = label or tostring(key),
  }
  ensureReport().activeHooks = ensureReport().activeHooks + 1
end

function M.ResetReport(profileId)
  report = newReport(profileId)
  -- A diagnostics reset never releases unresolved resource ownership.
  report.pending_cleanup_count=0;report.pending_owners={}
  for _,entry in ipairs(entries)do
    if entry.cleanup_failed then
      report.pending_cleanup_count=report.pending_cleanup_count+1
      report.pending_owners[#report.pending_owners+1]={owner=entry.owner,label=entry.label,kind=entry.kind,error=entry.last_error,
        retryable=entry.pending_return==true}
    end
  end
  if report.pending_cleanup_count>0 then report.unload_complete=false end
end

function M.RecordLoadedModule(moduleName)
  local value = ensureReport()
  value.loadedModules[#value.loadedModules + 1] = moduleName
  value.loadedCount = value.loadedCount + 1
end

function M.RecordInfo(phase, moduleName, message, trace)
  addEvent("info", phase, moduleName, message, trace)
end

function M.RecordError(phase, moduleName, message, trace)
  addEvent("error", phase, moduleName, message, trace)
end

function M.RecordWarning(phase, moduleName, message, trace)
  addEvent("warning", phase, moduleName, message, trace)
end

function M.TrackTable(target, label)
  return trackTable(target, label)
end

function M.CurrentModule()
  return currentModule
end

function M.BeginModule(moduleName)
  currentModule = moduleName
  capture = {
    module = moduleName,
    tables = setmetatable({}, { __mode = "k" }),
    manual = setmetatable({}, { __mode = "k" }),
  }
  trackTable(_G, "_G")
end

function M.EndModule()
  local activeCapture = capture
  capture = nil
  if activeCapture == nil then
    currentModule = nil
    return
  end

  for target, info in pairs(activeCapture.tables) do
    for key, original in pairs(info.fields) do
      local replacement = rawget(target, key)
      if replacement ~= original
          and not isCoreGlobal(target, key)
          and not (
          activeCapture.manual[target] ~= nil
          and activeCapture.manual[target][key] == true
      ) then
        -- Found after the fact, so it cannot be refused: report that two modules now chain on
        -- one function (each still gets its own function back on unload; see UnloadOwners).
        local holder = hookHolder(target, key)
        if holder ~= nil and holder ~= activeCapture.module then
          ensureReport().hookConflicts = ensureReport().hookConflicts + 1
          addEvent("warning", "hook", activeCapture.module,
            "两个模块替换了同一个函数: " .. info.label .. "." .. tostring(key) .. "（先前是 " .. tostring(holder) .. "）")
        end
        addHookEntry(
          target,
          key,
          original,
          replacement,
          activeCapture.module,
          info.label .. "." .. tostring(key)
        )
      end
    end
  end
  currentModule = nil
end

-- Replaces target[key] for `owner` until it unloads. One owner per function (the idea of
-- Better-Endfield's HookBroker): a second module asking for a function another module has
-- replaced is refused with the holder's name, instead of silently stacking on top of it.
function M.InstallHook(target, key, replacement, label, owner)
  assert(type(target) == "table", "hook target must be a table")
  owner = owner or currentModule
  local holder = hookHolder(target, key)
  if holder ~= nil and holder ~= owner then
    ensureReport().hookConflicts = ensureReport().hookConflicts + 1
    error("函数已被另一个模块替换，拒绝重复替换: " .. tostring(label or key) .. "（" .. tostring(holder) .. "）", 2)
  end
  local original = rawget(target, key)
  markManual(target, key)
  rawset(target, key, replacement)
  addHookEntry(target, key, original, replacement, owner, label)
  return original
end
function M.HookHolder(target, key) return (hookHolder(target, key)) end

function M.AddCleanup(callback, label, owner)
  assert(type(callback) == "function", "cleanup must be a function")
  entries[#entries + 1] = {
    kind = "cleanup",
    callback = callback,
    owner = owner or currentModule or "unknown",
    label = label or "cleanup",
  }
  ensureReport().cleanupCount = ensureReport().cleanupCount + 1
end

function M.RequireTracked(moduleName)
  M.BeginModule(moduleName)

  local originalRequire = require
  local restores = {}
  local rootModule = moduleName

  rawset(_G, "require", function(name)
    local result = originalRequire(name)
    if name ~= rootModule then
      trackTable(result, "require:" .. tostring(name))
    end
    return result
  end)
  restores[#restores + 1] = function()
    rawset(_G, "require", originalRequire)
  end

  local ok, result = xpcall(function()
    return originalRequire(moduleName)
  end, debug.traceback)

  for index = #restores, 1, -1 do
    pcall(restores[index])
  end
  M.EndModule()

  if ok then
    M.RecordLoadedModule(moduleName)
    return true, result
  end

  M.RecordError("load", moduleName, "模块加载失败", result)
  return false, result
end

local function currentValue(entry)
  if type(entry.target) ~= "table" then
    return nil
  end
  return rawget(entry.target, entry.key)
end

function M.Verify()
  local seen = setmetatable({}, { __mode = "k" })
  local activeCount = 0

  for index = #entries, 1, -1 do
    local entry = entries[index]
    if entry.kind == "hook" then
      local keys = seen[entry.target]
      if keys == nil then
        keys = {}
        seen[entry.target] = keys
      end
      if not keys[entry.key] then
        keys[entry.key] = true
        activeCount = activeCount + 1
        if currentValue(entry) ~= entry.replacement then
          addEvent(
            "error",
            "verify",
            entry.owner,
            "钩子被覆盖且不再是当前函数: " .. entry.label
          )
        end
      end
    end
  end

  ensureReport().activeHooks = activeCount
  return ensureReport().errorCount == 0 and (ensureReport().pending_cleanup_count or 0)==0
end

local function unload(owners)
  local value = ensureReport()
  local remaining={}
  local externalOverrides = {}
  local seenTargets = {}

  -- A cleanup callback can still assign an older function after the lifecycle hook
  -- has correctly detected a newer external override. Capture the top-most unknown
  -- value first and put it back after every cleanup ran.
  for index = #entries, 1, -1 do
    local entry = entries[index]
    if entry.kind == "hook" and (not owners or owners[entry.owner]) then
      local seenKeys = seenTargets[entry.target]
      if seenKeys == nil then
        seenKeys = {}
        seenTargets[entry.target] = seenKeys
      end
      if not seenKeys[entry.key] then
        seenKeys[entry.key] = true
        local active = currentValue(entry)
        if active ~= entry.replacement and active ~= entry.original then
          externalOverrides[#externalOverrides + 1] = {
            target = entry.target,
            key = entry.key,
            value = active,
            owner = entry.owner,
            label = entry.label,
          }
        end
      end
    end
  end

  for index = #entries, 1, -1 do
    local entry = entries[index]
    local complete=true
    if owners and not owners[entry.owner] then
      table.insert(remaining,1,entry)
    elseif entry.kind == "hook" then
      local active = currentValue(entry)
      if active == entry.replacement then
        local ok, err = pcall(rawset, entry.target, entry.key, entry.original)
        if ok then
          value.restoredHooks = value.restoredHooks + 1
        else
          complete=false;entry.last_error=tostring(err)
          addEvent("error", "unload", entry.owner, "恢复钩子失败: " .. entry.label, err)
        end
      elseif active ~= entry.original then
        complete=false;entry.last_error="hook restore conflict"
        addEvent(
          "error",
          "unload",
          entry.owner,
          "钩子恢复冲突，保留未知的新值: " .. entry.label
        )
      end
    elseif entry.kind == "cleanup" then
      local ok, result, err = xpcall(entry.callback, debug.traceback)
      entry.pending_return=ok and result==false
      local waiting=entry.pending_return and type(err)=="table"
        and (err.cleanup_pending==true or err.pending==true)and not err.last_error and not err.error
      if entry.pending_return then
        ok=false
        if type(err)=="table"then
          err=err.last_error or err.waiting_reason or err.reason
            or (err.cleanup_pending and "资源清理正在进行") or "资源退出等待确认"
        end
        err=err or "资源退出等待确认"
      end
      if not ok then
        complete=false;entry.last_error=tostring(err or result)
        addEvent(waiting and "info"or"error",waiting and "cleanup_waiting"or"unload",entry.owner,
          (waiting and "等待资源清理: "or"清理失败: ")..entry.label,entry.last_error)
      end
    end
    if not owners or owners[entry.owner] then
      entry.cleanup_failed=not complete
      if not complete then table.insert(remaining,1,entry)end
    end
  end

  for index = 1, #externalOverrides do
    local override = externalOverrides[index]
    local ok, err = pcall(rawset, override.target, override.key, override.value)
    if not ok then
      local expected=rawget(override.target,override.key)
      remaining[#remaining+1]={kind="cleanup",owner=override.owner,label="retry external hook: "..override.label,
        cleanup_failed=true,last_error=tostring(err),callback=function()
          local active=rawget(override.target,override.key)
          if active==override.value then return true end
          assert(active==expected,"external hook owner changed during cleanup retry")
          rawset(override.target,override.key,override.value)
          return true
        end}
      addEvent(
        "error",
        "unload",
        override.owner,
        "恢复外部钩子失败: " .. override.label,
        err
      )
    end
  end

  entries = remaining
  value.activeHooks = 0;value.pending_cleanup_count=0;value.pending_owners={}
  local pending=0
  for _,entry in ipairs(remaining)do
    if entry.kind=="hook"then value.activeHooks=value.activeHooks+1 end
    if entry.cleanup_failed then
    value.pending_cleanup_count=value.pending_cleanup_count+1
    if not owners or owners[entry.owner]then pending=pending+1 end
    value.pending_owners[#value.pending_owners+1]={owner=entry.owner,label=entry.label,kind=entry.kind,error=entry.last_error,
      retryable=entry.pending_return==true}
    end
  end
  value.unload_complete=owners and pending==0 or #remaining==0
  currentModule = nil
  capture = nil
  return value
end

function M.UnloadAll()return unload()end

function M.UnloadOwners(owners)
  assert(type(owners)=="table","cleanup owners must be a set")
  -- Refuse an interleaved hook chain before any cleanup changes its target.
  for index,entry in ipairs(entries)do
    if owners[entry.owner]and entry.kind=="hook"then
      for later=index+1,#entries do
        local other=entries[later]
        if other.kind=="hook"and other.target==entry.target and other.key==entry.key and not owners[other.owner]then
          return false,"钩子仍被其他模块使用："..entry.label
        end
      end
    end
  end
  local result=unload(owners)
  local errors={}
  for _,entry in ipairs(result.pending_owners)do
    if owners[entry.owner]then errors[#errors+1]=entry.label..": "..tostring(entry.error)end
  end
  return #errors==0,table.concat(errors,"；")
end

function M.GetReport()
  return ensureReport()
end

function M.Finalize(phase)
  local value = ensureReport()
  appendLog(
    value.errorCount == 0 and "info" or "error",
    phase or "summary",
    "loader",
    string.format(
      "加载完成：%d 个文件；错误 %d；警告 %d",
      value.loadedCount,
      value.errorCount,
      value.warningCount
    )
  )
  return value
end

return M
