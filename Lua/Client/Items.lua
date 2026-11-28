-- Client jukebox item lookup: by ID, and the nearest jukebox as a fallback.

local JUKEBOX_ID = "op_clownjukebox" -- item prefab identifier of the jukebox

-- true if the item is a (not removed) jukebox
local function isJukeboxItem(item)
    if item == nil then return false end

    local isJukebox = false
    pcall(function()
        isJukebox = tostring(item.Prefab.Identifier) == JUKEBOX_ID
    end)
    if not isJukebox then return false end

    local removed = false
    pcall(function() removed = item.Removed == true end)
    return not removed
end

-- finds an item by its entity ID (nil if there is none)
local function findItemById(id)
    if type(id) ~= "number" or id <= 0 then return nil end

    local found = nil
    pcall(function() found = Entity.FindEntityByID(id) end)
    if found ~= nil then return found end

    -- fallback: scan the item list
    pcall(function()
        for item in Item.ItemList do
            if item.ID == id then
                found = item
                break
            end
        end
    end)
    return found
end

-- fallback when the announced item can't be resolved: the jukebox closest to our character
local function findNearestJukebox()
    local cx, cy = nil, nil
    pcall(function()
        local c = Character.Controlled
        if c ~= nil then
            cx, cy = c.WorldPosition.X, c.WorldPosition.Y
        end
    end)

    local best = nil
    local bestDist = math.huge
    pcall(function()
        for item in Item.ItemList do
            if isJukeboxItem(item) then
                local d = 0
                if cx ~= nil then
                    local dx = item.WorldPosition.X - cx
                    local dy = item.WorldPosition.Y - cy
                    d = dx * dx + dy * dy
                end
                if best == nil or d < bestDist then
                    best = item
                    bestDist = d
                end
            end
        end
    end)
    return best
end

function JUKEBOX.Net.playTrack(vid, itemId)
    local item = findItemById(itemId)

    if not isJukeboxItem(item) then
        print("[jukebox] item #" .. tostring(itemId) .. " not found here, using the nearest jukebox")
        item = findNearestJukebox()
    end

    if item == nil then
        -- never play it without a position: that would be heard everywhere on the map
        print("[jukebox] no jukebox item found on this client, not playing " .. tostring(vid))
        return
    end

    JUKEBOX.Audio.Play(vid, item)
end
