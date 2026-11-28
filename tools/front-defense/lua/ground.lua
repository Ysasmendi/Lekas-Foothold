-- Local garrison support. Foothold owns the groups, supply stock and persisted jobs.
FootholdFrontDefenseGround = {}
do
    local nextCheck = setmetatable({}, { __mode = "k" })

    function FootholdFrontDefenseGround.incoming(commander)
        local threats = {}
        for _, origin in ipairs(commander.zones) do
            for _, gc in ipairs(origin:_getActiveFsmGroups() or {}) do
                local target = commander.indexedZones[gc.targetzone]
                if target and target.side == coalition.side.BLUE and target.active
                    and (gc._sortieSide or gc.side) == coalition.side.RED
                    and gc.mission == "attack" and gc.type == "surface" and gc.MissionType ~= "BATTLESHIP"
                    and (gc.state == "enroute" or gc.state == "atdestination")
                    and not gc._artilleryReturnHome and not gc._dynamicHybridRetired then
                    local group = gc:_getDcsGroupCached()
                    if group and group:isExist() and group:getSize() > 0 then
                        threats[target.zone] = (threats[target.zone] or 0) + 1
                    end
                end
            end
        end
        return threats
    end

    local function defenderWeight(attrs)
        if attrs.AAA or attrs.EWR or attrs.MANPADS or attrs["Air Defence"] then return 0 end
        if attrs.Tanks or attrs.IFV then return 2 end
        if attrs.APC or attrs.Infantry or attrs["ATGM vehicles"] then return 1 end
        return 0
    end

    -- Classify the theatre's authored slots from DCS unit descriptors, including WWII.
    local function garrison(zone, upgrades)
        local slots, ready = {}, 0
        for index, entry in pairs(upgrades) do
            local template = getUpgradeEntryName(entry)
            local _, units = zone:_getUpgradeTemplateUnitCount(template)
            if units and not units.samFamily then
                local weights, total, artillery = {}, 0, false
                for _, record in ipairs(units) do
                    local attrs = record.attrs
                    if attrs.Artillery or attrs.Ships then artillery = true end
                    local weight = defenderWeight(attrs)
                    weights[record.type] = weight
                    total = total + weight
                end
                if not artillery and total > 0 then
                    local live = 0
                    local name = zone.built[index]
                    local group = name and Group.getByName(name)
                    if group and group:isExist() then
                        for _, unit in ipairs(group:getUnits() or {}) do
                            if unit:isExist() and unit:getLife() >= 1 then
                                live = live + (weights[unit:getTypeName()] or 0)
                            end
                        end
                    end
                    ready = ready + live
                    slots[index] = math.max(0, total - live)
                end
            end
        end
        return slots, ready
    end

    -- Use the campaign's per-unit repair time. Only the base's administrative delay
    -- is reduced. The native completion, ownership checks and stock refund still apply.
    local function prioritize(zone, job, level)
        if job.side ~= coalition.side.BLUE or not job.usesStoredSupply
            or not job.startedAt or not job.completeAt then return false end
        local normalBase = zone:_regularSupplyRecoveryBaseSec(job.side, false)
        local base = math.floor(normalBase * (1 - level))
        if (job.recoveryBaseSec or normalBase) <= base then return false end
        local duration
        if job.action == "repair" or job.action == "rebuild" then
            local facts = zone:_regularSupplyCurrentRepairFacts(job.targetIndex, job.targetName)
            if facts then
                duration = zone:_regularSupplyRepairDuration(job.targetName, facts, job.side, base)
            end
        elseif job.action == "upgrade" then
            duration = zone:_regularSupplyConstructionDuration(job.targetName, job.side, base)
        end
        if not duration or job.startedAt + duration >= job.completeAt then return false end
        job.recoveryBaseSec = base
        job.durationSec = duration
        job.completeAt = job.startedAt + duration
        return true
    end

    local function copyEntries(source)
        local result = {}
        for key, value in pairs(source or {}) do result[key] = value end
        return result
    end

    local function reserveInfantry(zone)
        local blue = zone.upgrades and zone.upgrades.blue
        if not blue then return nil end
        -- Both names designate reusable BLUE garrison templates in the shipped missions.
        local name = env.mission.theatre == "Normandy" and "UK-INF-MK1" or "blueInfantry"
        if ResolveTemplateSide(name) ~= coalition.side.BLUE then return nil end
        local _, units = zone:_getUpgradeTemplateUnitCount(name)
        if not units then return nil end
        local hasInfantry = false
        for _, unit in ipairs(units) do
            if unit.attrs.Artillery or unit.attrs.Ships then return nil end
            if unit.attrs.Infantry and defenderWeight(unit.attrs) > 0 then hasInfantry = true end
        end
        if not hasInfantry then return nil end
        local index = #blue + 1
        if zone.built[index] then return nil end
        for i, entry in pairs(blue) do
            if (type(i) == "number" and i >= index) or getUpgradeEntryName(entry) == name then return nil end
        end
        -- Foothold persists extraUpgrade as an ordered tail. Copy before appending
        -- because two zones can share an authored table. Existing indices and the
        -- paid shop allowance are independent of this supply-funded garrison.
        local profile = copyEntries(zone.upgrades)
        profile.blue = copyEntries(blue)
        profile.blue[index] = name
        local extras = copyEntries(zone.extraUpgrade)
        extras[#extras + 1] = {side = coalition.side.BLUE, name = name}
        local target = {action = "upgrade", targetIndex = index, targetName = name,
            displayKey = units.displayKey}
        return target, profile, extras
    end

    local function reinforce(ctx, zone, threats)
        local upgrades = zone:getFilteredUpgrades() or {}
        local deficits, ready = garrison(zone, upgrades)
        -- A lone crew gets a small standing garrison. Extra columns increase demand.
        local demand = ctx.level * (4 + 4 * math.min(threats, 3))
        if ready >= demand then return false end
        local jobs = zone:_getRegularSupplyLocalRecoveryJobs()
        for slot = 1, 2 do
            local job = jobs[slot]
            local restoring = job and job.side == zone.side and deficits[job.targetIndex] or 0
            if restoring > 0 then
                if prioritize(zone, job, ctx.level) then
                    zone:_scheduleRegularSupplyLocalRecoveryLabel()
                    zone:updateLabel(zone.side)
                    return true
                end
                ready = ready + restoring
            end
        end
        if ready >= demand or (jobs[1] and jobs[2]) then return false end
        zone:_updateRegularSupplyStock(ctx.now)
        if zone._regularSupplyStockSide ~= zone.side
            or (zone._regularSupplyReady or 0) - (zone._regularSupplyPendingStock or 0) < 1 then
            return false
        end
        local repairs, rebuilds = zone:_regularSupplyLocalRecoveryCandidates(upgrades)
        local best, bestRate = nil, 0
        for _, list in ipairs({repairs, rebuilds}) do
            for _, candidate in ipairs(list) do
                local rate = (deficits[candidate.targetIndex] or 0) / math.max(1, candidate.durationSec or 1)
                if rate > bestRate then best, bestRate = candidate, rate end
            end
        end
        local reserveProfile, reserveExtras
        if not best and not next(deficits) then
            best, reserveProfile, reserveExtras = reserveInfantry(zone)
        end
        if not best or not ctx.bc:_startRegularSupplyLocalRecovery(zone, ctx.now, best.action, best) then
            return false
        end
        if reserveProfile then
            zone.upgrades, zone.extraUpgrade = reserveProfile, reserveExtras
            zone.level = (zone.level or 0) + 1
            zone:_markRegularSupplyEfficiencyDirty(true)
            if zone:_refreshSupplyMenuCache() then
                ctx.bc:requestDelayedSupplyMenuRefresh()
            end
        end
        for _, job in pairs(jobs) do
            if job.targetIndex == best.targetIndex then prioritize(zone, job, ctx.level); break end
        end
        zone:_scheduleRegularSupplyLocalRecoveryLabel()
        zone:updateLabel(zone.side)
        return true
    end

    function FootholdFrontDefenseGround.reconcile(ctx)
        if ctx.level <= 0 or GlobalSettings.pvpEnabled or ctx.bc._pendingSurfaceAiPersistence then return end
        local pressure = ctx.groundThreats or FootholdFrontDefenseGround.incoming(ctx.bc)
        local budget = ctx.level == 1 and 2 or 1
        for _, zone in ipairs(ctx.bases) do
            local threats = pressure[zone.zone] or 0
            local checked = nextCheck[zone]
            if zone.side == coalition.side.BLUE and zone.active and not zone.isHidden
                and not zone.suspended and not zone._idleRestorePending and next(zone.built or {})
                and not zone._regularSupplyLocalRecoveryRestoreJobs and not zone._regularSupplyLocalRecoveryRestore
                and (not checked or ctx.now >= checked.at or threats > checked.threats or ctx.level > checked.level) then
                local changed = reinforce(ctx, zone, threats)
                nextCheck[zone] = { at = ctx.now + (changed and 90 / ctx.level or 45),
                    threats = threats, level = ctx.level }
                if changed then
                    env.info("[FrontDefense] garrison recovery prioritized at " .. zone.zone)
                    budget = budget - 1
                    if budget == 0 then break end
                end
            end
        end
    end
end
