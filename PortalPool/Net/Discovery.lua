-- PortalPool -- Net/Discovery.lua
-- How a client learns who is offering rides, with no hardcoded names
-- anywhere (SPEC 7.3, T2): advertisements overheard on guild/group chat,
-- and gossip exchanged with players this client has actually encountered
-- (group members, guildmates, recent booking counterparties). A brand-new
-- install on an empty network sees an empty list until it meets peers;
-- that cold-start cost is accepted (SPEC 7.3).
--
-- Messages (fields after the protocol version and kind):
--   ADV   service ; dest ; fare ; state ; timestamp
--         The provider's own advertisement (SPEC 7.4). Those five fields
--         and no others: no lifetime counts, no titles, no marks.
--   HELLO addonVersion
--         Discovery hello (SPEC 7.3). Also carries the sender's version
--         for the corroboration rule in SPEC 7.7 (see Version.lua).
--   GSP   provider ; service ; dest ; fare ; state ; timestamp
--         Gossip: one known offer, relayed. Always second-hand (R2).

local _, PP = ...

PP.Discovery = {}

local offers = {} -- key "provider|service|dest" -> offer table
local nextAdvertAt = 0
local helloAt = nil

local function OfferKey(provider, service, dest)
  return provider .. "|" .. service .. "|" .. dest
end

local function ValidService(service)
  return service == PP.SERVICE.SUMMON or service == PP.SERVICE.PORTAL
end

local function ValidFare(fare)
  -- Any fare from 0 upward is legal (T3). A negative or non-numeric fare is
  -- a malformed message, not a price to police.
  return type(fare) == "number" and fare >= 0 and fare < math.huge
    and fare == math.floor(fare)
end

-- ---------------------------------------------------------------------------
-- Offer store
-- ---------------------------------------------------------------------------

-- Record an offer. confidence: 0 = first-hand (the provider's own message),
-- 1 = second-hand (gossip). TTL runs from local receipt, not the sender's
-- clock (see NOTES.md).
function PP.Discovery.StoreOffer(provider, service, dest, fare, state, confidence)
  if not PP.Places.IsValidDestination(service, dest) then
    return
  end
  if provider == PP.MyName() then
    return -- my own offer is local state (State.myOffer), never network data
  end
  if PP.State.IsBlocked(provider) then
    return -- my blocklist: I simply do not see them (SPEC 8.1)
  end
  local key = OfferKey(provider, service, dest)
  if state == PP.STATE.CLOSED then
    offers[key] = nil
    return
  end
  local offer = offers[key]
  if not offer then
    offer = { provider = provider, service = service, dest = dest }
    offers[key] = offer
  end
  offer.fare = fare
  offer.state = state
  -- First-hand knowledge, once gained, is never downgraded by gossip.
  if offer.confidence == nil or confidence < offer.confidence then
    offer.confidence = confidence
  end
  offer.lastSeen = PP.Now()
end

function PP.Discovery.Prune()
  local now = PP.Now()
  for key, offer in pairs(offers) do
    if now - (offer.lastSeen or 0) > PP.OFFER_TTL then
      offers[key] = nil
    end
  end
end

-- All live offers for one service and destination (unsorted; ordering is
-- Rank.lua's job and only Rank.lua's job, SPEC 6.1).
function PP.Discovery.ListFor(service, dest)
  PP.Discovery.Prune()
  local out = {}
  for _, offer in pairs(offers) do
    if offer.service == service and offer.dest == dest
      and not PP.State.IsBlocked(offer.provider) then
      out[#out + 1] = offer
    end
  end
  return out
end

-- Every live offer known (used to build gossip replies).
function PP.Discovery.AllOffers()
  PP.Discovery.Prune()
  local out = {}
  for _, offer in pairs(offers) do
    if not PP.State.IsBlocked(offer.provider) then
      out[#out + 1] = offer
    end
  end
  return out
end

function PP.Discovery.DestinationsFor(service)
  PP.Discovery.Prune()
  local seen, out = {}, {}
  for _, offer in pairs(offers) do
    if offer.service == service and not PP.State.IsBlocked(offer.provider)
      and not seen[offer.dest] then
      local place = PP.Places.Resolve(service, offer.dest)
      if place then
        seen[offer.dest] = true
        out[#out + 1] = place
      end
    end
  end
  table.sort(out, function(a, b)
    if a.name ~= b.name then
      return a.name < b.name
    end
    return a.id < b.id
  end)
  return out
end

-- ---------------------------------------------------------------------------
-- Advertising (SPEC 5.1, 7.4)
-- ---------------------------------------------------------------------------

local function AdvertPayload()
  local mine = PP.DB.myOffer
  return PP.Transport.Join(PP.PROTO, "ADV", mine.service, mine.dest,
    mine.fare, mine.state, PP.Now())
end

local function AmProviding()
  local mine = PP.DB.myOffer
  return mine.service ~= nil and mine.dest ~= nil
    and (mine.state == PP.STATE.OPEN or mine.state == PP.STATE.BUSY)
end

local function Broadcast(payload)
  local settings = PP.DB.settings
  if settings.discoverGuild and IsInGuild() then
    PP.Transport.Send(payload, "GUILD")
  end
  if settings.discoverGroup then
    if IsInRaid() then
      PP.Transport.Send(payload, "RAID")
    elseif IsInGroup() then
      PP.Transport.Send(payload, "PARTY")
    end
  end
end

-- Advertise my offer now (if I have one) and reset the refresh timer.
function PP.Discovery.Advertise()
  if AmProviding() then
    Broadcast(AdvertPayload())
  end
  nextAdvertAt = PP.Now() + PP.ADVERT_INTERVAL
end

function PP.Discovery.OnZoneChanged()
  local mine = PP.DB.myOffer
  if mine.service ~= PP.SERVICE.SUMMON
    or (mine.state ~= PP.STATE.OPEN and mine.state ~= PP.STATE.BUSY) then
    return
  end
  local currentDest = PP.Places.CurrentSummonDestination()
  if currentDest == mine.dest then
    return
  end
  PP.Discovery.Withdraw()
  PP.State.SetOfferState(PP.STATE.CLOSED)
  PP.Print("Your zone changed, so your summon offer was closed. Save and reopen it at the new location.")
end

-- Withdraw my offer from the network (best effort: one CLOSED advert).
function PP.Discovery.Withdraw()
  local mine = PP.DB.myOffer
  if mine.service and mine.dest then
    local payload = PP.Transport.Join(PP.PROTO, "ADV", mine.service,
      mine.dest, mine.fare, PP.STATE.CLOSED, PP.Now())
    Broadcast(payload)
  end
end

-- ---------------------------------------------------------------------------
-- Discovery hello and gossip (SPEC 7.3)
-- ---------------------------------------------------------------------------

function PP.Discovery.SayHello()
  Broadcast(PP.Transport.Join(PP.PROTO, "HELLO", PP.VERSION))
  -- Whisper hellos to recent booking counterparties only: players this
  -- client has actually encountered (SPEC 7.3). Nobody else is contacted,
  -- and no list of strangers exists to contact them from (T2).
  local seen = {}
  local trips = PP.DB.trips
  local whispered = 0
  for i = #trips, 1, -1 do
    local name = trips[i].name
    if name and not seen[name] and whispered < 5 then
      seen[name] = true
      whispered = whispered + 1
      PP.Transport.Whisper(PP.Transport.Join(PP.PROTO, "HELLO", PP.VERSION), name)
    end
  end
end

function PP.Discovery.ArmHello()
  helloAt = PP.Now() + PP.HELLO_DELAY
end

local function OnHello(fields, sender)
  PP.Version.Note(sender, fields[3])
  if sender == PP.MyName() then
    return
  end
  -- Reply directly: my own advertisement first (first-hand for them)...
  if AmProviding() then
    PP.Transport.Whisper(AdvertPayload(), sender)
  end
  -- ...then gossip: up to 10 offers I know, most recent first.
  local known = PP.Discovery.AllOffers()
  table.sort(known, function(a, b)
    return (a.lastSeen or 0) > (b.lastSeen or 0)
  end)
  local sent = 0
  for _, offer in ipairs(known) do
    if sent >= 10 then
      break
    end
    sent = sent + 1
    PP.Transport.Whisper(PP.Transport.Join(PP.PROTO, "GSP", offer.provider,
      offer.service, offer.dest, offer.fare, offer.state, offer.lastSeen or PP.Now()), sender)
  end
end

-- ---------------------------------------------------------------------------
-- Inbound handlers
-- ---------------------------------------------------------------------------

local function OnAdvert(fields, sender)
  local service, dest = fields[3], fields[4]
  local fare, state = tonumber(fields[5]), fields[6]
  if not ValidService(service) or not PP.Places.IsValidDestination(service, dest)
    or not ValidFare(fare) then
    return
  end
  if state ~= PP.STATE.OPEN and state ~= PP.STATE.BUSY and state ~= PP.STATE.CLOSED then
    return
  end
  -- The sender IS the provider (the game verifies whisper/channel senders),
  -- so this is first-hand by construction (SPEC 7.8).
  PP.Discovery.StoreOffer(sender, service, dest, fare, state, 0)
  if PP.UI then
    PP.UI.Refresh()
  end
end

local function OnGossip(fields, sender)
  local provider, service, dest = fields[3], fields[4], fields[5]
  local fare, state = tonumber(fields[6]), fields[7]
  if type(provider) ~= "string" or provider == "" then
    return
  end
  -- Gossip names a third party; that is data, never identity proof
  -- (SPEC 7.8). It is stored as second-hand (R2) and can never outrank or
  -- overwrite the provider's own word (StoreOffer keeps the better
  -- confidence). A gossip entry naming its own sender is just an advert
  -- wearing a costume; ignore it.
  if provider == sender then
    return
  end
  if not ValidService(service) or not PP.Places.IsValidDestination(service, dest)
    or not ValidFare(fare) then
    return
  end
  if state ~= PP.STATE.OPEN and state ~= PP.STATE.BUSY and state ~= PP.STATE.CLOSED then
    return
  end
  PP.Discovery.StoreOffer(provider, service, dest, fare, state, 1)
  if PP.UI then
    PP.UI.Refresh()
  end
end

PP.Transport.On("ADV", OnAdvert)
PP.Transport.On("GSP", OnGossip)
PP.Transport.On("HELLO", OnHello)

-- ---------------------------------------------------------------------------
-- Periodic work, driven from Bootstrap
-- ---------------------------------------------------------------------------

function PP.Discovery.Tick()
  local now = PP.Now()
  if helloAt and now >= helloAt then
    helloAt = nil
    PP.Discovery.SayHello()
  end
  if AmProviding() and now >= nextAdvertAt then
    PP.Discovery.Advertise()
  end
  PP.Discovery.Prune()
end
