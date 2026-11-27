-- External panel bridge settings.
return {
  -- UnityEngine.KeyCode name of the key that shows / hides the panel. It is read inside
  -- the game, so it only reacts while the game window has focus. Set to nil to disable.
  toggle_key = "Semicolon",
  -- Seconds between checks for a command written by the panel.
  command_interval = 0.1,
  -- Seconds between rebuilds of the published menu state (written only when it changed).
  publish_interval = 0.5,
  -- The state file is rewritten at least this often so the panel can tell the game is alive.
  heartbeat_interval = 1.0,
  -- A command older than this many seconds is discarded (e.g. clicked while the game was closed).
  command_max_age = 10,
  -- In-game window: what the game must not see while the window is open, so that a click
  -- on a button is not also an attack.
  --   "hover"  the game's own controls are switched off while the mouse is over the window
  --   "open"   ... the whole time the window is open (walking included)
  --   "off"    never
  block_game_input = "hover",
}
