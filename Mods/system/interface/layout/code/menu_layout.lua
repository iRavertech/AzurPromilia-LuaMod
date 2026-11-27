-- Pure layout of the feature menu window: turns a menu snapshot into draw commands
-- (back to front) and click regions. No game access, so it is fully testable offline.
-- Coordinates are window-local UI units, origin top-left, y down.
--   command: { kind = "rect", x, y, w, h, color = {r,g,b,a}, radius = nil | corner radius }
--            { kind = "text", x, y, w, h, text, size, color, align = "left" | "center" | "right" }
--   hit:     { x, y, w, h, action = { kind = "close" | "page" | "invoke" | "item", ... } }
-- A command list has a stable structure for a given page: between two refreshes mostly
-- texts and colours change, which lets the drawing surface reuse its objects.
local M={}
local W,H=800,580
local NAV_W,HEAD_H,ROW_H,ITEM_H,PAD=190,52,30,28,14
local BUTTON_H,GROUP_W=30,56
local MAX_STATUS=7
M.Width,M.Height=W,H

-- Colours are sRGB as they should appear on screen. Two measured facts of this client
-- (LuaMod\probes\scripts\ui\color_calibration.lua) shape the palette:
--   * the overlay shows dark values only at a few levels - 0, 63, 82, 93, 102, 108, 122,
--     129, 137 (of 255); anything between snaps per channel, which tints dark colours.
--     So every dark channel below sits exactly on one of those levels.
--   * blending is linear: even 5% of a bright scene shows through, hence opaque panels
--     (only the drop shadow is translucent, on purpose).
local function rgb(r,g,b,a)return {r/255,g/255,b/255,a or 1}end
local SHADOW=rgb(0,0,0,0.38)
local CLEAR=rgb(0,0,0,0)        -- keeps a slot in the command list while nothing is highlighted
local BG=rgb(63,63,82)
local NAV=rgb(82,82,102)
local CARD=rgb(82,82,108)
local SELECTED=rgb(63,108,190)
local ACCENT=rgb(120,180,255)
local ARMED=rgb(137,122,63)
local BUTTON=rgb(93,108,150)
local BUTTON_HOT=rgb(108,129,186)
local ACTIVE=rgb(63,108,190)    -- a switch that is on: the selection colour
local ACTIVE_HOT=rgb(82,129,205)
local DISABLED=rgb(82,82,93)
local ROW_HOT=rgb(93,93,122)
local NAV_HOT=rgb(93,93,122)
local CLOSE_HOT=rgb(190,93,93)
local LINE=rgb(108,108,137)
local TEXT=rgb(240,243,250)
local DIM=rgb(176,186,205)
local OFF=rgb(129,137,150)
local GOOD=rgb(150,235,160)
local BAD=rgb(255,160,135)

-- Rough advance widths: enough to size buttons; text is clipped to its box anyway.
function M.TextWidth(value,size)
  local units=0
  local ok=pcall(function()
    for _,code in utf8.codes(value)do units=units+(code<128 and 0.58 or 1.02)end
  end)
  if not ok then units=#value*0.58 end
  return units*size
end
local function item_text(item)
  local prefix=""
  if item.checked==true then prefix="[√] " elseif item.checked==false then prefix="[   ] " end
  return prefix..tostring(item.label)
end

-- view = { page, scroll, armed, message, message_ok, title, hint, pointer = { x, y } }
function M.Build(snapshot,view)
  view=view or {}
  local commands,hits={},{}
  local pointer=type(view.pointer)=="table" and view.pointer or nil
  local function rect(x,y,w,h,color,radius)
    commands[#commands+1]={kind="rect",x=x,y=y,w=w,h=h,color=color,radius=radius}
  end
  local function text(x,y,w,h,value,size,color,align)
    commands[#commands+1]={kind="text",x=x,y=y,w=w,h=h,text=tostring(value),size=size or 14,color=color or TEXT,
      align=align or "left"}
  end
  local function hit(x,y,w,h,action)hits[#hits+1]={x=x,y=y,w=w,h=h,action=action}end
  local function hot(x,y,w,h)
    return pointer~=nil and pointer.x>=x and pointer.x<x+w and pointer.y>=y and pointer.y<y+h
  end

  local current
  for _,category in ipairs(snapshot.categories or {})do
    for _,page in ipairs(category.pages or {})do
      if page.id==view.page then current=page end
    end
  end
  if not current then
    local first=snapshot.categories and snapshot.categories[1]
    current=first and first.pages and first.pages[1]or nil
  end

  -- window: shadow, body, navigation column (rounded on the left only)
  rect(-4,2,W+8,H+10,SHADOW,14)
  rect(0,0,W,H,BG,12)
  rect(0,0,NAV_W,H,NAV,12)
  rect(NAV_W-14,0,14,H,NAV)
  text(PAD+2,10,NAV_W-PAD,24,view.title or "LuaMod",16,TEXT)
  rect(PAD+2,38,26,2,ACCENT)

  -- navigation
  local y=HEAD_H
  for _,category in ipairs(snapshot.categories or {})do
    text(PAD+2,y,NAV_W-PAD,ROW_H-8,category.label,12,OFF)
    y=y+ROW_H-8
    for _,page in ipairs(category.pages or {})do
      local chosen=current and page.id==current.id
      rect(8,y,NAV_W-16,ROW_H-2,chosen and SELECTED or(hot(0,y,NAV_W,ROW_H-2)and NAV_HOT or CLEAR),7)
      text(PAD+12,y,NAV_W-PAD-20,ROW_H-2,page.label,14,chosen and TEXT or DIM)
      hit(0,y,NAV_W,ROW_H-2,{kind="page",page=page.id})
      y=y+ROW_H
    end
    y=y+6
  end

  local result={commands=commands,hits=hits,page=current and current.id or nil,max_scroll=0,visible_rows=0,
    list={x=0,y=0,w=0,h=0}}
  local x0=NAV_W+20
  local cw=W-x0-20

  -- close button and key hint
  local close_x=W-44
  rect(close_x,12,30,26,hot(close_x,12,30,26)and CLOSE_HOT or CARD,7)
  text(close_x,12,30,26,"×",17,TEXT,"center")
  hit(close_x,12,30,26,{kind="close"})
  if view.hint and view.hint~="" then text(close_x-150,12,140,26,view.hint,12,OFF,"right")end

  if not current then
    text(x0,HEAD_H,cw,28,"没有可用的页面",16,DIM)
    return result
  end

  -- page header
  text(x0,10,cw-190,28,current.caption or current.label,19,TEXT)
  y=42
  if current.summary and current.summary~="" then text(x0,y,cw,20,current.summary,12,OFF);y=y+24 end

  -- status card
  local status=current.status or {}
  local shown=math.min(#status,MAX_STATUS)
  if shown>0 then
    y=y+4
    local card_h=shown*22+12+(#status>MAX_STATUS and 20 or 0)
    rect(x0-10,y,cw+20,card_h,CARD,9)
    y=y+6
    for index=1,shown do
      text(x0,y,cw,22,status[index],14,index==1 and TEXT or DIM);y=y+22
    end
    if #status>MAX_STATUS then text(x0,y,cw,20,string.format("… 还有 %d 行",#status-MAX_STATUS),12,OFF);y=y+20 end
    y=y+6
  end

  -- action buttons, wrapping to the next row when they do not fit. Buttons that name a group
  -- start a new row under that group's label (in a narrow column on the left); a switch that
  -- is on is drawn in the selection colour.
  local actions=current.actions or {}
  if #actions>0 then
    local grouped=false
    for _,action in ipairs(actions)do if action.group then grouped=true;break end end
    local left=x0-10+(grouped and GROUP_W or 0)
    local right=x0+cw+10
    local x,group=left,nil
    y=y+10
    for index,action in ipairs(actions)do
      local w=math.max(grouped and 76 or 84,math.floor(M.TextWidth(tostring(action.label),14))+(grouped and 24 or 30))
      if action.group~=group and(action.group or group)then
        group=action.group
        if index>1 then x=left;y=y+BUTTON_H+10 end
        if group then text(x0-10,y,GROUP_W-6,BUTTON_H,group,12,OFF)end
      end
      if x>left and x+w>right then x=left;y=y+BUTTON_H+6 end
      local enabled=action.enabled~=false
      local color=DISABLED
      if enabled then
        if action.active then color=hot(x,y,w,BUTTON_H)and ACTIVE_HOT or ACTIVE
        else color=hot(x,y,w,BUTTON_H)and BUTTON_HOT or BUTTON end
      end
      rect(x,y,w,BUTTON_H,color,7)
      text(x,y,w,BUTTON_H,action.label,14,enabled and TEXT or OFF,"center")
      if enabled then hit(x,y,w,BUTTON_H,{kind="invoke",page=current.id,action=action.id})end
      x=x+w+8
    end
    y=y+BUTTON_H
  end

  -- item list with wheel scrolling
  local items=current.items or {}
  local footer_y=H-32
  if #items>0 then
    y=y+12
    local visible=math.max(1,math.floor((footer_y-4-y)/ITEM_H))
    local max_scroll=math.max(0,#items-visible)
    local scroll=math.max(0,math.min(max_scroll,math.floor(tonumber(view.scroll)or 0)))
    result.max_scroll=max_scroll;result.visible_rows=visible;result.scroll=scroll
    result.list={x=x0-10,y=y,w=cw+20,h=visible*ITEM_H}
    for row=1,math.min(visible,#items-scroll)do
      local item=items[scroll+row]
      local row_y=y+(row-1)*ITEM_H
      local clickable=current.item_action~=nil
      local back=CLEAR
      if view.armed==item.id then back=ARMED
      elseif item.selected then back=SELECTED
      elseif clickable and hot(x0-10,row_y,cw+20,ITEM_H-2)then back=ROW_HOT end
      rect(x0-10,row_y,cw+20,ITEM_H-2,back,7)
      local strong=item.selected or view.armed==item.id
      -- the detail sits on the right in a quieter colour; the label keeps the rest of the row
      local detail=item.detail~=nil and item.detail~=item.label and tostring(item.detail)or ""
      local detail_w=detail~="" and math.min(math.floor(cw*0.45),math.floor(M.TextWidth(detail,12))+12)or 0
      text(x0,row_y,cw-8-detail_w,ITEM_H-2,item_text(item),14,strong and TEXT or DIM)
      text(x0+cw-8-detail_w,row_y,detail_w,ITEM_H-2,detail,12,strong and DIM or OFF,"right")
      if clickable then
        hit(x0-10,row_y,cw+20,ITEM_H-2,{kind="item",page=current.id,action=current.item_action,id=item.id})
      end
    end
    if scroll>0 then text(x0+cw-70,y-14,76,14,"▲ "..scroll,11,OFF,"right")end
    local below=#items-scroll-visible
    if below>0 then text(x0+cw-70,footer_y-16,76,14,"▼ "..below,11,OFF,"right")end
  end

  -- footer: result of the last operation, or how list items are used
  rect(x0-10,footer_y,cw+20,1,LINE)
  if view.message and view.message~="" then
    text(x0,footer_y+3,cw,26,view.message,13,view.message_ok==false and BAD or GOOD)
  elseif #items>0 and current.item_action then
    text(x0,footer_y+3,cw,26,"双击列表里的一项来操作",12,OFF)
  end
  return result
end

-- Topmost region under the point, or nil. The second result is the region's index.
function M.HitTest(hits,x,y)
  for index=#hits,1,-1 do
    local region=hits[index]
    if x>=region.x and x<region.x+region.w and y>=region.y and y<region.y+region.h then return region.action,index end
  end
end
function M.Inside(box,x,y)
  return box~=nil and x>=box.x and x<box.x+box.w and y>=box.y and y<box.y+box.h
end
-- Cheap change detector for a command list.
function M.Signature(commands)
  local parts={}
  for index,command in ipairs(commands)do
    parts[index]=table.concat({command.kind,command.x,command.y,command.w,command.h,command.text or "",
      command.size or "",command.align or "",command.radius or "",command.color[1],command.color[2],command.color[3],
      command.color[4]},"|")
  end
  return table.concat(parts,"\n")
end
return M
