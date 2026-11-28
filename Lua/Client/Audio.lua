JUKEBOX.Audio = {}

LuaUserData.MakeFieldAccessible(Descriptors["Barotrauma.Sounds.SoundManager"], "playingChannels")

local RANGE = 550.0
local FADE_START = RANGE * 0.35
local FADE_END = RANGE * 1.7
local BEHIND_WALL_FACTOR = 0.25
local WATER_THRESHOLD = 50 -- Hull.WaterPercentage is 0–100
local WATER_FACTOR = 0.7
local CHECK_INTERVAL = 0.2

local VANILLA_TRACKS = {
    "Accordion Irish Remix",
    "Zack The Rabid Ripper",
    "Seafloor Cries Sub%-Night Remix",
    "Alien Syndicate Remix",
}

local channel = nil
local sound = nil
local currentItem = nil
local channelStartedAt = 0
local endGrace = 5.0 -- seconds to tolerate IsPlaying==false (stream buffering)
local attenuation = 1
local nextRoomCheck = 0
local nextVanillaCheck = 0

local function stopPlayback()
    if channel ~= nil then
        pcall(function() channel.Dispose() end)
        channel = nil
    end
    if sound ~= nil then
        pcall(function() sound.Dispose() end)
        sound = nil
    end
    currentItem = nil
    attenuation = 1
    nextRoomCheck = 0
    nextVanillaCheck = 0
end

function JUKEBOX.Audio.Play(vid, item)
    local path = JUKEBOX.Path .. "/cache/" .. vid .. ".ogg"
    if not File.Exists(path) then return end

    stopPlayback()

    local ok = pcall(function()
        sound = Game.SoundManager:LoadSound(path, true)
        currentItem = item
    end)

    if not ok then stopPlayback() end
end

function JUKEBOX.Audio.Stop()
    stopPlayback()
end

local function applyGain()
    if channel == nil or currentItem == nil then return end

    pcall(function()
        local pos = currentItem.WorldPosition
        channel.Position = Vector3(pos.X, pos.Y, 0)

        local listener = Game.SoundManager.ListenerPosition
        if listener == nil then return end

        local dx, dy = listener.X - pos.X, listener.Y - pos.Y
        local dist = math.sqrt(dx * dx + dy * dy)
        local gain = 1.0

        if dist > FADE_END then
            gain = 0.0
        elseif dist > FADE_START then
            gain = 1.0 - (dist - FADE_START) / (FADE_END - FADE_START)
        end

        local now = Timer.GetTime()
        if now >= nextRoomCheck then
            nextRoomCheck = now + CHECK_INTERVAL
            attenuation = 1
            local listenerHull = Hull.FindHull(Vector2(listener.X, listener.Y))
            local itemHull = Hull.FindHull(Vector2(pos.X, pos.Y))
            if listenerHull == nil or listenerHull ~= itemHull then
                local barriers = JUKEBOX.Net.countBarriers(Vector2(listener.X, listener.Y), pos)
                attenuation = BEHIND_WALL_FACTOR ^ barriers
            end

            -- Volume reduction when either room is more than half flooded.
            if (itemHull ~= nil and itemHull.WaterPercentage > WATER_THRESHOLD)
                or (listenerHull ~= nil and listenerHull.WaterPercentage > WATER_THRESHOLD) then
                attenuation = attenuation * WATER_FACTOR
            end
        end

        channel.Gain = gain * attenuation
    end)
end

local function muteVanillaJukebox()
    pcall(function()
        for pool in Game.SoundManager.playingChannels do
            for ch in pool do
                if ch ~= nil and ch ~= channel and ch.Sound ~= nil then
                    local filename = tostring(ch.Sound.Filename or "")
                    for _, track in ipairs(VANILLA_TRACKS) do
                        if string.find(filename, track) then
                            ch.Gain = 0
                            break
                        end
                    end
                end
            end
        end
    end)
end

Hook.Patch("jukeboxGain", "Barotrauma.Sounds.SoundManager", "Update", {}, function()
    if channel ~= nil and channel.IsPlaying then
        applyGain()
    end
end, Hook.HookMethodType.After)

Hook.Add("think", "jukeboxAudio", function()
    if channel == nil and sound ~= nil then
        local ready = false
        local readyOk, readyErr = pcall(function() ready = not sound.Loading end)
        if not readyOk then
            print("[jukebox] loading check error: " .. tostring(readyErr))
            stopPlayback()
            return
        end

        if ready then
            local playOk, playErr
            if currentItem ~= nil then
                local pos = currentItem.WorldPosition
                playOk, playErr = pcall(function()
                    channel = sound:Play(1.0, RANGE, Vector3(pos.X, pos.Y, 0))
                end)
            else
                playOk, playErr = pcall(function()
                    channel = sound:Play(1.0)
                end)
            end
            if not playOk then
                print("[jukebox] play error: " .. tostring(playErr))
                stopPlayback()
                return
            end
            if channel ~= nil then
                channelStartedAt = Timer.GetTime()
                print("[jukebox] playing " .. tostring(sound.Filename))
            else
                print("[jukebox] sound:Play returned nil (retrying next tick)")
            end
        end
    end

    local playing = channel ~= nil and channel.IsPlaying

    if playing and Timer.GetTime() >= nextVanillaCheck then
        nextVanillaCheck = Timer.GetTime() + CHECK_INTERVAL
        muteVanillaJukebox()
    end

    local tooEarly = channel ~= nil and (Timer.GetTime() - channelStartedAt) < endGrace
    if channel ~= nil and not playing and not tooEarly then
        stopPlayback()
    end
end)
