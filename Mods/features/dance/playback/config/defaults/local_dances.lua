-- Dance entry settings.
return {
  -- Optional keyboard shortcuts. None by default: the game uses the F keys itself, and
  -- the dance page of the panel (opened with ";") does the same things with the mouse.
  -- `key` and `modifiers` are UnityEngine.KeyCode names; a binding with more modifiers
  -- wins over one with fewer. Example:
  --   toggle   = { key = "F5" },                                -- play / stop the selected dance
  --   next     = { key = "F5", modifiers = { "LeftControl" } }, -- select the next dance
  --   previous = { key = "F5", modifiers = { "LeftShift" } },   -- select the previous dance
  hotkeys = {
  },
  -- Seconds a dance may stay in "loading" before it is abandoned.
  load_timeout = 15.0,
  -- Seconds between attempts to finish a stop the backend has not confirmed yet.
  stop_retry_interval = 0.1,
  -- Stand-ins (the copies that dance).
  standin = {
    -- Keep the cloth simulation of hair and clothes. false = rigid hair and skirts.
    cloth = true,
    -- How strongly the simulation shows, 0..1. nil keeps the value the game uses for
    -- that character (about 0.15-0.2 on the characters looked at); 1 is very loose.
    cloth_weight = nil,
    -- Show the weapon the character carries. false = the copy dances without it.
    weapons = false,
    -- Play the song's facial expressions (from the MMD motion) on the copy's face.
    face = true,
  },
  -- What a song brings besides the dance. Both can also be switched on the dance page; the
  -- page's choice is remembered and wins over these defaults.
  media = {
    camera = true,          -- the song's own camera work takes the view while it plays
    music = true,           -- the song's music (local file made by build_library.py --music)
    music_volume = 0.8,     -- 0..1
    -- the music is put back in step with the dance when they drift further apart than this (s)
    music_tolerance = 0.12,
  },
}
