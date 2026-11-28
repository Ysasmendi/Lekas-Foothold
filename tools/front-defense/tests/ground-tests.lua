-- Run with DCS bin/luae.exe work/ground-tests.lua [path/to/ground.lua].
dofile(arg[1] or "work/ground.lua")
coalition = {side = {BLUE = 2, RED = 1}}
GlobalSettings = {}
env = {info = function() end}
getUpgradeEntryName = function(entry) return type(entry) == "table" and entry.n or entry end
local logs, live = {}, {}
Group = {getByName = function(name) return live[name] end}
local clock = 1000
local function group(typeName, n)
    local units = {}
    for i = 1, n do
        units[i] = {
            isExist = function() return true end, getLife = function() return 1 end,
            getTypeName = function() return typeName end,
        }
    end
    return {isExist = function() return true end, getSize = function() return n end,
        getUnits = function() return units end}
end
local templates = {
    armor = {{type = "test tank", attrs = {Tanks = true}}, {type = "test tank", attrs = {Tanks = true}}},
    troops = {{type = "test rifleman", attrs = {Infantry = true}}},
    gun = {{type = "test howitzer", attrs = {Artillery = true}}},
    radar = {{type = "test radar", attrs = {EWR = true}}},
}
local function base(name)
    local z = {
        zone = name, side = 2, active = true, built = {[4] = "surviving radar"},
        _regularSupplyReady = 2, _regularSupplyStockSide = 2, jobs = {},
        upgrades = {{n = "armor"}, "troops", "gun", "radar"}, forces = {},
    }
    function z:getFilteredUpgrades() return self.upgrades end
    function z:_getUpgradeTemplateUnitCount(t) return #templates[t], templates[t] end
    function z:_getRegularSupplyLocalRecoveryJobs() return self.jobs end
    function z:_getActiveFsmGroups() return self.forces end
    function z:_updateRegularSupplyStock() end
    function z:_regularSupplyRecoveryBaseSec(_, expedited) return expedited and 0 or 900 end
    function z:_regularSupplyLocalRecoveryCandidates()
        local options = {}
        for i, entry in ipairs(self.upgrades) do
            local reserved = false
            for _, j in pairs(self.jobs) do if j.targetIndex == i then reserved = true end end
            if not self.built[i] and not reserved then
                options[#options + 1] = {action = "upgrade", targetName = getUpgradeEntryName(entry),
                    targetIndex = i, durationSec = 1020}
            end
        end
        return {}, options
    end
    function z:_regularSupplyConstructionDuration(_, _, delay) return delay + 120 end
    function z:_scheduleRegularSupplyLocalRecoveryLabel() end
    function z:updateLabel() end
    return z
end
local function commander(zones)
    local bc = {zones = zones, indexedZones = {}}
    for _, zone in ipairs(zones) do bc.indexedZones[zone.zone] = zone end
    function bc:_startRegularSupplyLocalRecovery(z, now, action, target)
        assert(z.side == 2 and z.active and not z.suspended and not z.isHidden)
        assert(z._regularSupplyReady > (z._regularSupplyPendingStock or 0))
        local slot = not z.jobs[1] and 1 or 2
        assert(not z.jobs[slot])
        z._regularSupplyReady = z._regularSupplyReady - 1
        z.jobs[slot] = {action = action, targetName = target.targetName, targetIndex = target.targetIndex,
            side = 2, usesStoredSupply = true, startedAt = now, completeAt = now + 1020,
            recoveryBaseSec = 900, durationSec = 1020}
        logs[#logs + 1] = z.zone
        return true
    end
    return bc
end
local function run(zones, level, threats)
    FootholdFrontDefenseGround.reconcile({bc = commander(zones), level = level, now = clock,
        bases = zones, groundThreats = threats or {}})
end
local z = base("first")
run({z}, 1)
assert(z.jobs[1].targetName == "armor" and z.jobs[1].completeAt == clock + 120)
assert(z._regularSupplyReady == 1)
run({z}, 1)
clock = clock + 100
run({z}, 1)
assert(z.jobs[2] == nil, "a fully funded pending garrison already covers demand")
run({z}, 1, {first = 1})
assert(z.jobs[2].targetName == "troops" and z._regularSupplyReady == 0)
local blocked = base("reserved")
blocked._regularSupplyPendingStock = 2
run({blocked}, 1)
assert(not next(blocked.jobs))
local healthy = base("covered")
healthy.built[1] = "blue tanks"
live["blue tanks"] = group("test tank", 2)
run({healthy}, 1)
assert(not next(healthy.jobs))
local partial = base("intermediate")
run({partial}, 0.5)
assert(partial.jobs[1].recoveryBaseSec == 450)
local free = base("spectators")
run({free}, 0)
assert(not next(free.jobs))
GlobalSettings.pvpEnabled = true
run({free}, 1)
assert(not next(free.jobs))
GlobalSettings.pvpEnabled = false
for _, change in ipairs({
    function(b) b.side = 1 end, function(b) b.active = false end,
    function(b) b.suspended = true end, function(b) b.isHidden = true end,
    function(b) b._regularSupplyLocalRecoveryRestoreJobs = {[1] = {}} end,
    function(b) b.built = {} end, function(b) b.upgrades = {"gun", "radar"} end,
}) do
    local skipped = base("skipped")
    change(skipped)
    run({skipped}, 1)
    assert(not next(skipped.jobs))
end
local targets = {base("north"), base("centre"), base("south")}
local recordCount = #logs
run(targets, 1)
assert(#logs == recordCount + 2)
clock = clock + 1
run(targets, 1)
assert(targets[3].jobs[1])
local red = base("origin")
red.side = 1
local function column(role, state, side, typ, mission, n)
    return {MissionType = role, state = state, side = side, type = typ, mission = mission,
        targetzone = "north", _getDcsGroupCached = function() return group("x", n) end}
end
red.forces = {
    column(nil, "enroute", 1, "surface", "attack", 3),
    column(nil, "atdestination", 1, "surface", "attack", 2),
    column("BATTLESHIP", "enroute", 1, "surface", "attack", 1),
    column(nil, "enroute", 2, "surface", "attack", 1),
    column(nil, "preparing", 1, "surface", "attack", 1),
    column(nil, "enroute", 1, "surface", "supply", 1),
    column(nil, "enroute", 1, "air", "attack", 1),
    column(nil, "enroute", 1, "surface", "attack", 0),
}
assert(FootholdFrontDefenseGround.incoming(commander({red, targets[1]})).north == 2)
print("PASS: garrison assignment, scope, reservations, limits, recovery, threats and idempotence")

-- Optional integration pass with the actual Foothold Lua for stock, candidates,
-- time, completion and rollback. Stub the game world and final physical spawn.
if arg[2] then
    local file = assert(io.open(arg[2], "rb"))
    local code = file:read("*a"):gsub("\r\n", "\n")
    file:close()
    local function upstream(owner, name)
        local start = assert(code:find("function " .. owner .. ":" .. name .. "(", 1, true), name)
        local _, finish = assert(code:find("\n\tend\n", start, true))
        local constants = "local REGULAR_SUPPLY_LOCAL_RECOVERY_MAX_JOBS = 2\n"
            .. "local UPGRADE_TEMPLATE_UNIT_CACHE_VERSION = 1\n"
            .. "local function NormalizeSpawnTemplateName(s) return s end\n"
        assert(loadstring(constants .. code:sub(start, finish)))()
    end
    ZoneCommander, BattleCommander = {}, {}
    for _, method in ipairs({"_regularSupplyLocalRecoveryCandidates", "_regularSupplyRecoveryBaseSec",
        "_assignRegularSupplyLocalRecoveryTarget", "_regularSupplyConstructionDuration", "_regularSupplyRepairDuration"}) do
        upstream("ZoneCommander", method)
    end
    for _, method in ipairs({"_startRegularSupplyLocalRecovery", "_refreshRegularSupplyLocalRecoveryDuration",
        "_finishRegularSupplyLocalRecovery"}) do
        upstream("BattleCommander", method)
    end
    local function nativeTest(isRepair, reserve)
        local zone = base(isRepair and "modern" or "Normandy")
        local bc = commander({zone})
        for method, implementation in pairs(ZoneCommander) do zone[method] = implementation end
        for method, implementation in pairs(BattleCommander) do bc[method] = implementation end
        zone._upgradeTemplateUnitCacheReadyVersion = 1
        zone._upgradeDisplaySlots = {byIndex = {}}
        local expectedSlot = reserve and 2 or 1
        function zone:_setUpgradeDisplaySlots() end
        function zone:_resolveBuiltTemplateName(index) return getUpgradeEntryName(self:getFilteredUpgrades()[index]) end
        function zone:_builtTemplateMatches(index, a, b)
            return a == b or (a == self.built[index] and b == self:_resolveBuiltTemplateName(index))
        end
        function zone:_regularSupplyCurrentRepairFacts(index)
            if isRepair and index == 1 then
                return {missing = 1, missingSensors = 0, fullyDestroyed = false, liveCount = 1}
            end
            return {missing = 0, missingSensors = 0, liveCount = 1}
        end
        function zone:upgrade(_, targetName, index)
            local slot = index or 1
            assert(self.side == 2)
            assert(slot == expectedSlot and (not isRepair or targetName == "existing armor"))
            self.built[slot] = "delivered"
            return true
        end
        _zoneIntelIsActive = function() return false end
        local peer
        if reserve then
            env.mission = {theatre = reserve}
            local template = reserve == "Normandy" and "UK-INF-MK1" or "blueInfantry"
            ResolveTemplateSide = function(name) assert(name == template); return 2 end
            templates[template] = {{type = "test rifleman", attrs = {Infantry = true}},
                {type = "test rifleman", attrs = {Infantry = true}}}
            zone.upgrades = {blue = {"radar"}, red = {"gun"}}
            zone.level, zone.upgradesUsedBlue = 5, 2
            zone.built = {[1] = "surviving radar"}
            zone.extraUpgrade = {}
            peer = {upgrades = zone.upgrades, extraUpgrade = zone.extraUpgrade}
            function zone:getFilteredUpgrades() return self.upgrades.blue end
            function zone:_markRegularSupplyEfficiencyDirty() end
            function zone:_refreshSupplyMenuCache() return false end
        elseif isRepair then
            zone.built[1] = "existing armor"
            live["existing armor"] = group("test tank", 1)
        else
            templates["UK-ARMOR"] = templates.armor
            zone.upgrades[1] = {n = "UK-ARMOR"}
        end
        FootholdFrontDefenseGround.reconcile({bc = bc, level = 1, bases = {zone},
            now = clock, groundThreats = {[zone.zone] = 1}})
        local job = assert(zone.jobs[1])
        assert(job.targetIndex == expectedSlot and job.action == (isRepair and "repair" or "upgrade"))
        assert(zone._regularSupplyReady == 1 and job.durationSec == (isRepair and 60 or 120))
        assert(not bc:_finishRegularSupplyLocalRecovery(zone, clock, 1))
        assert(bc:_finishRegularSupplyLocalRecovery(zone, clock + job.durationSec, 1))
        assert(zone.built[expectedSlot] == "delivered" and not next(zone.jobs) and zone._regularSupplyReady == 1)
        if reserve then
            assert(#peer.upgrades.blue == 1 and #peer.extraUpgrade == 0)
            assert(#zone.upgrades.blue == 2 and zone.upgrades.blue[1] == "radar")
            assert(zone.upgrades.red == peer.upgrades.red and #zone.extraUpgrade == 1)
            assert(zone.extraUpgrade[1].side == 2 and zone.extraUpgrade[1].name == zone.upgrades.blue[2])
            assert(zone.upgradesUsedBlue == 2 and zone.level == 6)
            clock = clock + 150
            FootholdFrontDefenseGround.reconcile({bc = bc, level = 1, bases = {zone},
                now = clock, groundThreats = {}})
            assert(#zone.extraUpgrade == 1 and zone.level == 6)
        end
    end
    nativeTest(false)
    nativeTest(true)
    nativeTest(false, "Kola")
    nativeTest(false, "Normandy")
    print("PASS: upstream stock, target selection, job timing and exact completion for new WWII slot and damaged armor")
    print("PASS: BLUE supply-funded infantry reserve, shared tables, paid slot count, repeat scans and both eras")
end
