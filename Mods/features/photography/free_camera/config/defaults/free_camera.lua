-- Free camera (菜单"拍摄 → 自由相机"). Key names are UnityEngine.KeyCode names.
return {
  -- a key that switches the free camera on and off; nil = only the menu button
  -- (the game uses many keys itself - pick one it leaves free, e.g. "F8")
  toggle_key = nil,
  speeds = { 1, 2.5, 5, 10, 20 },        -- metres per second, cycled by "速度"
  speed = 3,                             -- which of them at the start
  mouse_look = 2.0,                      -- degrees per unit of mouse movement (hold the right button)
  key_look = 90,                         -- degrees per second with the arrow keys
  max_distance = 120,                    -- metres from the character; the game stops drawing far away
  path_segment = 3,                      -- seconds from one saved spot to the next
  max_spots = 8,
  -- the game's own controls are switched off while flying, so W/A/S/D do not walk the character
  block_game_input = true,
  keys = {
    forward = "W", back = "S", left = "A", right = "D", up = "E", down = "Q",
    fast = "LeftShift", slow = "LeftControl",
    look_left = "LeftArrow", look_right = "RightArrow", look_up = "UpArrow", look_down = "DownArrow",
    roll_left = "Z", roll_right = "C", level = "X",
    zoom_in = "RightBracket", zoom_out = "LeftBracket",
  },
}
