JUKEBOX.Server = {}

local S = JUKEBOX.Server

S.GATEWAY = "http://127.0.0.1:8077"

S.GATEWAY_CACHE_DIR = JUKEBOX.Path .. "/cache"

S.JUKEBOX_ID = "op_clownjukebox" -- item prefab identifier of the jukebox
S.MAX_DURATION = 600             -- seconds (10 minutes)
S.READY_TIMEOUT = 60             -- maximum wait for clients to download

S.SERVER_CACHE = JUKEBOX.Path .. "/servercache"

S.CHUNK_SIZE = JUKEBOX.ChunkSize
S.UPLINK_MBIT = 100
S.UPLINK_SHARE = 0.5
S.MAX_CLIENT_CHUNKS_PER_TICK = 8
S.WINDOW_CHUNKS = 512
S.IDLE_TIMEOUT = 60
S.TICKS_PER_SECOND = 60
S.WIRE_BYTES_PER_CHUNK = S.CHUNK_SIZE + 10 + 150 -- binary payload, chunk header, estimated transport overhead
S.BURST_TICKS = 3

S.CHUNK_BUDGET_PER_TICK =
    (S.UPLINK_MBIT * 1000000 / 8 * S.UPLINK_SHARE) / S.TICKS_PER_SECOND / S.WIRE_BYTES_PER_CHUNK

S.state = {
    pending = false,   -- preparing a track or waiting for clients
    songEndsAt = 0,     -- os.time() when the announced song ends
    currentTrack = nil, -- { id, vid, chunks, packets, total, size } (last prepared track)
    nextTransferId = 0,
    credit = 0,         -- chunks we are currently allowed to send
    roundRobin = 0,     -- which transfer starts the next tick
}

local path = JUKEBOX.Path .. "/Lua/Server"

dofile(path .. "/Helpers.lua")
dofile(path .. "/Audio.lua")
dofile(path .. "/Streaming.lua")
dofile(path .. "/Requests.lua")
