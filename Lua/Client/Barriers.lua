local N = JUKEBOX.Net

local function intersection(a, b, rect, offset)
    local enter, leave = 0, 1
    local left, top = rect.X + offset.X, rect.Y + offset.Y
    local function clip(start, delta, low, high)
        if math.abs(delta) < 0.0001 then return start >= low and start <= high end
        local first, last = (low - start) / delta, (high - start) / delta
        if first > last then first, last = last, first end
        enter, leave = math.max(enter, first), math.min(leave, last)
        return enter <= leave
    end
    if clip(a.X, b.X - a.X, left, left + rect.Width)
        and clip(a.Y, b.Y - a.Y, top - rect.Height, top)
        and leave > 0.001 and enter < 0.999 then
        return enter, leave
    end
end

function N.countBarriers(listener, source)
    local hits = {}
    local function add(rect, offset)
        local first, last = intersection(listener, source, rect, offset)
        if first ~= nil then hits[#hits + 1] = { first, last } end
    end

    for wall in Structure.WallList do
        if wall.HasBody and not wall.IsPlatform then
            local offset = wall.WorldPosition - wall.Position
            if intersection(listener, source, wall.Rect, offset) ~= nil then
                for i = 0, wall.SectionCount - 1 do
                    local section = wall.GetSection(i)
                    if not section.NoPhysicsBody and not wall.SectionBodyDisabled(i) then
                        add(section.rect, offset)
                    end
                end
            end
        end
    end

    for item in Item.ItemList do
        local offset = item.WorldPosition - item.Position
        if intersection(listener, source, item.Rect, offset) ~= nil then
            local door = item.GetComponentString("Door")
            if door ~= nil and not door.IsBroken and door.OpenState < 0.1 then
                add(item.Rect, offset)
            end
        end
    end

    table.sort(hits, function(a, b) return a[1] < b[1] end)
    local count, last = 0, -1
    for _, hit in ipairs(hits) do
        if hit[1] > last + 0.0001 then count = count + 1 end
        last = math.max(last, hit[2])
    end
    return count
end
