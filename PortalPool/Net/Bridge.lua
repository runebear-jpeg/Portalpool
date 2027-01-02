-- PortalPool -- Net/Bridge.lua
-- The Wuber-network bridge (SPEC 7.9-7.15): an adapter that lets PortalPool
-- trade SUMMONS with the still-running Wuber network (the wire spoken by
-- Wuber 4.2.0 and Wyft 1.0.x, protocol 1, prefix WUBER), implemented fresh
-- from the documented wire format in BRIDGE.md. No foreign code is copied
-- and no foreign behavior is imported beyond the wire itself.
--
-- Cuttable by construction (SPEC 7.10): this module owns its event frame,
-- its outbox, its PortalPoolDB sub-table, and its slash command. Nothing
-- else in the addon references PP.Bridge; deleting this file and its two
-- .toc lines leaves the native protocol, ranking, and UI untouched.
--
-- Posture (SPEC 7.14): everything on this wire is hostile until parsed.
-- Fields are strictly validated; malformed traffic is dropped and counted
-- in PP.Bridge.Diagnostics, never acted on and never errored on. VIG
-- proofs (kind VG) and claim flags are dropped unread; version strings in
-- payload fields are never stored and never acted on (SPEC 7.7's
-- corroboration rule is native-only); founder/seed/directory traffic has
-- no code path here -- gossip (kind K) yields names to ask, never offers,
-- and this module ships no list of names to contact (SPEC 7.3).
--
-- Fares cross exactly as advertised in both directions, including 0
-- (SPEC 7.12). There is no fare floor on this side of the bridge, and the
-- foreign receiver-side floor is not applied to intake either.
--
-- Player protection (SPEC 7.13, 5.3, 5.6, 8.4): no auto-accept (an
-- incoming request waits for the player's Accept), no auto-invite, no
-- auto-trade. The one automatic answer is the wire's own documented
-- courtesy: a request left unanswered for 30 seconds is declined with
-- N busy, exactly as foreign drivers do (BRIDGE.md section 5).

local _, PP = ...

PP.Bridge = {}

PP.Bridge.PREFIX = "WUBER" -- the foreign network's addon-message prefix
PP.Bridge.PROTO = 1        -- the pinned wire protocol (SPEC 7.15)

PP.Bridge.Diagnostics = {
  malformed = 0, -- framing or field validation failed
  dropped = 0,   -- well-formed but not usable here (route, proto, stale)
  unmapped = 0,  -- adverts whose place name PortalPool cannot map
  ignored = 0,   -- parse-and-ignore kinds and claims, dropped by design
  lastDrop = nil,
}

PP.Bridge.rides = {}    -- bookings where I am the rider, keyed by ride id
PP.Bridge.incoming = {} -- bookings where I am the driver, keyed by ride id
PP.Bridge.lastTrip = nil  -- my most recent completed bridge trip entry
PP.Bridge.lastRide = nil  -- { id, driver, entry } for rating (SPEC 7.13)

-- ---------------------------------------------------------------------------
-- Constants from the wire dossier (BRIDGE.md)
-- ---------------------------------------------------------------------------

local ORDER_EPOCH = 1793491200 -- 2026-11-01 00:00 UTC (BRIDGE.md 4.1)
local MAX_FRAME = 255          -- hard wire cap on message length (2)
local MAX_NUMBER = 999999999   -- decode clamp for numeric fields (2)
local ADVERT_STALE = 150       -- a driver row goes stale after 150 s (4.1)
local DRIVER_KEEP = 660        -- whisper-learned rows are kept ~660 s (4.1)
local REQUEST_RESEND = 8       -- resend an unanswered R once, at 8 s (5)
local REQUEST_TIMEOUT = 40     -- an unanswered request dies at 40 s (5)
local QUEUE_SILENCE = 150      -- rider gives up after 150 s of silence (5)
local ANSWER_WINDOW = 30       -- driver-side auto-decline at 30 s (5)
local MAX_INCOMING = 20        -- open requests a driver holds (4.5, kind N)
local Q_ANSWER_GAP = 15        -- at most one channel question answered / 15 s (1.6)
local BUCKET_CAPACITY = 4      -- outbox burst (1.6)
local BUCKET_REFILL = 1        -- outbox refill, tokens per second (1.6)
local MAX_QUEUE = 40           -- outbox depth cap (1.6)
local CHANNEL_BUDGET = 6       -- channel messages per rolling minute (1.6)
local JOIN_GAP = 4             -- seconds between channel joins (1.2)
local WALK_CAP = 400           -- the walk has at most 400 places (1.2)

local WALK_WORDS = {
  "Ride", "Lift", "Road", "Trip", "Fare", "Route",
  "Wheel", "Lane", "Mile", "Path", "Hop", "Way",
}

local DECLINE_REASONS = {
  busy = true, full = true, closed = true, blocked = true, price = true,
  helper = true, crew = true, hold = true, group = true, invite = true,
}

-- Stage words and their forward order (4.5). "waiting" is an alias for
-- "portal"; "failed" is a reset to "invited", not a step. "gift" and
-- "crew" are extension stages that carry no progression.
local STAGE_ORDER = {
  invited = 1, summoning = 2, portal = 3, arrived = 4, paid = 5, done = 6,
}

-- Kinds that exist on the wire but mean nothing to a summon bridge
-- (4.6): bounty, the BALLER notice, crew calls, the food side-feature,
-- flight prices, ScrollHop, the Rings system, a legacy note. Parsed at
-- the kind level only, then dropped.
local IGNORE_KINDS = {
  W = true, U = true, H = true, E = true, O = true,
  F = true, J = true, M = true, Z = true, I = true, B = true,
}

-- Shared state declared up front: the settings switch (next section)
-- must be able to empty the outbox and leave the walk before those
-- sections' own code runs.
local queue = {}  -- the outbox (see the outbox section)
local joined = {} -- channel names this client has joined (see the walk)
local LeaveChan   -- function, defined with the walk helpers below

-- ---------------------------------------------------------------------------
-- Destination mapping (BRIDGE.md 3 and 10.4)
--
-- The foreign wire names destinations by place (a town or named spot);
-- PortalPool names summon destinations by zone ("zone:<name>"). This
-- table is built from PortalPool's own destination data: the six capitals
-- come straight out of PP.Places, and each listed town maps to the
-- PortalPool zone it stands in. An advert naming a place that is not in
-- this table cannot be translated: it is dropped and counted, never
-- guessed.
-- ---------------------------------------------------------------------------

local PLACE_TO_DEST = {}
for _, place in ipairs(PP.Places) do
  PLACE_TO_DEST[place.name] = "zone:" .. place.zone
end
local PLACE_ZONES = {
  { "Ratchet", "The Barrens" }, { "Crossroads", "The Barrens" },
  { "Camp Taurajo", "The Barrens" },
  { "Booty Bay", "Stranglethorn Vale" },
  { "Grom'gol Base Camp", "Stranglethorn Vale" },
  { "Gadgetzan", "Tanaris" }, { "Everlook", "Winterspring" },
  { "Marshal's Refuge", "Un'Goro Crater" }, { "Cenarion Hold", "Silithus" },
  { "Light's Hope Chapel", "Eastern Plaguelands" },
  { "Thorium Point", "Searing Gorge" },
  { "Theramore Isle", "Dustwallow Marsh" }, { "Auberdine", "Darkshore" },
  { "Astranaar", "Ashenvale" }, { "Splintertree Post", "Ashenvale" },
  { "Zoram'gar Outpost", "Ashenvale" },
  { "Menethil Harbor", "Wetlands" }, { "Refuge Pointe", "Arathi Highlands" },
  { "Hammerfall", "Arathi Highlands" }, { "Kargath", "Badlands" },
  { "Tarren Mill", "Hillsbrad Foothills" },
  { "Southshore", "Hillsbrad Foothills" },
  { "Feathermoon Stronghold", "Feralas" }, { "Nijel's Point", "Desolace" },
  { "Shadowprey Village", "Desolace" },
  { "Sun Rock Retreat", "Stonetalon Mountains" },
  { "Stonetalon Peak", "Stonetalon Mountains" },
  { "Freewind Post", "Thousand Needles" },
}
for _, pair in ipairs(PLACE_ZONES) do
  local dest = "zone:" .. pair[2]
  if PP.Places.IsValidDestination(PP.SERVICE.SUMMON, dest) then
    PLACE_TO_DEST[pair[1]] = dest
  end
end

-- Reverse: my zone destination -> the place name to advertise. Capitals
-- advertise under their own name; other zones use their best-known
-- summon spot; a zone with neither advertises under its zone name, the
-- documented substitution senders make for places older clients do not
-- know (BRIDGE.md 3).
local DEST_TO_PLACE = {}
for _, place in ipairs(PP.Places) do
  DEST_TO_PLACE["zone:" .. place.zone] = place.name
end
local CANONICAL_PLACE = {
  ["zone:The Barrens"] = "Ratchet",
  ["zone:Stranglethorn Vale"] = "Booty Bay",
  ["zone:Tanaris"] = "Gadgetzan",
  ["zone:Winterspring"] = "Everlook",
  ["zone:Un'Goro Crater"] = "Marshal's Refuge",
  ["zone:Silithus"] = "Cenarion Hold",
  ["zone:Eastern Plaguelands"] = "Light's Hope Chapel",
  ["zone:Searing Gorge"] = "Thorium Point",
  ["zone:Dustwallow Marsh"] = "Theramore Isle",
  ["zone:Darkshore"] = "Auberdine",
  ["zone:Ashenvale"] = "Astranaar",
  ["zone:Wetlands"] = "Menethil Harbor",
  ["zone:Arathi Highlands"] = "Refuge Pointe",
  ["zone:Badlands"] = "Kargath",
  ["zone:Hillsbrad Foothills"] = "Tarren Mill",
  ["zone:Feralas"] = "Feathermoon Stronghold",
  ["zone:Desolace"] = "Nijel's Point",
  ["zone:Stonetalon Mountains"] = "Sun Rock Retreat",
  ["zone:Thousand Needles"] = "Freewind Post",
}
for dest, placeName in pairs(CANONICAL_PLACE) do
  DEST_TO_PLACE[dest] = placeName
end

local function PlaceForDest(dest)
  local placeName = DEST_TO_PLACE[dest]
  if placeName then
    return placeName
  end
  if type(dest) == "string" and string.sub(dest, 1, 5) == "zone:" then
    return string.sub(dest, 6)
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Settings: one boolean in PortalPoolDB (SPEC 7.15), owned by this module
-- so the module stays cuttable. On by default. PortalPoolDB.bridge also
-- holds the persisted advert order number (BRIDGE.md 4.1).
-- ---------------------------------------------------------------------------

local function BridgeDB()
  if not PP.DB then
    return nil
  end
  if type(PP.DB.bridge) ~= "table" then
    PP.DB.bridge = { enabled = true, order = 0 }
  end
  if PP.DB.bridge.enabled == nil then
    PP.DB.bridge.enabled = true
  end
  return PP.DB.bridge
end

function PP.Bridge.Enabled()
  local db = BridgeDB()
  return db ~= nil and db.enabled == true
end

function PP.Bridge.SetEnabled(on)
  local db = BridgeDB()
  if not db then
    return
  end
  db.enabled = on and true or false
  if not db.enabled then
    -- Turning it off stops all bridge traffic immediately (SPEC 7.15):
    -- nothing queued goes out, and every walk channel is left.
    queue = {}
    for name in pairs(joined) do
      LeaveChan(name)
      joined[name] = nil
    end
    PP.Print("bridge off. PortalPool's own network is unaffected.")
  else
    PP.Print("bridge on (Wuber network, summons only).")
  end
end

-- ---------------------------------------------------------------------------
-- Small wire helpers
-- ---------------------------------------------------------------------------

local function Malformed()
  PP.Bridge.Diagnostics.malformed = PP.Bridge.Diagnostics.malformed + 1
end

local function Dropped(reason)
  PP.Bridge.Diagnostics.dropped = PP.Bridge.Diagnostics.dropped + 1
  PP.Bridge.Diagnostics.lastDrop = reason
end

local function Ignored()
  PP.Bridge.Diagnostics.ignored = PP.Bridge.Diagnostics.ignored + 1
end

-- A wire number: decimal digits only, clamped to the documented range.
-- Returns nil for anything that is not a clean integer string.
local function WireNumber(s)
  if type(s) ~= "string" or not string.match(s, "^%d+$") then
    return nil
  end
  local n = tonumber(s)
  if not n or n >= math.huge then
    return nil
  end
  if n > MAX_NUMBER then
    n = MAX_NUMBER
  end
  return n
end

-- Clean wire text: no field separator, no pipe, no control characters.
local function CleanText(s, maxLen)
  if type(s) ~= "string" or s == "" or #s > maxLen then
    return nil
  end
  if string.find(s, "[~|%c]") then
    return nil
  end
  return s
end

local function NotifyUI()
  if PP.UI then
    PP.UI.Refresh()
  end
end

-- ---------------------------------------------------------------------------
-- The channel walk (BRIDGE.md 1.2)
-- ---------------------------------------------------------------------------

local badPlaces = {}    -- walk places whose channel proved unusable
local placeVotes = {}   -- place -> { [sender] = true } from advert field 27
local livePlace = 1     -- where I speak when driving
local lastJoinAt = -JOIN_GAP
local uptime = 0        -- seconds since load, advanced by Tick

local function MyFactionLetter()
  if not UnitFactionGroup then
    return nil
  end
  local faction = PP.PlainString(UnitFactionGroup("player"), "")
  if faction == "Horde" then
    return "H"
  elseif faction == "Alliance" then
    return "A"
  end
  return nil
end

-- The walk name for a place number, e.g. place 1 Horde -> "WuberRideH",
-- place 13 Horde -> "WuberRideH2". Exposed for tests and diagnostics.
function PP.Bridge.WalkName(place)
  local faction = MyFactionLetter()
  if not faction or type(place) ~= "number" or place < 1 or place > WALK_CAP then
    return nil
  end
  local word = WALK_WORDS[(place - 1) % #WALK_WORDS + 1]
  local round = math.floor((place - 1) / #WALK_WORDS)
  local name = "Wuber" .. word .. faction
  if round > 0 then
    name = name .. (round + 1)
  end
  return name
end

local function JoinChan(name)
  if JoinChannelByName then
    JoinChannelByName(name)
  end
end

LeaveChan = function(name)
  if LeaveChannelByName then
    LeaveChannelByName(name)
  end
end

local function ChannelId(name)
  if not GetChannelName then
    return nil
  end
  local id = GetChannelName(name)
  id = PP.PlainNumber(id, 0)
  if id and id > 0 then
    return id
  end
  return nil
end

-- Where a rider listens: the place most heard drivers say they speak on,
-- corroborated by at least two distinct drivers, else place 1 (1.2).
local function ListenPlace()
  local best, bestCount = nil, 0
  for place, senders in pairs(placeVotes) do
    local count = 0
    for _ in pairs(senders) do
      count = count + 1
    end
    if count >= 2 and (not best or count > bestCount
      or (count == bestCount and place < best)) then
      best, bestCount = place, count
    end
  end
  return best or 1
end

local function Driving()
  if not PP.DB then
    return false
  end
  local mine = PP.DB.myOffer
  return mine.service == PP.SERVICE.SUMMON
    and (mine.state == PP.STATE.OPEN or mine.state == PP.STATE.BUSY)
    and PlaceForDest(mine.dest) ~= nil
end

-- Desired channels, in join priority order: a driver's LIVE name first
-- (it is the one adverts speak on), then NEXT, then a rider's listen
-- name. Order matters: joining NEXT before LIVE would strand the first
-- advert on a channel that is not joined yet.
local function DesiredChannelList()
  local list = {}
  if not PP.Bridge.Enabled() or not MyFactionLetter() then
    return list
  end
  if Driving() then
    -- A driver holds LIVE (speaks) and NEXT (listens one place up, so
    -- drivers who had to move up the walk are still heard).
    while badPlaces[livePlace] and livePlace < WALK_CAP do
      livePlace = livePlace + 1
    end
    local live = PP.Bridge.WalkName(livePlace)
    if live then
      list[#list + 1] = live
    end
    local nxt = PP.Bridge.WalkName(livePlace + 1)
    if nxt then
      list[#list + 1] = nxt
    end
  else
    local name = PP.Bridge.WalkName(ListenPlace())
    if name then
      list[#list + 1] = name
    end
  end
  return list
end

local function TickChannels()
  local list = DesiredChannelList()
  local desired = {}
  for _, name in ipairs(list) do
    desired[name] = true
  end
  for name in pairs(joined) do
    if not desired[name] then
      LeaveChan(name)
      joined[name] = nil
    end
  end
  if uptime - lastJoinAt < JOIN_GAP then
    return
  end
  for _, name in ipairs(list) do
    if not joined[name] then
      JoinChan(name)
      joined[name] = true
      lastJoinAt = uptime
      return -- one join per gap
    end
  end
end

-- ---------------------------------------------------------------------------
-- The outbox (BRIDGE.md 1.6): one queue for everything, token bucket
-- (burst 4, then 1/s), booking whispers first, then channel adverts,
-- then the rest; adverts and sign-offs coalesce; channel sends obey a
-- budget of 6 per rolling minute (the sign-off X is exempt).
-- This queue is the bridge's own: Transport's queue speaks the native
-- prefix on guild/group/whisper routes only and cannot express channel
-- sends or this budget, so the bridge does not touch it.
-- ---------------------------------------------------------------------------

local tokens = BUCKET_CAPACITY
local channelStamps = {} -- uptime stamps of recent channel sends

local function NextOrder()
  local db = BridgeDB()
  if not db then
    return 0
  end
  local floor = PP.Now() - ORDER_EPOCH
  if floor < 0 then
    floor = 0
  end
  local n = math.max((db.order or 0) + 1, floor)
  db.order = n
  return n
end

local function QueueMsg(entry)
  if entry.coalesce then
    for i = #queue, 1, -1 do
      if queue[i].coalesce == entry.coalesce then
        table.remove(queue, i)
      end
    end
  end
  if #queue >= MAX_QUEUE then
    Dropped("queue-full")
    return false
  end
  queue[#queue + 1] = entry
  return true
end

local function QueueWhisper(payload, target, priority)
  return QueueMsg({
    payload = payload, chatType = "WHISPER", target = target,
    priority = priority or 3,
  })
end

local function ChannelBudgetOpen(exempt)
  if exempt then
    return true
  end
  local count = 0
  for _, stamp in ipairs(channelStamps) do
    if uptime - stamp < 60 then
      count = count + 1
    end
  end
  return count < CHANNEL_BUDGET
end

local function FlushOutbox()
  if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then
    return
  end
  while tokens >= 1 do
    -- Highest priority (lowest number) first, FIFO within a priority.
    -- A channel entry is a candidate when its budget is open and its
    -- channel either resolves to an id now or is joined (a joined name
    -- with no id is dead and is dropped in the send step below); a
    -- channel not joined yet simply waits for a later flush.
    local bestIdx = nil
    for i, entry in ipairs(queue) do
      local sendable = true
      if entry.chatType == "CHANNEL" then
        sendable = ChannelBudgetOpen(entry.exemptBudget)
          and (ChannelId(entry.target) ~= nil or joined[entry.target])
      end
      if sendable then
        if not bestIdx or entry.priority < queue[bestIdx].priority then
          bestIdx = i
        end
      end
    end
    if not bestIdx then
      return
    end
    local entry = queue[bestIdx]
    local target = entry.target
    if entry.chatType == "CHANNEL" then
      local id = ChannelId(entry.target)
      if not id then
        -- Joined, but the game gives the name no id: the name is dead
        -- in practice (passworded, banned, silently gone). For an
        -- advert, step up the walk and let the next cadence rebuild.
        if entry.kind == "D" and Driving() then
          badPlaces[livePlace] = true
          if livePlace < WALK_CAP then
            livePlace = livePlace + 1
          end
        end
        table.remove(queue, bestIdx)
        Dropped("no-channel")
        target = nil
      else
        target = id
      end
    end
    if target then
      table.remove(queue, bestIdx)
      local payload = entry.payload
      if entry.fields then
        -- Advert: the order number is stamped at transmit time (4.1).
        entry.fields[26] = tostring(NextOrder())
        local last = 27
        local parts = { "D", "1" }
        for i = 1, last do
          parts[#parts + 1] = entry.fields[i] or ""
        end
        payload = table.concat(parts, "~")
      end
      tokens = tokens - 1
      if entry.chatType == "CHANNEL" and not entry.exemptBudget then
        channelStamps[#channelStamps + 1] = uptime
      end
      C_ChatInfo.SendAddonMessage(PP.Bridge.PREFIX, payload,
        entry.chatType, target)
    end
  end
end

-- Test/diagnostic aid: how many bridge messages are waiting.
function PP.Bridge.Queued()
  return #queue
end

-- ---------------------------------------------------------------------------
-- My advert (BRIDGE.md 4.1, 8): the shared core only -- fields through 24
-- plus the order number (26) and channel place (27). The VIG fields
-- (25, 34) are never set; version (11) is my own release string, data
-- for dialect feature-gating on the other side, nothing more.
-- ---------------------------------------------------------------------------

local drivers = {} -- sender -> { place, dest, fare, state, lastSeen, order }
local heardNames = {} -- gossip suggestions (4.4): names only, never offers

local function IncomingCount()
  local n = 0
  for _ in pairs(PP.Bridge.incoming) do
    n = n + 1
  end
  return n
end

local function BuildAdvertFields()
  local mine = PP.DB.myOffer
  local placeName = PlaceForDest(mine.dest)
  if not placeName then
    return nil
  end
  local f = {}
  for i = 1, 35 do
    f[i] = ""
  end
  f[1] = placeName
  -- Fields 2-4: where I stand, when the client will say (map id and
  -- position 0..1000). Zeroes are a legal "unknown" on this wire.
  local mapId, x, y = 0, 0, 0
  if C_Map and C_Map.GetBestMapForUnit then
    mapId = PP.PlainNumber(C_Map.GetBestMapForUnit("player"), 0) or 0
    if mapId > 0 and C_Map.GetPlayerMapPosition then
      local pos = C_Map.GetPlayerMapPosition(mapId, "player")
      if pos then
        x = math.floor(PP.PlainNumber(pos.x, 0) * 1000)
        y = math.floor(PP.PlainNumber(pos.y, 0) * 1000)
      end
    end
  end
  f[2] = tostring(math.floor(mapId))
  f[3] = tostring(math.max(0, math.min(1000, x)))
  f[4] = tostring(math.max(0, math.min(1000, y)))
  f[5] = tostring(mine.fare) -- exactly as saved, including 0 (SPEC 7.12)
  f[7] = mine.state == PP.STATE.BUSY and "busy" or "open"
  f[10] = MyFactionLetter() or ""
  f[11] = PP.VERSION
  f[13] = tostring(IncomingCount())
  local heard = false
  local now = PP.Now()
  for _, d in pairs(drivers) do
    if now - (d.lastSeen or 0) <= 180 then
      heard = true
      break
    end
  end
  f[14] = heard and "1" or "0"
  if GetRealmName then
    f[15] = CleanText(PP.PlainString(GetRealmName(), ""), 32) or ""
  end
  -- f[26] (order) is stamped by the outbox at transmit time.
  f[27] = tostring(livePlace)
  return f
end

-- Advertise my summon offer on the walk now (queues one advert; a newer
-- advert replaces a queued one rather than sending twice).
function PP.Bridge.SendAdvert()
  if not PP.Bridge.Enabled() or not Driving() then
    return false
  end
  local fields = BuildAdvertFields()
  local channel = PP.Bridge.WalkName(livePlace)
  if not fields or not channel then
    return false
  end
  return QueueMsg({
    fields = fields, kind = "D", chatType = "CHANNEL", target = channel,
    priority = 2, coalesce = "ADV",
  })
end

-- Sign off the walk (4.2): a bare X~1, exempt from the channel budget.
function PP.Bridge.SendSignOff()
  if not PP.Bridge.Enabled() then
    return false
  end
  local channel = PP.Bridge.WalkName(livePlace)
  if not channel then
    return false
  end
  return QueueMsg({
    payload = "X~1", kind = "X", chatType = "CHANNEL", target = channel,
    priority = 2, coalesce = "ADV", exemptBudget = true,
  })
end

-- Answer a question (4.3) by whispering my own advert to the asker.
local lastQAnswerAt = -Q_ANSWER_GAP
local function AnswerQuestion(asker)
  if not Driving() then
    return
  end
  if uptime - lastQAnswerAt < Q_ANSWER_GAP then
    return -- one channel question answered per 15 s (1.6)
  end
  local fields = BuildAdvertFields()
  if not fields then
    return
  end
  lastQAnswerAt = uptime
  QueueMsg({
    fields = fields, kind = "D", chatType = "WHISPER", target = asker,
    priority = 3,
  })
end

-- Ask the walk who is out there (4.3): one plain question on my listen
-- channel. Deliberately not automatic -- the walk's drivers beacon every
-- minute anyway, and listening is this bridge's default posture (6).
function PP.Bridge.AskChannel()
  if not PP.Bridge.Enabled() then
    return false
  end
  local channel = PP.Bridge.WalkName(ListenPlace())
  if not channel then
    return false
  end
  return QueueMsg({
    payload = "Q~1", kind = "Q", chatType = "CHANNEL", target = channel,
    priority = 3,
  })
end

-- ---------------------------------------------------------------------------
-- Inbound: adverts, sign-offs, questions, gossip
-- ---------------------------------------------------------------------------

local function OnAdvert(fields, sender)
  local function F(i)
    return fields[i + 2]
  end
  -- Field 1: the place name. An advert that sacrificed it to overflow
  -- (BRIDGE.md 2) cannot be translated.
  local placeName = CleanText(F(1), 48)
  if not placeName then
    Dropped("no-destination")
    return
  end
  local dest = PLACE_TO_DEST[placeName]
  if not dest then
    PP.Bridge.Diagnostics.unmapped = PP.Bridge.Diagnostics.unmapped + 1
    PP.Bridge.Diagnostics.lastDrop = "unmapped-place"
    return
  end
  -- Field 5: the fare, in copper, exactly as advertised (SPEC 7.12).
  local fare = WireNumber(F(5))
  if fare == nil then
    Malformed()
    return
  end
  -- Fields 2-4: position. Validated, otherwise unused by PortalPool.
  for i = 2, 4 do
    local v = F(i)
    if v ~= nil and v ~= "" and not WireNumber(v) then
      Malformed()
      return
    end
  end
  -- Field 10: faction, when carried, must be a faction letter; an advert
  -- for the other faction is of no use to this client.
  local faction = F(10)
  if faction ~= nil and faction ~= "" then
    if faction ~= "H" and faction ~= "A" then
      Malformed()
      return
    end
    local mine = MyFactionLetter()
    if mine and faction ~= mine then
      Dropped("other-faction")
      return
    end
  end
  -- Field 26: the order number. Honoured when present (fixtures F2/F3
  -- show adverts without one); a copy overtaken by a later-numbered one
  -- from the same sender is stale and dropped (4.1).
  local order = nil
  local orderRaw = F(26)
  if orderRaw ~= nil and orderRaw ~= "" then
    order = WireNumber(orderRaw)
    if order == nil then
      Malformed()
      return
    end
    local known = drivers[sender]
    if known and known.order and order <= known.order then
      Dropped("stale-order")
      return
    end
  end
  -- Field 27: the sender's live channel place; feeds the listen target.
  local placeRaw = F(27)
  if placeRaw ~= nil and placeRaw ~= "" then
    local place = WireNumber(placeRaw)
    if place and place >= 1 and place <= WALK_CAP then
      if not placeVotes[place] then
        placeVotes[place] = {}
      end
      placeVotes[place][sender] = true
    end
  end
  -- Field 7: state. Anything that is not open or busy reads as paused
  -- on this wire; a paused driver is not listed (PortalPool CLOSED).
  local stateWord = F(7)
  local state = PP.STATE.CLOSED
  if stateWord == "open" then
    state = PP.STATE.OPEN
  elseif stateWord == "busy" then
    state = PP.STATE.BUSY
  end
  -- Fields never read here, by construction (SPEC 7.14): 11 (version),
  -- 17 (a claimed summoner), 25 and 34 (VIG claims), 29 and 32 (opaque
  -- ruleset codes), and every free-text field (6, 15, 23). Identity is
  -- the game's sender, the fare is field 5, and that is all an advert
  -- may tell PortalPool.
  local known = drivers[sender]
  drivers[sender] = {
    place = placeName, dest = dest, fare = fare, state = state,
    lastSeen = PP.Now(), order = order or (known and known.order),
  }
  PP.Discovery.StoreOffer(sender, PP.SERVICE.SUMMON, "", dest, fare,
    state, 0, PP.PROTO)
  NotifyUI()
end

local function OnSignOff(fields, sender)
  local orderRaw = fields[28] -- field 26, when a numbered copy carries it
  if orderRaw ~= nil and orderRaw ~= "" then
    local order = WireNumber(orderRaw)
    if order == nil then
      Malformed()
      return
    end
    local known = drivers[sender]
    if known and known.order and order <= known.order then
      Dropped("stale-order")
      return
    end
  end
  local known = drivers[sender]
  if known then
    PP.Discovery.StoreOffer(sender, PP.SERVICE.SUMMON, "", known.dest,
      known.fare, PP.STATE.CLOSED, 0, PP.PROTO)
    drivers[sender] = nil
  end
  NotifyUI()
end

local function OnQuestion(fields, sender)
  if sender == PP.MyName() then
    return
  end
  -- Call variant (4.3): field 5 is the literal "w" and field 4 names the
  -- wanted place. A call for some other place is not mine to answer.
  if fields[7] == "w" then
    local mine = PP.DB and PP.DB.myOffer
    if not mine or PlaceForDest(mine.dest) ~= fields[6] then
      return
    end
  end
  -- Field 11 ("send your VIG proof") is never read; the question is
  -- answered and the request drops with the rest of the claims (7.1).
  AnswerQuestion(sender)
end

local function OnGossip(fields, sender)
  -- Names to ask, never listings (4.4): record the suggestion and do
  -- nothing else. No offer is created, nobody is contacted.
  for i = 3, math.min(#fields, 10) do
    local entry = fields[i]
    if type(entry) == "string" and entry ~= "" then
      local name = string.match(entry, "^([^:]+)")
      name = CleanText(name, 48)
      if name then
        heardNames[name] = PP.Now()
      end
    end
  end
  Ignored()
end

-- ---------------------------------------------------------------------------
-- Inbound: the booking conversation (all whisper-only, BRIDGE.md 4.5)
-- ---------------------------------------------------------------------------

local function MyRide()
  for _, ride in pairs(PP.Bridge.rides) do
    return ride
  end
  return nil
end

function PP.Bridge.MyRide()
  return MyRide()
end

local rideCounter = 0
local RIDE_LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
local function NewRideId()
  rideCounter = rideCounter + 1
  local seed = PP.Now() .. ":" .. rideCounter .. ":" .. math.random(0, 65535)
  local id = {}
  for i = 1, 6 do
    local h = PP.HashString(seed .. ":" .. i)
    id[i] = string.sub(RIDE_LETTERS, h % 52 + 1, h % 52 + 1)
  end
  return table.concat(id)
end

local function SendR(ride)
  -- Tier is 0: PortalPool claims no booking priority, ever (T1). The
  -- rider ride-count field is left absent; the version field is data.
  local payload = table.concat({
    "R", "1", ride.id, ride.place, tostring(ride.fare), "0", "", PP.VERSION,
  }, "~")
  QueueWhisper(payload, ride.driver, 1)
end

-- Rider side: request a summon from a driver whose advert this bridge
-- heard. The fare sent is the fare advertised, exactly (SPEC 7.12).
function PP.Bridge.Request(driverName)
  if not PP.Bridge.Enabled() then
    return false
  end
  if MyRide() then
    PP.Print("you already have a bridge ride in progress; cancel it first.")
    return false
  end
  local known = drivers[driverName]
  if not known or PP.Now() - (known.lastSeen or 0) > DRIVER_KEEP then
    PP.Print("no recent bridge advert from " .. tostring(driverName) .. ".")
    return false
  end
  if known.state ~= PP.STATE.OPEN then
    PP.Print("that driver is not open for bookings.")
    return false
  end
  local ride = {
    id = NewRideId(),
    driver = driverName,
    place = known.place,
    dest = known.dest,
    fare = known.fare,
    phase = "OUTBOUND",
    stage = nil,
    stageAt = PP.Now(),
    firstSentAt = PP.Now(),
    lastHeardAt = PP.Now(),
    resent = false,
    summonSeen = false,
    nosummonSent = false,
  }
  PP.Bridge.rides[ride.id] = ride
  SendR(ride)
  PP.Print("requested a summon from " .. driverName .. " to " .. known.place
    .. " (" .. PP.FormatMoney(ride.fare) .. ") over the bridge.")
  NotifyUI()
  return true
end

-- The player took the game's summon prompt (a protected action, theirs
-- alone, SPEC 8.4); this only reports it on the wire (kind Y).
function PP.Bridge.NotifySummonAccepted()
  local ride = MyRide()
  if not ride or ride.phase ~= "ACTIVE" then
    return false
  end
  ride.summonSeen = true
  QueueWhisper("Y~1~" .. ride.id, ride.driver, 1)
  return true
end

-- Confirm arrival at the destination (kind L): the bridge analogue of
-- Booking.ConfirmArrival. The ride itself closes when the driver sends
-- the paid/done stage; the trip is logged then.
function PP.Bridge.ConfirmArrival()
  local ride = MyRide()
  if not ride or ride.phase ~= "ACTIVE" then
    return false
  end
  local place = PP.Places.Resolve(PP.SERVICE.SUMMON, ride.dest)
  if not PP.AtPlace(place) then
    PP.Print("confirm arrival only after reaching "
      .. (place and place.name or ride.place) .. ".")
    return false
  end
  QueueWhisper("L~1~" .. ride.id, ride.driver, 1)
  ride.landedSent = true
  PP.Print("arrival reported to " .. ride.driver .. ".")
  return true
end

-- Rate my most recent completed bridge ride (SPEC 5.7, 7.13): the
-- rating is stored locally like any other and also sent on the wire,
-- because on this network a rating is how a rider thanks a driver (T).
function PP.Bridge.RateLast(stars)
  local last = PP.Bridge.lastRide
  if not last or not PP.Bridge.lastTrip then
    return
  end
  PP.State.RateTrip(PP.Bridge.lastTrip, stars)
  if PP.Bridge.lastTrip.rating then
    QueueWhisper("T~1~" .. last.id .. "~" .. tostring(PP.Bridge.lastTrip.rating),
      last.driver, 1)
  end
  NotifyUI()
end

function PP.Bridge.CancelMine()
  local ride = MyRide()
  if not ride then
    return
  end
  QueueWhisper("C~1~" .. ride.id, ride.driver, 1)
  PP.Bridge.rides[ride.id] = nil
  PP.Print("bridge ride cancelled.")
  NotifyUI()
end

local function EndRide(ride)
  PP.Bridge.rides[ride.id] = nil
  NotifyUI()
end

local function CompleteRide(ride)
  local entry = PP.State.AddTrip({
    name = ride.driver, service = PP.SERVICE.SUMMON, dest = ride.dest,
    fare = ride.fare, result = "COMPLETED",
  })
  PP.Bridge.lastTrip = entry
  PP.Bridge.lastRide = { id = ride.id, driver = ride.driver, entry = entry }
  PP.Bridge.rides[ride.id] = nil
  PP.Print("bridge ride with " .. ride.driver .. " completed. "
    .. "You can rate it with /ppbridge rate <1-5>.")
  NotifyUI()
end

local function OnAccept(fields, sender)
  local rideId = fields[3]
  local ride = rideId and PP.Bridge.rides[rideId]
  if not ride then
    -- A driver that receives an A for a ride it is not waiting for
    -- answers with a C (4.5); the same courtesy applies mirrored here.
    if rideId and CleanText(rideId, 24) then
      QueueWhisper("C~1~" .. rideId, sender, 1)
    end
    return
  end
  if sender ~= ride.driver or ride.phase ~= "OUTBOUND" then
    return
  end
  local agreed = WireNumber(fields[4])
  if agreed == nil then
    Malformed()
    return
  end
  if agreed > ride.fare then
    -- An accept naming more than I asked is rejected, and the ride is
    -- cancelled (4.5). The fare I confirmed is the fare owed (SPEC 5.2).
    QueueWhisper("C~1~" .. ride.id, ride.driver, 1)
    EndRide(ride)
    PP.Print(ride.driver .. " named a higher fare than advertised; ride cancelled.")
    return
  end
  ride.fare = agreed -- a lower agreed fare is the driver's gift (4.5)
  ride.phase = "ACTIVE"
  ride.acceptedAt = PP.Now()
  ride.lastHeardAt = PP.Now()
  PP.Print(ride.driver .. " accepted. Watch for the group invite; "
    .. "payment is by trade after you arrive.")
  NotifyUI()
end

local function OnDecline(fields, sender)
  local ride = fields[3] and PP.Bridge.rides[fields[3]]
  if not ride or sender ~= ride.driver then
    return
  end
  -- A decline or a timeout is a let-down on this rider's client only
  -- (SPEC 6.2 R5), exactly as on the native network (7.13).
  PP.State.RecordLetDown(ride.driver)
  EndRide(ride)
  PP.Print(ride.driver .. " declined. They rank lower in your list "
    .. "for 24 hours (your list only).")
end

local function OnStage(fields, sender)
  local ride = fields[3] and PP.Bridge.rides[fields[3]]
  if not ride or sender ~= ride.driver then
    return
  end
  local stage = fields[4]
  if stage == "waiting" then
    stage = "portal"
  end
  ride.lastHeardAt = PP.Now()
  if stage == "gift" or stage == "crew" then
    return -- extension stages carry no progression (4.5)
  end
  if stage == "failed" then
    -- Not a step but a reset: the summon did not go through and the
    -- ride drops back to invited.
    ride.stage = "invited"
    ride.stageAt = PP.Now()
    ride.summonSeen = false
    ride.nosummonSent = false
    return
  end
  local order = stage and STAGE_ORDER[stage]
  if not order then
    Malformed()
    return
  end
  local current = ride.stage and STAGE_ORDER[ride.stage] or 0
  if order < current then
    return -- stages only move forward; a late stage is ignored (4.5)
  end
  ride.stage = stage
  ride.stageAt = PP.Now()
  -- Field 3 of S is the payee (who actually casts / is paid); a display
  -- fact about this ride, never an identity claim (SPEC 7.8).
  local payee = CleanText(fields[5], 48)
  if payee then
    ride.payee = payee
  end
  if stage == "paid" or stage == "done" then
    CompleteRide(ride)
  end
  NotifyUI()
end

local function OnQueuePlace(fields, sender)
  local ride = fields[3] and PP.Bridge.rides[fields[3]]
  if not ride or sender ~= ride.driver then
    return
  end
  local pos = WireNumber(fields[4])
  if pos == nil or pos < 1 or pos > 40 then
    Malformed()
    return
  end
  ride.queuePos = pos
  ride.lastHeardAt = PP.Now()
end

local function OnRitual(fields, sender)
  -- Kind G is parse-and-ignore in this version of the bridge (4.5): its
  -- only effect here is that the driver is demonstrably still working
  -- on my ride, which the silence timer may know.
  local ride = fields[3] and PP.Bridge.rides[fields[3]]
  if ride and sender == ride.driver then
    ride.lastHeardAt = PP.Now()
  end
  Ignored()
end

local function OnCancel(fields, sender)
  local rideId = fields[3]
  local ride = rideId and PP.Bridge.rides[rideId]
  if ride and sender == ride.driver then
    EndRide(ride)
    PP.Print(ride.driver .. " cancelled the ride.")
    return
  end
  local inc = rideId and PP.Bridge.incoming[rideId]
  if inc and sender == inc.rider then
    PP.Bridge.incoming[rideId] = nil
    PP.Print(inc.rider .. " cancelled their booking.")
    NotifyUI()
  end
  -- A cancel naming an unknown ride still does its work (4.5): any
  -- matching state of mine is dropped -- which is what happened above;
  -- with no match there is simply nothing to drop.
end

-- Driver side ------------------------------------------------------------

local function OnRequest(fields, sender)
  local rideId = fields[3]
  if type(rideId) ~= "string" or #rideId ~= 6
    or not string.match(rideId, "^%a+$") then
    Malformed()
    return
  end
  if fields[11] == "g" then
    -- Field 9: about a ride already grouped or finished, not a new
    -- request (4.5). Not ours to act on.
    Ignored()
    return
  end
  if not Driving() or PP.DB.myOffer.state ~= PP.STATE.OPEN then
    return -- no open summon offer: nothing to request, nothing revealed
  end
  local myPlace = PlaceForDest(PP.DB.myOffer.dest)
  if fields[4] ~= myPlace then
    return -- the request names a place my current advert does not
  end
  local fare = WireNumber(fields[5])
  if fare == nil then
    Malformed()
    return
  end
  if PP.Bridge.incoming[rideId] then
    return -- a repeat of a request I already hold
  end
  if IncomingCount() >= MAX_INCOMING then
    QueueWhisper("N~1~" .. rideId .. "~full", sender, 1)
    return
  end
  -- No auto-accept (SPEC 5.3, 7.13): the request waits here for the
  -- player's own Accept. The fare stored is the fare the rider asked
  -- at, exactly as the native booking stores it (Booking.lua).
  PP.Bridge.incoming[rideId] = {
    id = rideId, rider = sender, place = myPlace,
    dest = PP.DB.myOffer.dest, fare = fare,
    phase = "INBOUND", receivedAt = PP.Now(),
  }
  PP.Print(sender .. " requests a summon to " .. myPlace .. " for "
    .. PP.FormatMoney(fare) .. " over the bridge. "
    .. "/ppbridge accept " .. rideId .. " or /ppbridge decline " .. rideId .. ".")
  NotifyUI()
end

-- The player's own accept click, prepared by the addon (SPEC 5.3, 8.4).
function PP.Bridge.Accept(rideId)
  local ride = PP.Bridge.incoming[rideId]
  if not ride or ride.phase ~= "INBOUND" then
    return
  end
  ride.phase = "ACTIVE"
  ride.acceptedAt = PP.Now()
  QueueWhisper("A~1~" .. ride.id .. "~" .. tostring(ride.fare) .. "~0",
    ride.rider, 1)
  PP.Print("accepted " .. ride.rider .. "'s booking. Invite them to "
    .. "your group when ready.")
  NotifyUI()
end

function PP.Bridge.Decline(rideId, reason)
  local ride = PP.Bridge.incoming[rideId]
  if not ride or ride.phase ~= "INBOUND" then
    return
  end
  if not DECLINE_REASONS[reason or ""] then
    reason = "busy"
  end
  QueueWhisper("N~1~" .. ride.id .. "~" .. reason, ride.rider, 1)
  PP.Bridge.incoming[rideId] = nil
  NotifyUI()
end

function PP.Bridge.SendStage(rideId, stage)
  local ride = PP.Bridge.incoming[rideId]
  if not ride or ride.phase ~= "ACTIVE" then
    return
  end
  if stage ~= "failed" and not STAGE_ORDER[stage or ""] then
    return
  end
  ride.stage = stage
  QueueWhisper("S~1~" .. ride.id .. "~" .. stage .. "~" .. PP.MyName(),
    ride.rider, 1)
  if stage == "done" then
    PP.Bridge.incoming[rideId] = nil
  end
  NotifyUI()
end

-- The provider's own invite click (SPEC 5.3, 8.4), as in Booking.lua.
function PP.Bridge.InviteRider(rideId)
  local ride = PP.Bridge.incoming[rideId]
  if not ride then
    return
  end
  if C_PartyInfo and C_PartyInfo.InviteUnit then
    C_PartyInfo.InviteUnit(ride.rider)
  elseif InviteUnit then
    InviteUnit(ride.rider)
  else
    PP.Print("invite " .. ride.rider .. " to your group.")
    return
  end
  PP.Bridge.SendStage(rideId, "invited")
end

function PP.Bridge.CancelIncoming(rideId)
  local ride = PP.Bridge.incoming[rideId]
  if not ride then
    return
  end
  QueueWhisper("C~1~" .. ride.id, ride.rider, 1)
  PP.Bridge.incoming[rideId] = nil
  PP.Print("booking cancelled.")
  NotifyUI()
end

local function OnSummonAccepted(fields, sender)
  local inc = fields[3] and PP.Bridge.incoming[fields[3]]
  if inc and sender == inc.rider then
    inc.summonTaken = true
  end
end

local function OnNoSummon(fields, sender)
  -- Fixed shape: V~1~nosummon~<rideId> (4.5).
  if fields[3] ~= "nosummon" then
    Malformed()
    return
  end
  local inc = fields[4] and PP.Bridge.incoming[fields[4]]
  if inc and sender == inc.rider then
    inc.noSummon = true
    PP.Print(inc.rider .. " reports no summon appeared; check the cast.")
  end
end

local function OnLanded(fields, sender)
  local rideId = CleanText(fields[3], 24)
  local inc = rideId and PP.Bridge.incoming[rideId]
  if not inc or sender ~= inc.rider or inc.phase ~= "ACTIVE" then
    return
  end
  inc.arrived = true
  if not inc.tripLogged then
    -- The rider's arrival report is this wire's ARR (SPEC 5.4): the
    -- trip goes into my local log like any other (SPEC 7.13).
    inc.tripLogged = true
    PP.State.AddTrip({
      name = inc.rider, service = PP.SERVICE.SUMMON, dest = inc.dest,
      fare = inc.fare, result = "COMPLETED",
    })
  end
  PP.Print(inc.rider .. " confirmed arrival.")
  NotifyUI()
end

local function OnRating()
  -- A rating of ME, sent by my rider. PortalPool ratings are a rider's
  -- own local notes about providers (SPEC 5.7); a rating about myself
  -- is not mine to store. Parsed, and dropped.
  Ignored()
end

-- ---------------------------------------------------------------------------
-- Inbound dispatcher. Route rules (BRIDGE.md 1.7): D, X, Q count from
-- the channel or by whisper from the sender itself; the booking kinds
-- count only by whisper; over guild/party/raid only Q and K are heard.
-- ---------------------------------------------------------------------------

local BOOKING_KINDS = {
  R = true, A = true, N = true, S = true, P = true,
  C = true, T = true, V = true, Y = true, L = true, G = true,
}

function PP.Bridge.Receive(payload, chatType, sender)
  if not PP.Bridge.Enabled() then
    return -- off means off: no bridge traffic is processed (SPEC 7.15)
  end
  if type(payload) ~= "string" or type(sender) ~= "string" then
    Malformed()
    return
  end
  sender = PP.PlainString(sender, nil)
  if not sender or sender == "" then
    Malformed()
    return
  end
  if #payload > MAX_FRAME then
    Malformed()
    return
  end
  local fields = PP.Split(payload, "~")
  local kind = fields[1]
  if not kind or kind == "" then
    Malformed()
    return
  end
  -- Protocol: 1 is the pinned wire. A newer protocol is dropped, never
  -- errored on (1.1); anything else is not this protocol at all.
  if not fields[2] or not string.match(fields[2], "^%d+$") then
    Malformed()
    return
  end
  local proto = tonumber(fields[2])
  if proto > PP.Bridge.PROTO then
    Dropped("proto-too-new")
    return
  end
  if proto < PP.Bridge.PROTO then
    Malformed()
    return
  end

  if kind == "VG" then
    Ignored() -- VIG proof: drop on sight, fields unread (7.1)
    return
  end
  if IGNORE_KINDS[kind] then
    Ignored()
    return
  end

  if BOOKING_KINDS[kind] then
    if chatType ~= "WHISPER" then
      Dropped("wrong-route")
      return
    end
    if kind == "R" then
      OnRequest(fields, sender)
    elseif kind == "A" then
      OnAccept(fields, sender)
    elseif kind == "N" then
      OnDecline(fields, sender)
    elseif kind == "S" then
      OnStage(fields, sender)
    elseif kind == "P" then
      OnQueuePlace(fields, sender)
    elseif kind == "C" then
      OnCancel(fields, sender)
    elseif kind == "T" then
      OnRating()
    elseif kind == "V" then
      OnNoSummon(fields, sender)
    elseif kind == "Y" then
      OnSummonAccepted(fields, sender)
    elseif kind == "L" then
      OnLanded(fields, sender)
    elseif kind == "G" then
      OnRitual(fields, sender)
    end
    return
  end

  if kind == "D" or kind == "X" then
    if chatType ~= "CHANNEL" and chatType ~= "WHISPER" then
      Dropped("wrong-route")
      return
    end
    if kind == "D" then
      OnAdvert(fields, sender)
    else
      OnSignOff(fields, sender)
    end
    return
  end

  if kind == "Q" then
    -- Heard on every route (4.3), including guild/party/raid (1.7).
    OnQuestion(fields, sender)
    return
  end

  if kind == "K" then
    if chatType == "CHANNEL" then
      Dropped("wrong-route")
      return
    end
    OnGossip(fields, sender)
    return
  end

  Dropped("unknown-kind")
end

-- ---------------------------------------------------------------------------
-- Periodic work: timers, adverts, joins, the outbox. Driven by this
-- module's own frame (below), never by native code.
-- ---------------------------------------------------------------------------

local wasDriving = false
local nextAdvertAt = 0

local function TickRides()
  local now = PP.Now()
  for id, ride in pairs(PP.Bridge.rides) do
    if ride.phase == "OUTBOUND" then
      if not ride.resent and now - ride.firstSentAt >= REQUEST_RESEND then
        ride.resent = true
        SendR(ride)
      end
      if now - ride.firstSentAt >= REQUEST_TIMEOUT then
        PP.State.RecordLetDown(ride.driver)
        PP.Bridge.rides[id] = nil
        PP.Print(ride.driver .. " did not answer. They rank lower in "
          .. "your list for 24 hours (your list only).")
        NotifyUI()
      end
    elseif ride.phase == "ACTIVE" then
      local quietStage = ride.stage == "portal" or ride.stage == "arrived"
        or ride.stage == "paid" or ride.stage == "done"
      if not quietStage and now - ride.lastHeardAt > QUEUE_SILENCE then
        PP.State.AddTrip({
          name = ride.driver, service = PP.SERVICE.SUMMON,
          dest = ride.dest, fare = ride.fare, result = "UNCOMPLETED",
        })
        PP.Bridge.rides[id] = nil
        PP.Print("the bridge ride with " .. ride.driver
          .. " went silent and expired.")
        NotifyUI()
      elseif ride.acceptedAt and now - ride.acceptedAt > PP.RIDE_EXPIRY then
        PP.State.AddTrip({
          name = ride.driver, service = PP.SERVICE.SUMMON,
          dest = ride.dest, fare = ride.fare, result = "UNCOMPLETED",
        })
        PP.Bridge.rides[id] = nil
        PP.Print("the bridge ride with " .. ride.driver
          .. " expired without an arrival.")
        NotifyUI()
      elseif (ride.stage == "summoning" or ride.stage == "portal")
        and not ride.summonSeen and not ride.nosummonSent
        and now - ride.stageAt >= 20 then
        -- 20 s and the game never showed a summon: say so once (kind V).
        ride.nosummonSent = true
        QueueWhisper("V~1~nosummon~" .. ride.id, ride.driver, 1)
      end
    end
  end
  for id, ride in pairs(PP.Bridge.incoming) do
    if ride.phase == "INBOUND" and now - ride.receivedAt >= ANSWER_WINDOW then
      -- The wire's own courtesy (BRIDGE.md 5): an unanswered request is
      -- declined N busy at 30 s. A decline is not an accept; the
      -- player's protection is untouched.
      QueueWhisper("N~1~" .. ride.id .. "~busy", ride.rider, 1)
      PP.Bridge.incoming[id] = nil
      PP.Print(ride.rider .. "'s unanswered bridge request was declined.")
      NotifyUI()
    elseif ride.phase == "ACTIVE" and ride.acceptedAt
      and now - ride.acceptedAt > PP.RIDE_EXPIRY then
      if not ride.tripLogged then
        PP.State.AddTrip({
          name = ride.rider, service = PP.SERVICE.SUMMON,
          dest = ride.dest, fare = ride.fare, result = "UNCOMPLETED",
        })
      end
      PP.Bridge.incoming[id] = nil
      PP.Print(ride.rider .. "'s bridge ride expired without an arrival.")
      NotifyUI()
    end
  end
end

function PP.Bridge.Tick(elapsed)
  if not PP.Bridge.Enabled() then
    return
  end
  elapsed = PP.PlainNumber(elapsed, 0) or 0
  uptime = uptime + elapsed
  tokens = math.min(BUCKET_CAPACITY, tokens + BUCKET_REFILL * elapsed)
  -- Prune the channel-budget window and stale driver rows.
  local kept = {}
  for _, stamp in ipairs(channelStamps) do
    if uptime - stamp < 60 then
      kept[#kept + 1] = stamp
    end
  end
  channelStamps = kept
  local now = PP.Now()
  for name, known in pairs(drivers) do
    if now - (known.lastSeen or 0) > DRIVER_KEEP then
      drivers[name] = nil
    end
  end
  -- Advert cadence: beacon while driving (60 s, with jitter), sign off
  -- when driving stops.
  local driving = Driving()
  if driving and uptime >= nextAdvertAt then
    PP.Bridge.SendAdvert()
    nextAdvertAt = uptime + 60 + math.random(-10, 10)
  end
  if wasDriving and not driving then
    PP.Bridge.SendSignOff()
  end
  wasDriving = driving
  TickChannels()
  TickRides()
  FlushOutbox()
end

-- ---------------------------------------------------------------------------
-- Wiring: this module's own frame and slash command. Nothing native
-- calls into the bridge; the bridge hooks the game itself.
-- ---------------------------------------------------------------------------

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
  C_ChatInfo.RegisterAddonMessagePrefix(PP.Bridge.PREFIX)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:SetScript("OnEvent", function(_, _, prefix, payload, chatType, sender)
  if prefix == PP.Bridge.PREFIX then
    PP.Bridge.Receive(payload, chatType, sender)
  end
end)
frame:SetScript("OnUpdate", function(_, elapsed)
  PP.Bridge.Tick(elapsed)
end)

SLASH_PORTALPOOLBRIDGE1 = "/ppbridge"
SLASH_PORTALPOOLBRIDGE2 = "/ppb"
SlashCmdList["PORTALPOOLBRIDGE"] = function(msg)
  local trimmed = string.gsub(tostring(msg or ""), "^%s*(.-)%s*$", "%1")
  local lower = string.lower(trimmed)
  if lower == "on" then
    PP.Bridge.SetEnabled(true)
  elseif lower == "off" then
    PP.Bridge.SetEnabled(false)
  elseif string.sub(lower, 1, 5) == "ride " then
    PP.Bridge.Request(string.sub(trimmed, 6))
  elseif string.sub(lower, 1, 7) == "accept " then
    PP.Bridge.Accept(string.sub(trimmed, 8))
  elseif string.sub(lower, 1, 8) == "decline " then
    PP.Bridge.Decline(string.sub(trimmed, 9))
  elseif string.sub(lower, 1, 5) == "rate " then
    PP.Bridge.RateLast(tonumber(string.sub(trimmed, 6)))
  elseif lower == "arrive" then
    PP.Bridge.ConfirmArrival()
  elseif lower == "cancel" then
    PP.Bridge.CancelMine()
  else
    local db = BridgeDB()
    PP.Print("bridge is " .. ((db and db.enabled) and "on" or "off")
      .. " (Wuber network, summons only). /ppbridge on|off, "
      .. "ride <driver>, accept <id>, decline <id>, arrive, rate <1-5>, "
      .. "cancel.")
  end
end
