do
    -- One scheduler per mission, even if a mission author loads the script twice.
    if FootholdFrontDefenseRuntime then return end
    local runtime = { level = 0 }
    FootholdFrontDefenseRuntime = runtime

    local function blueAircraft()
        local seen = {}
        local count = 0
        for _, unit in ipairs(coalition.getPlayers(coalition.side.BLUE) or {}) do
            if unit:isExist() and unit:getPlayerName() then
                local category = unit:getDesc().category
                if category == Unit.Category.AIRPLANE or category == Unit.Category.HELICOPTER then
                    local id = unit:getID()
                    if not seen[id] then
                        seen[id] = true
                        count = count + 1
                    end
                end
            end
        end
        return count
    end

    local function supportLevel(count, now)
        if count == 0 then
            -- Existing DCS units finish their orders. Never launch into an empty server.
            runtime.pending = nil
            runtime.level = 0
            return 0
        end
        local desired = count == 1 and 1 or (count <= 3 and 0.5 or 0)
        if desired >= runtime.level then
            runtime.level, runtime.pending = desired, nil
        elseif desired ~= runtime.pending then
            runtime.pending, runtime.since = desired, now
        elseif now - runtime.since >= 60 then
            runtime.level, runtime.pending = desired, nil
        end
        return runtime.level
    end

    local function isLandBase(zone)
        if zone.facility == 'carrier' or isCarrierZoneName(zone.zone) then return false end
        if zone.facility == 'airbase' or zone.facility == 'farp' then return true end
        return (zone.isPlaneSpawn or zone.isHeloSpawn) and type(zone.airbaseName) == 'string'
            and zone.airbaseName ~= '' and zone.airbaseName:lower() ~= 'none'
    end

    local function protectedBases(commander, threats)
        local rows = {}
        for _, zone in ipairs(commander.zones) do
            local name = zone.zone
            if zone.side == coalition.side.BLUE and zone.active and not zone.suspended
                and not zone._idleRestorePending and not zone.isHidden and isLandBase(zone) then
                local incoming = threats[name] or 0
                local adjacent = false
                for neighbor in pairs((commander.connectionMap or {})[name] or {}) do
                    local other = commander.indexedZones[neighbor]
                    if other and other.side == coalition.side.RED and other.active and not other.isHidden then
                        adjacent = true
                        break
                    end
                end
                local info = Frontline.GetZoneInfo(name)
                if info and info.side ~= zone.side then info = nil end
                local nearest = info and info.enemyNeighbors and info.enemyNeighbors[1]
                local distance = nearest and nearest.distanceNm or math.huge
                local front = info and info.frontSeg and math.abs(info.distToFrontNm or math.huge) or math.huge
                if incoming > 0 or adjacent or (front <= 35 and distance <= 85) then
                    rows[#rows + 1] = { zone = zone, incoming = incoming, adjacent = adjacent,
                        distance = distance }
                end
            end
        end
        table.sort(rows, function(a, b)
            if a.incoming ~= b.incoming then return a.incoming > b.incoming end
            if a.adjacent ~= b.adjacent then return a.adjacent end
            if a.distance ~= b.distance then return a.distance < b.distance end
            return a.zone.zone < b.zone.zone
        end)
        local bases = {}
        for i, row in ipairs(rows) do bases[i] = row.zone end
        return bases
    end

    local function reportFailure(part, err)
        local key = 'error_' .. part
        local message = tostring(err)
        local previous = runtime[key]
        local now = timer.getTime()
        if not previous or previous.message ~= message or now - previous.time >= 300 then
            env.error('[FrontDefense] ' .. part .. ': ' .. message)
            runtime[key] = {message = message, time = now}
        end
    end

    local function step()
        if not bc or not bc.indexedZones or not bc.zones or not Frontline or not GlobalSettings then return end
        if GlobalSettings.pvpEnabled or GlobalSettings.frontDefenseEnabled == false then
            runtime.level, runtime.pending = 0, nil
            return
        end
        local count = blueAircraft()
        local now = timer.getAbsTime()
        local level = supportLevel(count, now)
        local threats, bases = {}, {}
        if level > 0 then
            local ok, result = pcall(FootholdFrontDefenseGround.incoming, bc)
            if ok then threats = result else reportFailure('ground observations', result) end
            bases = protectedBases(bc, threats)
        end
        if level ~= runtime.reportedLevel or count ~= runtime.reportedCount then
            env.info(string.format('[FrontDefense] blue aircraft=%d support=%g candidate bases=%d',
                count, level, #bases))
            runtime.reportedLevel, runtime.reportedCount = level, count
        end
        local ctx = { bc = bc, bases = bases, level = level, now = now, groundThreats = threats }
        local ok, err = pcall(FootholdFrontDefenseAir.reconcile, ctx)
        if not ok then reportFailure('air', err) end
        ok, err = pcall(FootholdFrontDefenseGround.reconcile, ctx)
        if not ok then reportFailure('ground', err) end
    end

    local function tick(_, time)
        runtime.nextAt = time + 15
        local ok, err = pcall(step)
        if not ok then reportFailure('scheduler', err) end
        return runtime.nextAt
    end
    runtime.nextAt = timer.getTime() + 1
    runtime.timer = timer.scheduleFunction(tick, nil, runtime.nextAt)
    local events = {}
    function events:onEvent(event)
        if not event or (event.id ~= world.event.S_EVENT_BIRTH and
            event.id ~= world.event.S_EVENT_PLAYER_ENTER_UNIT) then return end
        local unit = event.initiator
        if not unit or not unit.getPlayerName or not unit:isExist() or
            not unit:getPlayerName() or unit:getCoalition() ~= coalition.side.BLUE then return end
        local when = timer.getTime() + 1
        if runtime.nextAt > when then
            timer.setFunctionTime(runtime.timer, when)
            runtime.nextAt = when
        end
    end
    world.addEventHandler(events)
end
