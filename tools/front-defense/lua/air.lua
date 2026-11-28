-- Defensive PvE CAP. Launch through Foothold's own patrol commanders so that the
-- map, era, warehouse, runway, flight state and save system own the aircraft.
do
    local air = {}
    FootholdFrontDefenseAir = air
    local nm = 1852
    local sharedRadius = 12 * nm
    local maxLaunchAttempts = 3

    local function friendly(zone)
        return zone and zone.side == coalition.side.BLUE and zone.active
            and not zone.isHidden and not zone.suspended
    end

    local function point(zone)
        return zone and zone._cz and zone._cz.point
    end

    local function distanceSquared(a, b)
        if not a or not b then return math.huge end
        local dx, dz = a.x - b.x, (a.z or a.y) - (b.z or b.y)
        return dx * dx + dz * dz
    end

    function air.searchTask(gc, search)
        if not gc or not gc._frontDefensePatrol then return search end
        local base = gc.zoneCommander.battleCommander.indexedZones[gc.targetzone]
        local center = point(base)
        -- Use the saved station as a fallback while a removed base is being reconciled.
        center = center or gc._currentCapHoldingPoint
        if not center then return { id = 'EngageTargets', params = { maxDist = 0,
            maxDistEnabled = true, targetTypes = {'Air'}, priority = 0 } } end
        return { id = 'EngageTargetsInZone', params = {
            point = { x = center.x, y = center.z or center.y },
            zoneRadius = 24 * nm, targetTypes = search.params.targetTypes, priority = 0,
        } }
    end

    local function patrol(gc)
        return gc.mission == 'patrol' and gc.MissionType == 'CAP'
            and (gc.type == 'air' or gc.type == 'carrier_air')
            and gc.unitCategory == Unit.Category.AIRPLANE
    end

    local function reserveName(source, slot)
        return 'FrontDefenseCAP-' .. slot .. '-' .. source.zone
    end

    local function hasFighters(bc)
        if not bc._frontDefenseTemplateProbe then
            if type(CapPlaneTemplate) ~= 'table' or #CapPlaneTemplate == 0 then return false end
            bc._frontDefenseTemplateProbe = setmetatable({template = 'CapPlaneTemplate'}, {__index = GroupCommander})
        end
        return bc._frontDefenseTemplateProbe:_templateSupportsSide(coalition.side.BLUE)
    end

    local function reserve(bc, source, slot)
        local id = reserveName(source, slot)
        local cap = bc.directorCapabilitiesById[id]
        if not cap then
            cap = DirectorCapability:new({name = id, mission = 'patrol', MissionType = 'CAP',
                targetzone = source.zone, template = 'CapPlaneTemplate', frontDefenseReserve = true})
            bc:registerDirectorCapability(source, cap)
        end
        if cap.frontDefenseReserve then return cap end
    end

    -- Recreate just the catalogue record. The native restore path owns the flight.
    function air.restoreReserve(bc, saved, id)
        if saved.frontDefensePatrol ~= true or type(id) ~= 'string' then return end
        local slot, zone = id:match('^FrontDefenseCAP%-(%d+)%-(.+)$')
        slot = tonumber(slot)
        local source = slot and bc.indexedZones[zone]
        if source and zone == saved.originZone and slot >= 1 and slot <= 12
            and reserveName(source, slot) == id and hasFighters(bc) then
            return reserve(bc, source, slot)
        end
    end

    -- Some scenarios have no authored patrol routes at their initially BLUE airfields.
    -- Borrow the same map/era template set and send it through the same native launch path.
    local function chooseReserve(ctx, base, limit, retryAt)
        local bc = ctx.bc
        if not hasFighters(bc) then return end
        local best, bestSlot, bestDistance
        local maxDistance = ((RetaskDistanceConfig and RetaskDistanceConfig.airMaxNm) or 120) * nm
        for _, source in ipairs(bc.zones) do
            local distance = distanceSquared(point(source), point(base))
            if friendly(source) and source.facility == 'airbase' and bc:_zoneSupportsPlaneSpawn(source)
                and distance <= maxDistance * maxDistance and not bc:isRunwayPlaneSpawnBlocked(source.zone) then
                for slot = 1, math.min(12, limit + 1) do
                    local id = reserveName(source, slot)
                    if not bc.directorInstanceByCapabilityId[id] and (retryAt[id] or 0) <= ctx.now then
                        if not best or distance < bestDistance or (distance == bestDistance and source.zone < best.zone) then
                            best, bestSlot, bestDistance = source, slot, distance
                        end
                        break
                    end
                end
            end
        end
        if best then
            local cap = reserve(bc, best, bestSlot)
            if cap then return {capability = cap, view = bc.directorCapabilityFactsById[cap.id].view} end
        end
    end

    local function inventory(ctx)
        local roles, incoming, stations = {}, {}, {}
        local occupied, managed = 0, 0
        local bc = ctx.bc
        for _, gc in pairs(CapRef or {}) do
            if gc.zoneCommander and gc.zoneCommander.battleCommander == bc and patrol(gc) then
                if gc.state == 'inhangar' and not gc._directorOnDemand then
                    roles[#roles + 1] = { view = gc }
                elseif (gc._sortieSide or gc.side) == coalition.side.BLUE
                    and (gc.state == 'preparing' or gc.state == 'takeoff' or gc.state == 'inair') then
                    local target = gc._capAssistRetaskedTargetzone or gc.targetzone
                    local deadline = gc._capAssignment and gc._capAssignment.deadline
                    local departing = gc._capReturnHome or gc._airReturnHome or gc._restoreCapReturnHome
                        or gc._restoreAirReturnHome or (deadline and deadline <= ctx.now + 240)
                    if gc._frontDefensePatrol then
                        managed = managed + 1
                        if not departing then occupied = occupied + 1 end
                    end
                    if not departing and not gc._bluePackageCapOperationId and friendly(bc.indexedZones[target]) then
                        local pos = gc._currentCapHoldingPoint
                        if gc._frontDefensePatrol or not pos
                            or distanceSquared(pos, point(bc.indexedZones[target])) <= (24 * nm)^2 then
                            incoming[target] = true
                        end
                        if pos then stations[#stations + 1] = pos end
                    end
                end
            end
        end
        for _, capability in ipairs(bc.directorCapabilitiesByMission.patrol or {}) do
            if not capability.frontDefenseReserve and not bc.directorInstanceByCapabilityId[capability.id] then
                local facts = bc.directorCapabilityFactsById[capability.id]
                if facts and patrol(facts.view) then
                    roles[#roles + 1] = { view = facts.view, capability = capability }
                end
            end
        end
        return roles, incoming, stations, occupied, managed
    end

    local function eligible(ctx, role, target)
        local gc, bc = role.view, ctx.bc
        local source = gc.zoneCommander
        if not friendly(source) or not point(source) or not gc.template
            or not bc:_directorCandidatePlatformEligible(gc)
            or gc.ShopLaunchOnly or gc._shopLaunchRequested or gc._pendingShopPurchase
            or gc._pendingInAirRestore or gc._directorOperationId or gc._directorSpawnAuthorization
            or gc.Redcondition or gc._dynamicHybridRetired or gc._directorDisposed then return false end
        if not role.capability and (gc.state ~= 'inhangar' or gc.Spawned or gc._retasked
            or gc._frontDefensePatrol or gc._sortieSide) then return false end
        if not gc:_templateSupportsSide(coalition.side.BLUE) then return false end
        if gc.condition or gc.Bluecondition then
            -- Authored callbacks can inspect target and side. Never borrow a conditional route.
            if role.capability then gc = bc:_directorCapabilityCandidateView(role.capability) end
            if gc.targetzone ~= target.zone or gc.side ~= coalition.side.BLUE
                or (gc.condition and gc:condition() == false)
                or (gc.Bluecondition and not gc:Bluecondition()) then return false end
        end
        return not bc:isRunwayPlaneSpawnBlockedForGroup(gc)
    end

    local function choose(ctx, roles, target, retryAt)
        local best, bestCost
        for _, role in ipairs(roles) do
            local gc = role.view
            local key = role.capability and role.capability.id or gc.name
            if (retryAt[key] or 0) <= ctx.now and friendly(gc.zoneCommander) then
                local dist = distanceSquared(point(gc.zoneCommander), point(target))
                local authoredTarget = role.capability and role.capability.targetzone or gc.targetzone
                local exact = authoredTarget == target.zone
                local reach = ((RetaskDistanceConfig and RetaskDistanceConfig.airMaxNm) or 120) * nm
                if (exact or dist <= reach * reach) and eligible(ctx, role, target) then
                    -- Prefer the nearest operational origin. Authored routes win ties.
                    local cost = dist + (exact and 0 or nm * nm)
                    if not best or cost < bestCost or (cost == bestCost and gc.name < best.view.name) then
                        best, bestCost = role, cost
                    end
                end
            end
        end
        return best
    end

    local function dispatch(ctx, role, base)
        local bc, gc = ctx.bc, role.view
        if role.capability then
            local request = { targetZone = base.zone, mission = 'patrol', forceSpawn = true, frontDefensePermit = true }
            if not bc:evaluateDirectorSpawnEligibility(role.capability, request) then return false end
            request._directorEligibilityApproved = true
            gc = bc:resolveDirectorCandidate(gc, request)
            if not gc then return false end
            gc._directorSpawnAuthorization = gc._directorInstanceGeneration
        end
        gc._frontDefensePatrol = true
        gc._capAssistRetaskedThisSortie = true
        local center = point(base)
        gc._currentCapHoldingPoint = { x = center.x, z = center.z or center.y }
        gc._currentCapOrbitDistanceNm = 24
        gc._currentCapBufferNm = 5
        gc:forceSpawnNow(base.zone)
        if gc.state == 'takeoff' or gc.state == 'inair' then return true end
        -- A refused or deferred launch cannot bypass the next population/ownership check.
        gc._directorSpawnAuthorization = nil
        if gc._frontDefensePatrol then gc:_enterHangar(false) end
        if role.capability then bc:requestDirectorInstanceDisposal(gc) end
        return false
    end

    local function recallLostBases(ctx)
        for _, gc in pairs(CapRef or {}) do
            if gc._frontDefensePatrol and gc.zoneCommander.battleCommander == ctx.bc
                and not friendly(ctx.bc.indexedZones[gc.targetzone]) and not gc._capReturnHome
                and not gc._restoreCapReturnHome and not gc._pendingInAirRestore
                and (gc.state == 'takeoff' or gc.state == 'inair') then
                local group = gc:_getDcsGroupCached()
                if group and group:isExist() and group:getSize() > 0 then
                    local controller = group:getController()
                    if controller then
                        controller:setOption(AI.Option.Air.id.ROE, AI.Option.Air.val.ROE.WEAPON_HOLD)
                        gc:_startCapReturnHome('front-defense-base-lost', ctx.now, group)
                    end
                end
            end
        end
    end

    function air.reconcile(ctx)
        if ctx.bc._pendingAirAiPersistence or ctx.bc._persistenceResetPending then return end
        recallLostBases(ctx)
        if ctx.level <= 0 or #ctx.bases == 0 then return end
        local solo = math.min(12, math.max(0, math.floor(tonumber(GlobalSettings.frontDefenseSoloPatrols) or 4)))
        local shared = math.max(0, math.floor(tonumber(GlobalSettings.frontDefenseSharedPatrols) or 2))
        local limit = ctx.level >= 1 and solo or math.min(solo, shared)
        if limit == 0 then return end
        local roles, incoming, stations, occupied, managed = inventory(ctx)
        local bc = ctx.bc
        bc._frontDefenseAirRetryAt = bc._frontDefenseAirRetryAt or {}
        bc._frontDefenseBaseRetryAt = bc._frontDefenseBaseRetryAt or {}
        local retryAt = bc._frontDefenseAirRetryAt
        local attempts = 0
        for _, base in ipairs(ctx.bases) do
            -- One temporary overlap allows a relief flight while an older flight returns.
            if occupied >= limit or managed >= limit + 1 or attempts >= maxLaunchAttempts then break end
            local center = point(base)
            if friendly(base) and center and not incoming[base.zone] and (bc._frontDefenseBaseRetryAt[base.zone] or 0) <= ctx.now then
                local covered = false
                for _, station in ipairs(stations) do
                    if distanceSquared(center, station) <= sharedRadius * sharedRadius then
                        covered = true
                        break
                    end
                end
                while not covered and attempts < maxLaunchAttempts do
                    local role = choose(ctx, roles, base, retryAt) or chooseReserve(ctx, base, limit, retryAt)
                    if not role then break end
                    local key = role.capability and role.capability.id or role.view.name
                    retryAt[key] = ctx.now + 180
                    attempts = attempts + 1
                    if dispatch(ctx, role, base) then
                        occupied, managed = occupied + 1, managed + 1
                        incoming[base.zone] = true
                        bc._frontDefenseBaseRetryAt[base.zone] = ctx.now + 180
                        stations[#stations + 1] = center
                        covered = true
                        env.info('[FrontDefense] patrol dispatched from '..role.view.zoneCommander.zone..' to '..base.zone)
                    end
                end
            end
        end
    end
end
