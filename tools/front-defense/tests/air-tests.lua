-- DCS 5.1 interpreter, mocked scheduler input and native commander boundary.
dofile(arg[1] or "work/air.lua")
coalition = {side = {BLUE = 2, RED = 1}}
Unit = {Category = {AIRPLANE = 0}}
AI = {Option = {Air = {id = {ROE = 1}, val = {ROE = {WEAPON_HOLD = 4}}}}}
env = {info = function() end}
DirectorCapability = {new = function(_, obj) obj.id, obj.type = obj.name, 'air'; return obj end}
GlobalSettings = {}
local active, calls, checked, held, returns, bc, ctx
local function zone(name, x)
    local z = {zone = name, _cz = {point = {x = x, y = 0, z = 0}}, side = 2,
        active = true, facility = 'airbase', battleCommander = bc}
    bc.indexedZones[name] = z
    bc.zones[#bc.zones + 1] = z
    return z
end
local function fighter(name, origin, target)
    local gc = {name = name, zoneCommander = origin, mission = 'patrol', MissionType = 'CAP',
        template = 'CapPlaneTemplate', unitCategory = 0, type = 'air', targetzone = target.zone,
        state = 'inhangar', side = 2}
    function gc:_templateSupportsSide(side) return side == 2 end
    function gc:forceSpawnNow(dest)
        assert(self._frontDefensePatrol and self.mission == 'patrol' and bc.indexedZones[dest].side == 2)
        self._baseTargetzone = self._baseTargetzone or self.targetzone
        self.targetzone = dest
        calls[#calls + 1] = self
        if self.refuse then self.state = 'preparing'; return end
        self.state = 'takeoff'
    end
    function gc:_enterHangar()
        self.state, self._frontDefensePatrol, self.targetzone = 'inhangar', nil, self._baseTargetzone
    end
    function gc:_getDcsGroupCached()
        return {isExist = function() return true end, getSize = function() return 2 end,
            getController = function() return {setOption = function(_, id, value)
                assert(id == 1 and value == 4); held = held + 1 end} end}
    end
    function gc:_startCapReturnHome()
        assert(held > 0)
        self._capReturnHome = true
        returns = returns + 1
    end
    return gc
end
local function reset()
    calls, active, checked, held, returns = {}, {}, 0, 0, 0
    CapRef, CapPlaneTemplate = active, nil
    bc = {zones = {}, indexedZones = {}, directorCapabilitiesByMission = {patrol = {}},
        directorInstanceByCapabilityId = {}, directorCapabilitiesById = {}, directorCapabilityFactsById = {}}
    function bc:_zoneSupportsPlaneSpawn(s) return s.facility == 'airbase' end
    function bc:_directorCandidatePlatformEligible(v) return self:_zoneSupportsPlaneSpawn(v.zoneCommander) end
    function bc:isRunwayPlaneSpawnBlocked(name) return self.indexedZones[name].blocked end
    function bc:isRunwayPlaneSpawnBlockedForGroup(v) return self:isRunwayPlaneSpawnBlocked(v.zoneCommander.zone) end
    function bc:registerDirectorCapability(origin, cap)
        cap.zoneCommander = origin
        self.directorCapabilitiesById[cap.id] = cap
        local view = fighter(cap.name, origin, self.indexedZones[cap.targetzone])
        view._directorPassiveCapability = cap
        self.directorCapabilityFactsById[cap.id] = {view = view}
        table.insert(self.directorCapabilitiesByMission.patrol, cap)
    end
    function bc:evaluateDirectorSpawnEligibility(cap, request)
        assert(request.mission == 'patrol' and request.frontDefensePermit and request.forceSpawn)
        checked = checked + 1
        return true
    end
    function bc:resolveDirectorCandidate(view, request)
        assert(request._directorEligibilityApproved)
        local gc = fighter(view.name, view.zoneCommander, self.indexedZones[view.targetzone])
        gc._directorInstanceGeneration, gc._directorOnDemand = 11, true
        self.directorInstanceByCapabilityId[view._directorPassiveCapability.id] = gc
        active[gc.name] = gc
        return gc
    end
    ctx = {bc = bc, level = 1, now = 1000, bases = {}}
end
local function tick() FootholdFrontDefenseAir.reconcile(ctx) end
reset()
local a,b,c = zone('A', 0), zone('B', 5000), zone('C', 90000)
ctx.bases = {a,b,c}
active.a,active.b,active.c = fighter('a',a,a), fighter('b',b,b), fighter('c',c,c)
tick()
assert(#calls == 2 and calls[1] == active.a and calls[2] == active.c)
tick()
assert(#calls == 2)
ctx.level = 0; ctx.bases = {}; a.side = 1
tick(); tick()
assert(returns == 1 and held == 1)

reset()
a,b = zone('A',0), zone('B',80000)
ctx.bases = {a}
local existing = fighter('natural',b,a)
existing.state, existing._currentCapHoldingPoint = 'inair', {x=0,z=0}
active.natural, active.spare = existing, fighter('spare',b,b)
tick(); assert(#calls == 0)
existing._currentCapHoldingPoint = {x=200000,z=0}
tick(); assert(#calls == 1 and calls[1] == active.spare)
local search = {id='EngageTargets',params={targetTypes={'Planes'}}}
assert(FootholdFrontDefenseAir.searchTask(existing,search) == search)
local restricted = FootholdFrontDefenseAir.searchTask(active.spare,search)
assert(restricted.id == 'EngageTargetsInZone' and restricted.params.point.x == a._cz.point.x)
assert(restricted.params.zoneRadius > 0 and restricted.params.targetTypes[1] == 'Planes')

reset()
a,b = zone('A',0), zone('B',80000)
ctx.bases = {a}; active.blue = fighter('fallback',b,b)
active.blue.refuse = true
tick(); tick()
assert(#calls == 1 and active.blue.state == 'inhangar' and active.blue.targetzone == 'B')
active.blue.refuse = false; ctx.now = ctx.now + 181; tick(); assert(#calls == 2)
active.blue.state = 'inair'
active.blue._capAssignment = {deadline = ctx.now + 750}
active.relief = fighter('relief',b,b); GlobalSettings.frontDefenseSoloPatrols = 1
ctx.now = ctx.now + 220; tick(); assert(#calls == 2)
ctx.now = ctx.now + 400; tick(); assert(#calls == 3 and calls[3] == active.relief)
tick(); assert(#calls == 3)
GlobalSettings.frontDefenseSoloPatrols = nil

reset()
a,b = zone('A',0), zone('B',80000)
a.facility = 'farp'; ctx.bases = {a}
bc:registerDirectorCapability(b, DirectorCapability:new({name='authored',targetzone=a.zone}))
tick(); assert(#calls == 1 and checked == 1 and calls[1]._directorSpawnAuthorization == 11)
reset()
a,b = zone('A',0), zone('B',80000)
ctx.bases = {a}; a.facility='farp'; b.blocked=true
bc._frontDefenseTemplateProbe = {_templateSupportsSide=function() return true end}
tick(); assert(#calls == 0)
b.blocked=false; tick(); assert(#calls == 1 and calls[1].name == 'FrontDefenseCAP-1-B')
local saved = {originZone='B',frontDefensePatrol=true}
assert(FootholdFrontDefenseAir.restoreReserve(bc,saved,calls[1].name) == bc.directorCapabilitiesById[calls[1].name])
assert(not FootholdFrontDefenseAir.restoreReserve(bc,saved,'FrontDefenseCAP-123-B'))
assert(not FootholdFrontDefenseAir.restoreReserve(bc,saved,'FrontDefenseCAP-1-A'))
reset()
a,b = zone('A',0),zone('B',80000)
ctx.bases={a}
active.red = fighter('red',b,b); b.side=1
active.attack = fighter('attack',a,a); active.attack.mission='attack'
active.shop = fighter('shop',a,a); active.shop.ShopLaunchOnly=true
active.restore = fighter('restore',a,a); active.restore._pendingInAirRestore = {}
tick(); assert(#calls == 0)
print('CAP tests passed: native, reserve, WWII path, grouping, coverage, return, relief, dedup, retry and eligibility')
