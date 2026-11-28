-- Client networking: sending requests, receiving track announcements,
-- and receiving the audio file from the server in binary chunks.
-- The announcement carries the ID of the jukebox item; the song is always played
-- positionally at that jukebox (never as a global, non-positional sound).

JUKEBOX.Net = {}

local path = JUKEBOX.Path .. "/Lua/Client"

dofile(path .. "/Barriers.lua")
dofile(path .. "/Request.lua")  -- sending jukebox.request / jukebox.need
dofile(path .. "/Transfer.lua") -- receiving chunks, acknowledgements, resends
dofile(path .. "/Play.lua")     -- starting playback at the announced jukebox
dofile(path .. "/Items.lua")    -- jukebox item lookup, positional playback
