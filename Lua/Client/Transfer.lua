-- Client transfer: receiving the audio file from the server in binary chunks
-- (acknowledging progress and asking for a resend when the transfer stalls).

local N = JUKEBOX.Net

local TRANSFER_TIMEOUT = 30 -- seconds without any new chunk before giving up
local STALL_SECONDS = 3     -- seconds without a new chunk before asking the server to resend
local ACK_EVERY = 64        -- send a progress acknowledgement every N received chunks

-- shared transfer state (also used by Play.lua)
N.announced = nil -- { id, vid, at, duration, itemId } latest announced track
N.incoming = nil  -- transfer in progress (see jukebox.track handler for fields)

-- tells the server how many chunks we have in order; stalled = please resend from the first missing one
local function sendAck(t, stalled)
    local msg = Networking.Start("jukebox.ack")
    msg.WriteUInt32(t.id)
    msg.WriteInt32(t.contiguous)
    msg.WriteBoolean(stalled)
    msg.WritePadBits()
    Networking.Send(msg)
end

-- don't start a song that already ended (or was replaced) while we were downloading
local function stillRelevant(id)
    local announced = N.announced
    return announced ~= nil and announced.id == id
end

local function deleteIfExists(path)
    pcall(function()
        if File.Exists(path) then File.Delete(path) end
    end)
end

local function finishTransfer(t)
    local cacheDir = JUKEBOX.Path .. "/cache"
    if not File.Exists(cacheDir) then
        File.CreateDirectory(cacheDir)
    end

    local savePath = N.cachePath(t.vid)
    local tmpPath = savePath .. ".part"
    deleteIfExists(tmpPath)

    if t.bytes ~= t.totalBytes then
        print("[jukebox] transfer corrupted (got " .. t.bytes .. " bytes, expected " .. t.totalBytes .. ")")
        return
    end

    -- write the assembled chunks in order
    local wrote = false
    local f = io.open(tmpPath, "wb")
    if f ~= nil then
        wrote = pcall(function()
            for i = 1, t.total do
                f:write(t.chunks[i])
            end
        end)
        pcall(function() f:close() end)
    end

    -- sanity check: size on disk must match (skipped if seek is unavailable)
    if wrote then
        local okSize, size = pcall(function()
            local rf = io.open(tmpPath, "rb")
            if rf == nil then return nil end
            local s = rf:seek("end")
            rf:close()
            return s
        end)
        if okSize and size ~= nil and size ~= t.totalBytes then
            print("[jukebox] written file size mismatch (" .. tostring(size) .. " vs " .. t.totalBytes .. ")")
            wrote = false
        end
    end

    if wrote then
        pcall(function() File.Move(tmpPath, savePath) end)
        wrote = File.Exists(savePath)
    end

    if not wrote then
        deleteIfExists(tmpPath)
        print("[jukebox] could not save downloaded track: " .. t.vid)
        return
    end

    print("[jukebox] received: " .. t.title .. " -> " .. savePath .. " (" .. t.total .. " chunks)")

    if stillRelevant(t.id) then
        print("[jukebox] download finished: " .. t.title .. ", waiting for server sync...")
        local msg = Networking.Start("jukebox.ready")
        msg.WriteUInt32(t.id)
        Networking.Send(msg)
    else
        print("[jukebox] track finished downloading too late to play: " .. t.title)
    end
end

-- ---------------------------------------------------------------------------
-- network handlers
-- ---------------------------------------------------------------------------

Networking.Receive("jukebox.track", function(msg)
    local id = msg.ReadUInt32()
    local vid = msg.ReadString()
    local title = msg.ReadString()
    local duration = msg.ReadString()
    local itemId = msg.ReadInt32()
    local total = msg.ReadInt32()
    local totalBytes = msg.ReadInt32()
    if id == 0 or totalBytes <= 0 or total ~= math.ceil(totalBytes / JUKEBOX.ChunkSize) then return end
    print("[jukebox] queued: " .. title .. " (" .. vid .. ", " .. duration .. "s, jukebox item #" .. tostring(itemId) .. ")")

    N.announced = { id = id, vid = vid, at = os.time(), duration = tonumber(duration) or 0, itemId = itemId }
    N.incoming = nil -- drop any half-received older track

    -- already cached: just play it
    if File.Exists(N.cachePath(vid)) then
        print("[jukebox] already downloaded: " .. title .. ", waiting for server sync...")
        local msg = Networking.Start("jukebox.ready")
        msg.WriteUInt32(id)
        Networking.Send(msg)
        return
    end

    N.incoming = {
        id = id,
        vid = vid,
        title = title,
        chunks = {},
        received = 0,        -- number of distinct chunks received
        bytes = 0,
        total = total,
        totalBytes = totalBytes,
        contiguous = 0, -- chunks received in order from the start (1..contiguous)
        ackedAt = 0,
        lastAt = os.time(),
        nudgedAt = 0,
    }
    print("[jukebox] requesting audio from server: " .. title)
    N.requestTrack(id)
end)

Networking.Receive("jukebox.chunk", function(msg)
    if msg.LengthBits - msg.BitPosition < 80 then return end -- 10-byte header
    local id = msg.ReadUInt32()
    local index = msg.ReadUInt32()
    local size = msg.ReadUInt16()

    local t = N.incoming
    if t == nil or t.id ~= id then return end -- stale transfer
    if index < 1 or index > t.total or t.chunks[index] ~= nil then return end

    local expected = math.min(JUKEBOX.ChunkSize, t.totalBytes - (index - 1) * JUKEBOX.ChunkSize)
    if size ~= expected or msg.LengthBits - msg.BitPosition < size * 8 then return end

    -- ReadBytes returns a numeric Lua table; string.char preserves every byte, including NUL.
    local data = string.char(table.unpack(msg.ReadBytes(size)))

    t.chunks[index] = data
    t.received = t.received + 1
    t.bytes = t.bytes + #data
    t.lastAt = os.time()

    -- advance the in-order pointer
    local c = t.contiguous
    while t.chunks[c + 1] ~= nil do
        c = c + 1
    end
    t.contiguous = c

    if t.received >= t.total then
        N.incoming = nil
        pcall(sendAck, t, false) -- tell the server we have everything
        finishTransfer(t)
    elseif t.received - t.ackedAt >= ACK_EVERY then
        t.ackedAt = t.received
        pcall(sendAck, t, false)
    end
end)

Networking.Receive("jukebox.fail", function(msg)
    local id = msg.ReadUInt32()
    local reason = msg.ReadString()
    local t = N.incoming
    if t == nil or t.id ~= id then return end
    print("[jukebox] server could not send " .. t.vid .. ": " .. reason)
    N.incoming = nil
end)

Hook.Add("think", "jukeboxTransferTimeout", function()
    local t = N.incoming
    if t == nil then return end

    local now = os.time()
    local idle = now - t.lastAt

    if idle > TRANSFER_TIMEOUT then
        print("[jukebox] download timed out: " .. t.title .. " (got "
            .. t.received .. "/" .. tostring(t.total) .. " chunks)")
        N.incoming = nil
    elseif idle >= STALL_SECONDS and now - t.nudgedAt >= STALL_SECONDS then
        t.nudgedAt = now
        print("[jukebox] download stalled at chunk #" .. (t.contiguous + 1) .. " (got "
            .. t.received .. "/" .. tostring(t.total) .. "), asking the server to resend")
        pcall(sendAck, t, true)
    end
end)
