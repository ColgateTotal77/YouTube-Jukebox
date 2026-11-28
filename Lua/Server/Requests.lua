-- Server: announcing tracks and handling song requests
-- (pricing, payment via the client wallet, gateway /info and /fetch calls).

local S = JUKEBOX.Server

-- Sends the play command once every client has confirmed it downloaded the track.
local function checkTrackReady()
    local currentTrack = S.state.currentTrack
    if currentTrack == nil or currentTrack.waitingOn == nil then return end

    -- If anyone is still on the list, stop and wait
    if next(currentTrack.waitingOn) ~= nil and os.time() < currentTrack.readyDeadline then return end
    if next(currentTrack.waitingOn) ~= nil then
        print("[jukebox] readiness timeout, starting without unavailable clients")
    end

    S.state.pending = false
    S.state.songEndsAt = os.time() + currentTrack.duration

    print("[jukebox] broadcasting play command for " .. currentTrack.vid)
    local msg = Networking.Start("jukebox.play")
    msg.WriteUInt32(currentTrack.id)
    Networking.Send(msg)

    currentTrack.waitingOn = nil -- Clear the list so it doesn't fire twice
end

local function broadcastTrack(vid, title, duration, itemId)
    local state = S.state
    local currentTrack = state.currentTrack
    currentTrack.duration = tonumber(duration) or 0
    currentTrack.readyDeadline = os.time() + S.READY_TIMEOUT
    currentTrack.itemId = itemId -- Save this so we can send it in the play command
    currentTrack.waitingOn = {}

    -- Add every currently connected client to the checklist
    for _, client in ipairs(Client.ClientList) do
        currentTrack.waitingOn[client] = true
    end

    local msg = Networking.Start("jukebox.track")
    msg.WriteUInt32(currentTrack.id)
    msg.WriteString(vid)
    msg.WriteString(title)
    msg.WriteString(duration)
    msg.WriteInt32(itemId)
    msg.WriteInt32(currentTrack.total)
    msg.WriteInt32(currentTrack.size)
    Networking.Send(msg)

    checkTrackReady() -- Check immediately in case playing solo
end

Networking.Receive("jukebox.ready", function(msg, client)
    local id = msg.ReadUInt32()
    local currentTrack = S.state.currentTrack
    if currentTrack ~= nil and currentTrack.id == id and currentTrack.waitingOn ~= nil then
        currentTrack.waitingOn[client] = nil
        checkTrackReady()
    end
end)

Networking.Receive("jukebox.request", function(msg, client)
    local url = msg.ReadString()
    local itemId = msg.ReadInt32()

    -- the request must come from a real jukebox item
    if not S.isJukeboxItem(S.findItemById(itemId)) then
        print("[jukebox] request from " .. tostring(client.Name) .. " rejected: no jukebox with item ID " .. tostring(itemId))
        S.sendServerMessage("Could not find that jukebox.")
        return
    end

    if JUKEBOX.IsPlaying() then
        S.sendServerMessage("A song is already playing, try again when it ends.")
        return
    end

    S.state.pending = true
    -- phase 1: metadata only (no download), so we can check the length, price the song
    -- and check the wallet BEFORE the gateway starts converting anything
    Networking.HttpPost(S.GATEWAY .. "/info", function(result)
        local ok, _, _, duration = S.parseGatewayResponse(result)
        if not ok then
            S.state.pending = false
            local err = S.gatewayError(result)
            print("[jukebox] gateway error (info): " .. err)
            S.sendServerMessage("Could not load that song (" .. err .. ").")
            return
        end

        local dur = tonumber(duration) or 0

        if dur > S.MAX_DURATION then
            S.state.pending = false
            S.sendServerMessage("That song is too long (max " .. math.floor(S.MAX_DURATION / 60) .. " minutes).")
            return
        end

        local price = S.getSongPrice(dur)
        local wallet = nil
        local charged = 0

        -- phase 2: payment check BEFORE the download starts
        if price > 0 then
            pcall(function()
                if client.Character ~= nil then wallet = client.Character.Wallet end
            end)

            if wallet == nil then
                S.state.pending = false
                S.sendServerMessage("You have no wallet to pay with.")
                return
            end

            local canAfford = false
            pcall(function() canAfford = wallet.Balance >= price end)

            if not canAfford then
                S.state.pending = false
                S.sendServerMessage("Not enough money, you need $" .. price .. ".")
                return
            end

            local paid = false
            pcall(function() paid = wallet.TryDeduct(price) end)

            if not paid then
                S.state.pending = false
                S.sendServerMessage("Not enough money, you need $" .. price .. ".")
                return
            end

            charged = price
        end

        -- payment succeeded: gateway converts the video
        Networking.HttpPost(S.GATEWAY .. "/fetch", function(result2)
            local ok2, vid2, title2, duration2 = S.parseGatewayResponse(result2)
            if not ok2 then
                S.state.pending = false
                local err2 = S.gatewayError(result2)
                print("[jukebox] gateway error (fetch): " .. err2)
                S.refund(wallet, charged)
                S.sendServerMessage("Could not load that song (" .. err2 .. ").")
                return
            end

            -- make the .ogg readable here (directly from the gateway cache when GATEWAY_CACHE_DIR is set)
            S.ensureServerFile(vid2, function(okFile, pathOrErr)
                if not okFile then
                    S.state.pending = false
                    print("[jukebox] " .. tostring(pathOrErr))
                    S.refund(wallet, charged)
                    S.sendServerMessage("Could not load that song (" .. tostring(pathOrErr) .. ").")
                    return
                end

                local chunks, size = S.loadChunks(pathOrErr)
                if chunks == nil then
                    S.state.pending = false
                    print("[jukebox] could not read " .. tostring(pathOrErr))
                    S.refund(wallet, charged)
                    S.sendServerMessage("Could not load that song (audio file unreadable).")
                    return
                end

                S.state.nextTransferId = S.state.nextTransferId % 4294967295 + 1
                S.state.currentTrack = {
                    id = S.state.nextTransferId,
                    vid = vid2,
                    chunks = chunks,
                    packets = {},
                    total = #chunks,
                    size = size,
                }

                if charged > 0 then
                    local bank = nil
                    pcall(function() bank = Game.GameSession.Campaign.Bank end)
                    if bank ~= nil then
                        pcall(function() bank.Give(charged) end)
                    end
                    S.sendServerMessage(client.Name .. " paid $" .. charged .. " for " .. title2)
                end

                print("[jukebox] announcing " .. vid2 .. " at jukebox item #" .. tostring(itemId))
                broadcastTrack(vid2, title2, duration2, itemId)
            end)
        end, url)
    end, url)
end)

Hook.Add("think", "jukeboxReadyTimeout", function()
    local track = S.state.currentTrack
    if track ~= nil and track.waitingOn ~= nil and os.time() >= track.readyDeadline then
        checkTrackReady()
    end
end)

Hook.Add("client.disconnected", "jukeboxRequestsDisconnected", function(client)
    local currentTrack = S.state.currentTrack
    if currentTrack ~= nil and currentTrack.waitingOn ~= nil and currentTrack.waitingOn[client] then
        currentTrack.waitingOn[client] = nil
        checkTrackReady()
    end
end)
