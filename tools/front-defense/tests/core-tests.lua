-- Run with the Lua 5.1 interpreter from the DCS bin directory.
local file = assert(arg[1], 'supply path to core.lua')
local now, tick, eventHandler, scheduled = 0
local players, zones, neighbors, facts, threats = {}, {}, {}, {}, {}
local airCalls, groundCalls, errors = {}, {}, {}
timer = {
    getTime = function() return now end,
    getAbsTime = function() return now + 36000 end,
    scheduleFunction = function(f, _, at) assert(not tick); tick = f; scheduled = at; return 81 end,
    setFunctionTime = function(id, at) assert(id == 81); scheduled = at end,
}
world = {event = {S_EVENT_BIRTH = 15, S_EVENT_PLAYER_ENTER_UNIT = 20},
    addEventHandler = function(h) eventHandler = h end}
env = {info = function() end, error = function(message) errors[#errors+1] = message end}
coalition = {side = {BLUE=2, RED=1}, getPlayers = function(side) assert(side==2); return players end}
Unit = {Category={AIRPLANE=0, HELICOPTER=1}}
GlobalSettings = {}
isCarrierZoneName = function(name) return name == 'Carrier Group' end
Frontline = {GetZoneInfo=function(name) return facts[name] end}
FootholdFrontDefenseAir = {reconcile=function(c) airCalls[#airCalls+1] = c end}
FootholdFrontDefenseGround = {incoming=function() return threats end,
    reconcile=function(c) groundCalls[#groundCalls+1] = c end}
dofile(file)
dofile(file)
local function evaluate(time)
    now = time
    assert(tick(nil, now) == time+15)
    assert(#airCalls == #groundCalls)
    return airCalls[#airCalls]
end
assert(not evaluate(1)) -- setup delayed
bc = {zones=zones, connectionMap=neighbors, indexedZones={}}
local function base(name, side, dist, enemyDist)
    local z = {zone=name, airbaseName=name, facility='airbase', active=true, side=side}
    zones[#zones+1] = z
    bc.indexedZones[name] = z
    facts[name] = {side=side, distToFrontNm=dist, frontSeg={}, enemyNeighbors={{distanceNm=enemyDist}}}
    return z
end
base('rear', 2, -90, 150)
base('forward', 2, -6, 16).airbaseName = nil -- e.g. Palmahim
base('linked', 2, -48, 95)
base('column', 2, -88, 170)
base('enemy', 1, 1, 10)
base('hidden', 2, 3, 15).isHidden = true
base('suspended', 2, 4, 12).suspended = true
base('outpost', 2, 2, 8).facility = 'none'
base('Carrier Group', 2, 2, 8).facility = 'none'
base('recovering', 2, 2, 8)._idleRestorePending = true
neighbors.linked = {enemy=true}
threats.column = 1
local function unit(id, category)
    return {getID=function() return id end, isExist=function() return true end,
        getPlayerName=function() return 'pilot'..id end, getCoalition=function() return 2 end,
        getDesc=function() return {category=category} end}
end
assert(evaluate(5).level == 0)
local heli = unit(17,1)
players = {heli, heli, unit(21,2)}
eventHandler:onEvent({id=20,initiator=heli})
assert(scheduled == 6)
local c = evaluate(6)
assert(c.level == 1 and #c.bases == 3)
assert(c.bases[1].zone=='column' and c.bases[2].zone=='linked' and c.bases[3].zone=='forward')
players = {heli, unit(18,0)}
assert(evaluate(18).level == 1 and evaluate(77).level == 1 and evaluate(78).level == 0.5)
players[3],players[4] = unit(19,0), unit(20,0)
assert(evaluate(79).level==0.5 and evaluate(140).level==0)
players = {heli}
assert(evaluate(141).level==1)
bc.indexedZones.column.side = 1
c=evaluate(150)
for _,z in ipairs(c.bases) do assert(z.side==2) end
players={}
assert(evaluate(160).level == 0)
local n=#airCalls
GlobalSettings.pvpEnabled = true
evaluate(170)
assert(#airCalls==n)
GlobalSettings.pvpEnabled = false
GlobalSettings.frontDefenseEnabled = false
evaluate(180)
assert(#airCalls==n and #errors==0)
GlobalSettings.frontDefenseEnabled = true
players = {heli}
assert(evaluate(181).level == 1)
GlobalSettings.pvpEnabled = true
evaluate(190)
players = {heli,unit(18,0),unit(19,0),unit(20,0)}
GlobalSettings.pvpEnabled = false
assert(evaluate(200).level == 0)
print('PASS: scheduling, roster, transitions, front selection, lost base, PvP and opt-out')
