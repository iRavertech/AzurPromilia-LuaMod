-- 问题：游戏内菜单现在画成什么样？（让游戏自己截一张带菜单的图）
-- 级别：L1（打开菜单、可选地切到某一页；结束时还原菜单的显示状态和所在页面）
-- 参数：screenshot（截图保存的绝对路径）；page（可选，要显示的页面 id）；
--       keep_open（可选，true 表示结束后不还原显示状态）
-- 可见影响：菜单出现约 1.5 秒，期间鼠标指针可见
local ctx, args = ...
local panel = require("ext.ui.remote_panel")
local window = require("ext.ui.ingame_menu")
local session = rawget(_G, "__EXT_INGAME_MENU_SESSION")
local was_visible = panel.IsVisible()
local was_page, was_scroll = type(session) == "table" and session.page, type(session) == "table" and session.scroll
ctx.OnCleanup(function()
  if args.keep_open then return end
  panel.SetVisible(was_visible)
  if type(session) == "table" then session.page = was_page; session.scroll = was_scroll end
end)
if type(args.page) == "string" and type(session) == "table" then
  session.page = args.page; session.scroll = 0
end
panel.SetVisible(true)
ctx.Wait(0.6)
local status = window.GetStatus()
local pointer
if status.open then
  local ok, x, y, down = ctx.Try(function()
    local position = CS.UnityEngine.Input.mousePosition
    return position.x, position.y, CS.UnityEngine.Input.GetMouseButton(0)
  end)
  pointer = { ok = ok, x = x, y = y, down = down }
end
if type(args.screenshot) == "string" then
  CS.UnityEngine.ScreenCapture.CaptureScreenshot(args.screenshot)
  ctx.Wait(0.7)
end
local cursor = { lock = tostring(CS.UnityEngine.Cursor.lockState), visible = CS.UnityEngine.Cursor.visible }
ctx.Log("menu open: %s, page: %s", tostring(status.open), tostring(status.page))
return { open = status.open, failed = status.failed, page = status.page, hit_regions = #status.hits,
  message = status.message, pointer = pointer, cursor_while_open = cursor, was_visible = was_visible }
