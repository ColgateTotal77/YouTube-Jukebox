-- Server audio file handling: gateway cache (or gateway HTTP) -> raw memory chunks.

local S = JUKEBOX.Server

-- makes sure the .ogg is readable on this machine and returns its path via callback(ok, pathOrError)
function S.ensureServerFile(vid, callback)
    -- fast path: the gateway runs on this machine, read its file directly (no copy at all)
    if S.GATEWAY_CACHE_DIR ~= nil then
        local direct = S.GATEWAY_CACHE_DIR .. "/" .. vid .. ".ogg"
        if File.Exists(direct) then
            callback(true, direct)
            return
        end
        print("[jukebox] not found in GATEWAY_CACHE_DIR, falling back to HTTP: " .. direct)
    end

    if not File.Exists(S.SERVER_CACHE) then
        File.CreateDirectory(S.SERVER_CACHE)
    end

    local finalPath = S.SERVER_CACHE .. "/" .. vid .. ".ogg"
    if File.Exists(finalPath) then
        callback(true, finalPath)
        return
    end

    local tmpPath = finalPath .. ".part"
    S.deleteIfExists(tmpPath)

    print("[jukebox] downloading from gateway: " .. vid)
    Networking.HttpGet(S.GATEWAY .. "/audio/" .. vid .. ".ogg", function(result, status)
        if status ~= 200 then
            S.deleteIfExists(tmpPath)
            callback(false, "audio download failed (" .. tostring(status) .. ")")
            return
        end

        pcall(function() File.Move(tmpPath, finalPath) end)
        if File.Exists(finalPath) then
            callback(true, finalPath)
        else
            S.deleteIfExists(tmpPath)
            callback(false, "could not save audio file")
        end
    end, nil, tmpPath)
end

-- reads the whole file into a list of raw CHUNK_SIZE strings
function S.loadChunks(path)
    local f = io.open(path, "rb")
    if f == nil then return nil end

    local chunks = {}
    local size = 0
    local ok = pcall(function()
        while true do
            local data = f:read(S.CHUNK_SIZE)
            if data == nil or #data == 0 then break end
            chunks[#chunks + 1] = data
            size = size + #data
        end
    end)
    pcall(function() f:close() end)

    if not ok or #chunks == 0 then return nil end
    return chunks, size
end
