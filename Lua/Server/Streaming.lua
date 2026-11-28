-- Server streaming: sending binary chunks to clients over Barotrauma networking
-- (with acknowledgements, a sliding window, a bandwidth budget and resend support).

local S = JUKEBOX.Server

local transfers = {} -- active transfers: { client, track, index, acked, lastAckAt, resends, dead }

local function removeTransfers(client)
    for n = #transfers, 1, -1 do
        if transfers[n].client == client then
            table.remove(transfers, n)
        end
    end
end

local function findTransfer(client, id)
    for _, t in ipairs(transfers) do
        if t.client == client and t.track.id == id then
            return t
        end
    end
    return nil
end

-- startIndex = number of chunks the client already has in order (0 for a fresh download)
local function startTransfer(client, track, startIndex)
    removeTransfers(client) -- one transfer per client
    transfers[#transfers + 1] = {
        client = client,
        track = track,
        index = startIndex,   -- chunks sent so far (next chunk to send is index + 1)
        acked = startIndex,   -- chunks confirmed by the client (in order)
        lastAckAt = os.time(),
        resends = 0,
        dead = false,
    }
end

local function sendFail(client, id, reason)
    pcall(function()
        local conn = client.Connection
        if conn == nil then return end
        local msg = Networking.Start("jukebox.fail")
        msg.WriteUInt32(id)
        msg.WriteString(reason)
        Networking.Send(msg, conn)
    end)
end

local function sendChunk(t)
    local conn = t.client.Connection
    if conn == nil then error("client has no connection") end

    local track = t.track
    local i = t.index + 1

    local msg = track.packets[i]
    if msg == nil then
        local data = track.chunks[i]
        msg = Networking.Start("jukebox.chunk")
        msg.WriteUInt32(track.id)
        msg.WriteUInt32(i)
        msg.WriteUInt16(#data)
        -- MoonSharp converts a numeric Lua table to byte[] without text encoding.
        msg.WriteBytes({ string.byte(data, 1, #data) }, 0, #data)
        track.packets[i] = msg -- reuse the packed message for every client and resend
        track.chunks[i] = nil
    end
    Networking.Send(msg, conn)

    t.index = i
end

Hook.Add("think", "jukeboxSendChunks", function()
    local state = S.state
    if #transfers == 0 then
        state.credit = 0
        return
    end

    -- drop clients that stopped acknowledging (gone, or gave up)
    local now = os.time()
    for n = #transfers, 1, -1 do
        if transfers[n].track ~= state.currentTrack then
            table.remove(transfers, n)
        elseif now - transfers[n].lastAckAt > S.IDLE_TIMEOUT then
            print("[jukebox] transfer dropped, no acknowledgement from " .. tostring(transfers[n].client.Name))
            table.remove(transfers, n)
        end
    end

    local count = #transfers
    if count == 0 then
        state.credit = 0
        return
    end

    -- add this tick's share of the bandwidth budget (with a small carry-over cap)
    state.credit = math.min(state.credit + S.CHUNK_BUDGET_PER_TICK, S.CHUNK_BUDGET_PER_TICK * S.BURST_TICKS)

    local start = state.roundRobin % count
    state.roundRobin = start + 1

    -- each pass gives every active transfer one chunk, so the budget is shared fairly.
    -- A transfer that already has WINDOW_CHUNKS unacknowledged chunks in flight waits for an ack.
    for pass = 1, S.MAX_CLIENT_CHUNKS_PER_TICK do
        local progressed = false

        for k = 0, count - 1 do
            if state.credit < 1 then break end
            local t = transfers[((start + k) % count) + 1]
            if not t.dead and t.index < t.track.total and (t.index - t.acked) < S.WINDOW_CHUNKS then
                if pcall(sendChunk, t) then
                    state.credit = state.credit - 1
                    progressed = true
                else
                    t.dead = true
                end
            end
        end

        if not progressed or state.credit < 1 then break end
    end

    for n = #transfers, 1, -1 do
        if transfers[n].dead then
            print("[jukebox] transfer aborted (client gone?)")
            table.remove(transfers, n)
        end
    end
end)

Hook.Add("client.disconnected", "jukeboxTransferDisconnected", function(client)
    removeTransfers(client)
end)

-- a client asks for the audio of the announced track
Networking.Receive("jukebox.need", function(msg, client)
    local id = msg.ReadUInt32()
    local currentTrack = S.state.currentTrack

    if currentTrack == nil or currentTrack.id ~= id then
        sendFail(client, id, "track is no longer available")
        return
    end

    startTransfer(client, currentTrack, 0)
    print("[jukebox] sending " .. currentTrack.vid .. " (" .. currentTrack.total .. " chunks) to " .. tostring(client.Name))
end)

-- a client reports progress: how many chunks it has in order, and whether it is stalled
Networking.Receive("jukebox.ack", function(msg, client)
    local id = msg.ReadUInt32()
    local contiguous = msg.ReadInt32()
    local stalled = msg.ReadBoolean()
    local currentTrack = S.state.currentTrack

    if currentTrack == nil or currentTrack.id ~= id then
        sendFail(client, id, "track is no longer available")
        return
    end
    if contiguous < 0 or contiguous > currentTrack.total then return end

    local t = findTransfer(client, id)

    if t == nil then
        -- no transfer running for this client: treat it as a resume request (unless it already has everything)
        if contiguous < currentTrack.total then
            startTransfer(client, currentTrack, contiguous)
            print("[jukebox] resuming " .. currentTrack.vid .. " for " .. tostring(client.Name) .. " from chunk " .. (contiguous + 1))
        end
        return
    end

    if contiguous > t.acked then t.acked = contiguous end
    t.lastAckAt = os.time()

    if t.acked >= t.track.total then
        print("[jukebox] transfer confirmed by " .. tostring(client.Name) .. ": " .. t.track.vid
            .. " (" .. t.resends .. " resend requests)")
        removeTransfers(client)
        return
    end

    if stalled then
        -- the client is missing chunks it should have received: send again from the first missing one
        t.resends = t.resends + 1
        t.index = t.acked
        print("[jukebox] " .. tostring(client.Name) .. " stalled at chunk " .. (t.acked + 1) .. ", resending")
    end
end)
