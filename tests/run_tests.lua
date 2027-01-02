-- PortalPool -- tests/run_tests.lua
-- Out-of-game tests (SPEC 9.5): stubs the WoW API, loads the addon files in
-- .toc order, and exercises the ranking function, discovery, the booking
-- flows, the fare rules, and version corroboration.
--
-- Run from the repository root with any Lua 5.1+ interpreter:
--   lua tests/run_tests.lua
-- Exit code 0 = all checks passed.
--
-- NOTE: this harness was written with the addon but has not yet been run --
-- the machine that produced the v0.1 build had no Lua interpreter
-- available. First run may surface stub gaps (the WoW API surface is
-- large); the product-code assertions are the point.

local ADDON_DIR = "PortalPool"
local CLOCK = 1767225600 -- fixed epoch so timeouts are deterministic
local PLAYER_NAME = "Riderone"
local ZONE = "Stormwind City"
local OUTBOX = {}
local LOG = {}

-- ---------------------------------------------------------------------------
-- WoW API stubs
-- ---------------------------------------------------------------------------

local realPrint = print
print = function(...)
  local parts = {}
  for i = 1, select("#", ...) do
    parts[i] = tostring(select(i, ...))
  end
  LOG[#LOG + 1] = table.concat(parts, " ")
end

time = function()
  return CLOCK
end

local function NewMock(name)
  local m = { _text = "", _scripts = {}, _shown = false, _name = name or "Mock" }
  local mt = {}
  mt.__index = function(t, k)
    local f = function(self, a, b)
      if k == "SetText" then
        t._text = a or ""
      elseif k == "GetText" then
        return t._text
      elseif k == "SetScript" then
        t._scripts[a] = b
      elseif k == "GetScript" then
        return t._scripts[a]
      elseif k == "Show" then
        t._shown = true
      elseif k == "Hide" then
        t._shown = false
      elseif k == "IsShown" then
        return t._shown
      elseif k == "GetName" then
        return t._name
      elseif k == "CreateFontString" or k == "CreateTexture" then
        return NewMock()
      elseif k == "GetFontString" then
        if not t._fontString then
          t._fontString = NewMock()
        end
        return t._fontString
      end
      return NewMock()
    end
    rawset(t, k, f)
    return f
  end
  return setmetatable(m, mt)
end

CreateFrame = function(_, name)
  return NewMock(name)
end
UIParent = NewMock("UIParent")
UISpecialFrames = {}
tinsert = table.insert
SlashCmdList = {}

UnitName = function(unit)
  if unit == "player" then
    return PLAYER_NAME
  end
  return ""
end
UnitClass = function()
  return PLAYER_NAME, "WARLOCK"
end
IsInGuild = function()
  return true
end
IsInGroup = function()
  return false
end
IsInRaid = function()
  return false
end
GetRealZoneText = function()
  return ZONE
end
GetSubZoneText = function()
  return ""
end

C_ChatInfo = {
  RegisterAddonMessagePrefix = function()
    return true
  end,
  SendAddonMessage = function(prefix, payload, channel, target)
    OUTBOX[#OUTBOX + 1] = {
      prefix = prefix, payload = payload, channel = channel, target = target,
    }
  end,
}

-- ---------------------------------------------------------------------------
-- Load the addon in .toc order
-- ---------------------------------------------------------------------------

local PP = {}
local FILES = {
  "Core/Core.lua", "Core/Places.lua", "Core/State.lua",
  "Net/Transport.lua", "Net/Rank.lua", "Net/Discovery.lua",
  "Net/Booking.lua", "Net/Version.lua", "Net/Bridge.lua",
  "UI/Main.lua", "Bootstrap.lua",
}
for _, file in ipairs(FILES) do
  local chunk, err = loadfile(ADDON_DIR .. "/" .. file)
  assert(chunk, "cannot load " .. file .. ": " .. tostring(err))
  chunk("PortalPool", PP)
end

PP.State.Init()
PP.Transport.Init()
PP.UI.Create() -- smoke test: the whole window builds against the stubs

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local failures = 0
local function check(cond, label)
  if cond then
    io.write("ok   - " .. label .. "\n")
  else
    failures = failures + 1
    io.write("FAIL - " .. label .. "\n")
  end
end

local function Flush()
  for _ = 1, 5 do
    PP.Transport.Tick(1)
  end
end

local function FindSent(kind, target)
  for _, msg in ipairs(OUTBOX) do
    local fields = PP.Split(msg.payload, ";")
    if fields[2] == kind and (target == nil or msg.target == target) then
      return fields, msg
    end
  end
  return nil
end

local function ReceiveRaw(payload, sender)
  PP.Transport.Receive(payload, "WHISPER", sender)
end

local function Receive(payload, sender)
  -- Existing fixtures use "1;" as shorthand for the current version.
  payload = string.gsub(payload, "^1;", tostring(PP.PROTO) .. ";", 1)
  ReceiveRaw(payload, sender)
end

local function ReceiveLegacy(payload, sender)
  ReceiveRaw(payload, sender)
end

local function Names(offers)
  local out = {}
  for i, offer in ipairs(offers) do
    out[i] = offer.provider
  end
  return table.concat(out, ",")
end

-- ---------------------------------------------------------------------------
-- Ranking (SPEC 6): the full input list, in spec order
-- ---------------------------------------------------------------------------

local ctx = {
  riderName = PLAYER_NAME,
  ratingFor = function(name)
    return PP.State.MyRatingFor(name)
  end,
  isLetDown = function(name)
    return PP.State.IsLetDown(name)
  end,
}

local function Offer(provider, fare, state, confidence)
  return {
    provider = provider, service = "SUMMON", dest = "stormwind",
    fare = fare, state = state, confidence = confidence,
  }
end

local ranked = PP.Rank.SortOffers({
  Offer("Busybea", 100, "BUSY", 0),
  Offer("Cheapchad", 100, "OPEN", 1),
  Offer("Steepstan", 900, "OPEN", 0),
  Offer("Midmona", 500, "OPEN", 0),
}, ctx)
check(Names(ranked) == "Midmona,Steepstan,Cheapchad,Busybea",
  "rank: state, then confidence, then fare (R1, R2, R3)")

PP.State.RecordLetDown("Midmona")
ranked = PP.Rank.SortOffers({
  Offer("Busybea", 100, "BUSY", 0),
  Offer("Cheapchad", 100, "OPEN", 1),
  Offer("Steepstan", 900, "OPEN", 0),
  Offer("Midmona", 500, "OPEN", 0),
}, ctx)
check(Names(ranked) == "Steepstan,Midmona,Cheapchad,Busybea",
  "rank: let-down applies after confidence, before fare (R5 sits between R2 and R3)")

local trip = PP.State.AddTrip({
  name = "Ratedrex", service = "SUMMON", dest = "stormwind",
  fare = 500, result = "COMPLETED",
})
PP.State.RateTrip(trip, 5)
ranked = PP.Rank.SortOffers({
  Offer("Plainpam", 500, "OPEN", 0),
  Offer("Ratedrex", 500, "OPEN", 0),
}, ctx)
check(ranked[1].provider == "Ratedrex",
  "rank: own rating breaks a fare tie, unrated counts as 3.0 (R4)")

local tie1 = PP.Rank.SortOffers({
  Offer("Alphama", 500, "OPEN", 0), Offer("Betamax", 500, "OPEN", 0),
}, ctx)
local tie2 = PP.Rank.SortOffers({
  Offer("Betamax", 500, "OPEN", 0), Offer("Alphama", 500, "OPEN", 0),
}, ctx)
check(tie1[1].provider == tie2[1].provider and tie1[2].provider == tie2[2].provider,
  "rank: full ties resolve deterministically per rider (R6)")

-- ---------------------------------------------------------------------------
-- Discovery: adverts are first-hand, gossip is second-hand, no seeds exist
-- ---------------------------------------------------------------------------

check(#PP.PortalPlaces == 6,
  "destinations: Mage portals are limited to the six classic capital cities")
check(PP.Places.CurrentSummonDestination() == "zone:Stormwind City",
  "destinations: Warlock summon offers use the current game zone")
check(PP.Places.IsValidDestination("SUMMON", "zone:Westfall")
  and not PP.Places.IsValidDestination("PORTAL", "zone:Westfall")
  and not PP.Places.IsValidDestination("SUMMON", "stormwind"),
  "destinations: arbitrary game zones are summon-only destinations")
check(not PP.Places.IsValidDestination("SUMMON", "zone:Bad;Zone")
  and not PP.Places.IsValidDestination("SUMMON", "zone:Bad|Zone")
  and not PP.Places.IsValidDestination("SUMMON", "zone:" .. string.rep("x", 81)),
  "destinations: malformed and oversized summon zone ids are rejected")
local portalRoute = PP.Places.EncodeDestination(
  "PORTAL", "zone:Stormwind City", "ironforge")
local portalOrigin, portalDest = PP.Places.DecodeDestination("PORTAL", portalRoute)
check(portalRoute == "portal:ironforge:Stormwind City"
  and portalOrigin == "zone:Stormwind City" and portalDest == "ironforge",
  "destinations: portal wire routes preserve the Mage's source zone and capital")
check(not PP.Places.IsValidRoute("PORTAL", "", "ironforge")
  and not PP.Places.DecodeDestination("PORTAL", "portal:ironforge:Bad;Zone"),
  "destinations: portals without valid source zones are rejected")

Receive("1;ADV;SUMMON;zone:Stormwind City;5000;OPEN;" .. CLOCK, "Providermax")
local offers = PP.Discovery.ListFor("SUMMON", "zone:Stormwind City")
check(#offers == 1 and offers[1].provider == "Providermax" and offers[1].confidence == 0,
  "discovery: a provider's own advert is first-hand")

Receive("1;ADV;SUMMON;zone:Westfall;100;OPEN;" .. CLOCK, "Westfallwarlock")
local westfallOffers = PP.Discovery.ListFor("SUMMON", "zone:Westfall")
check(#westfallOffers == 1 and westfallOffers[1].provider == "Westfallwarlock",
  "discovery: summon advertisements can target any valid zone")
local westfallPlace = PP.Places.Resolve("SUMMON", "zone:Westfall")
ZONE = "The Barrens"
check(not PP.AtPlace(westfallPlace),
  "destinations: custom summon arrivals do not match a different zone")
ZONE = "Westfall"
check(PP.AtPlace(westfallPlace),
  "destinations: custom summon arrivals match the advertised zone")
ZONE = "Stormwind City"
local summonDestinations = PP.Discovery.DestinationsFor("SUMMON")
local knowsWestfall = false
for _, place in ipairs(summonDestinations) do
  if place.id == "zone:Westfall" and place.name == "Westfall" then
    knowsWestfall = true
  end
end
check(knowsWestfall,
  "discovery: summon destination picker includes zones learned from offers")
Receive("1;ADV;PORTAL;zone:Westfall;100;OPEN;" .. CLOCK, "Westfallmage")
check(#PP.Discovery.ListFor("PORTAL", "zone:Westfall") == 0,
  "discovery: Mage portal advertisements reject non-portal destinations")
Receive("1;ADV;PORTAL;portal:ironforge:Stormwind City;2500;OPEN;" .. CLOCK,
  "Stormwindmage")
local portalOffers = PP.Discovery.ListFor("PORTAL", "ironforge")
check(#portalOffers == 1 and portalOffers[1].origin == "zone:Stormwind City",
  "discovery: portal advertisements include the Mage's current zone")
ReceiveLegacy("1;ADV;SUMMON;zone:Darkshore;300;OPEN;" .. CLOCK, "Legacywarlock")
local legacyOffer = PP.Discovery.ListFor("SUMMON", "zone:Darkshore")
check(#legacyOffer == 1 and legacyOffer[1].protocol == 1,
  "discovery: previous-protocol summon offers remain discoverable")
ReceiveLegacy("1;ADV;PORTAL;ironforge;250;OPEN;" .. CLOCK, "Legacymage")
local legacyPortal = PP.Discovery.ListFor("PORTAL", "ironforge")
check(#legacyPortal == 1 and legacyPortal[1].provider == "Stormwindmage",
  "discovery: previous-protocol portals without a source zone are ignored")

Receive("1;GSP;Farfred;SUMMON;zone:Stormwind City;4000;OPEN;" .. CLOCK, "Gossiper")
offers = PP.Discovery.ListFor("SUMMON", "zone:Stormwind City")
local farfred
for _, offer in ipairs(offers) do
  if offer.provider == "Farfred" then
    farfred = offer
  end
end
check(farfred ~= nil and farfred.confidence == 1,
  "discovery: a gossiped offer is second-hand")

Receive("1;GSP;Gossiper;SUMMON;zone:Stormwind City;4000;OPEN;" .. CLOCK, "Gossiper")
offers = PP.Discovery.ListFor("SUMMON", "zone:Stormwind City")
local selfGossip = false
for _, offer in ipairs(offers) do
  if offer.provider == "Gossiper" then
    selfGossip = true
  end
end
check(not selfGossip, "discovery: gossip naming its own sender is ignored (7.8)")

Receive("1;ADV;SUMMON;zone:Stormwind City;5000;CLOSED;" .. CLOCK, "Providermax")
offers = PP.Discovery.ListFor("SUMMON", "zone:Stormwind City")
local provGone = true
for _, offer in ipairs(offers) do
  if offer.provider == "Providermax" then
    provGone = false
  end
end
check(provGone, "discovery: a CLOSED advert withdraws the offer")

PP.State.Block("Farfred")
offers = PP.Discovery.ListFor("SUMMON", "zone:Stormwind City")
check(#offers == 0, "discovery: my blocklist hides offers in my list only")
PP.State.Unblock("Farfred")

-- ---------------------------------------------------------------------------
-- Booking, rider side: request, stranger interference, accept, arrive, rate
-- ---------------------------------------------------------------------------

Receive("1;ADV;SUMMON;zone:Stormwind City;5000;OPEN;" .. CLOCK, "Providermax")
offers = PP.Discovery.ListFor("SUMMON", "zone:Stormwind City")
local provOffer
for _, offer in ipairs(offers) do
  if offer.provider == "Providermax" then
    provOffer = offer
  end
end
OUTBOX = {}
check(provOffer ~= nil and PP.Booking.Request(provOffer) == true, "booking: request sent")
Flush()
local reqFields = FindSent("REQ", "Providermax")
check(reqFields ~= nil and reqFields[6] == "5000",
  "booking: REQ carries the fare exactly as seen")
local rideId = reqFields and reqFields[3]

Receive("1;ACC;" .. rideId, "Strangerstan")
check(PP.Booking.MyRide() ~= nil and PP.Booking.MyRide().phase == "OUTBOUND",
  "booking: an ACC from a non-counterparty is ignored (7.6)")

Receive("1;ACC;" .. rideId, "Providermax")
check(PP.Booking.MyRide() ~= nil and PP.Booking.MyRide().phase == "ACTIVE",
  "booking: the provider's ACC activates the ride")
check(PP.Booking.MyRide().acceptedAt == CLOCK,
  "booking: rider-side acceptance records the ride expiry clock")

ZONE = "Ironforge"
OUTBOX = {}
local tripsBeforeWrongZone = #PP.DB.trips
check(PP.Booking.ConfirmArrival() == false,
  "booking: wrong-zone arrival is rejected")
check(FindSent("ARR", "Providermax") == nil,
  "booking: wrong-zone confirmation sends no ARR")
check(PP.Booking.MyRide() ~= nil,
  "booking: wrong-zone confirmation keeps the active ride")
check(#PP.DB.trips == tripsBeforeWrongZone,
  "booking: wrong-zone confirmation logs no completed trip")

ZONE = "Stormwind City"
OUTBOX = {}
check(PP.Booking.ConfirmArrival() == true, "booking: arrival can be confirmed")
Flush()
check(FindSent("ARR", "Providermax") ~= nil, "booking: ARR sent to the provider")
check(PP.Booking.MyRide() == nil, "booking: the ride closes on arrival")
PP.Booking.RateLast(4)
check(PP.State.MyRatingFor("Providermax") == 4,
  "rating: stored locally and feeds R4")

-- A portal request is only possible while the rider is at the Mage's source.
local portalOffer = portalOffers[1]
ZONE = "Ironforge"
check(PP.Booking.Request(portalOffer) == false,
  "booking: portal requests are rejected when the rider is away from the Mage")
ZONE = "Stormwind City"
OUTBOX = {}
check(PP.Booking.Request(portalOffer) == true, "booking: co-located rider can request a portal")
Flush()
local portalReq = FindSent("REQ", "Stormwindmage")
check(portalReq ~= nil and portalReq[5] == portalRoute,
  "booking: portal request carries both source zone and destination")
if portalReq then
  Receive("1;ACC;" .. portalReq[3], "Stormwindmage")
  ZONE = "Ironforge"
  PP.Booking.OnZoneChanged()
  check(PP.Booking.MyRide() ~= nil and PP.Booking.MyRide().phase == "ACTIVE",
    "booking: leaving the source after portal acceptance does not cancel the ride")
  check(PP.Booking.ConfirmArrival() == true,
    "booking: portal ride completes at its capital destination")
end
ZONE = "Stormwind City"
Receive("2;ADV;PORTAL;portal:ironforge:Ironforge;2500;OPEN;" .. CLOCK,
  "Stormwindmage")
portalOffers = PP.Discovery.ListFor("PORTAL", "ironforge")
check(#portalOffers == 1 and portalOffers[1].origin == "zone:Ironforge",
  "discovery: a provider's newest source location replaces stale route listings")

OUTBOX = {}
check(PP.Booking.Request(legacyOffer[1]) == true,
  "booking: previous-protocol summon offers remain requestable")
Flush()
local legacyReq = FindSent("REQ", "Legacywarlock")
check(legacyReq ~= nil and legacyReq[1] == "1",
  "booking: requests to previous-protocol offers use the matching wire version")
if legacyReq then
  ReceiveLegacy("1;ACC;" .. legacyReq[3], "Legacywarlock")
  check(PP.Booking.MyRide() ~= nil and PP.Booking.MyRide().phase == "ACTIVE",
    "booking: previous-protocol responses are accepted")
  PP.Booking.CancelMine(0)
end

-- Decline marks a let-down on this rider's client only.
OUTBOX = {}
check(PP.Booking.Request({
  provider = "Busybea", service = "SUMMON", dest = "zone:Tanaris",
  fare = 100, state = "BUSY", confidence = 0,
}) == false, "booking: busy offers cannot be requested")
PP.Booking.Request({
  provider = "Decliner", service = "SUMMON", dest = "zone:Tanaris",
  fare = 100, state = "OPEN", confidence = 0,
})
Flush()
local decReq = FindSent("REQ", "Decliner")
Receive("1;DEC;" .. decReq[3], "Decliner")
check(PP.Booking.MyRide() == nil and PP.State.IsLetDown("Decliner"),
  "booking: a decline ends the ride and records my let-down (R5)")

-- Silence for 60 seconds is also a let-down.
OUTBOX = {}
PP.Booking.Request({
  provider = "Slowpoke", service = "SUMMON", dest = "zone:Tanaris",
  fare = 100, state = "OPEN", confidence = 0,
})
PP.Booking.MyRide().sentAt = PP.Booking.MyRide().sentAt - (PP.ANSWER_TIMEOUT + 1)
PP.Booking.Tick()
check(PP.Booking.MyRide() == nil and PP.State.IsLetDown("Slowpoke"),
  "booking: 60 s of silence ends the ride and records my let-down (R5)")

-- A cancel is never a let-down.
OUTBOX = {}
PP.Booking.Request({
  provider = "Politepaz", service = "SUMMON", dest = "zone:Tanaris",
  fare = 100, state = "OPEN", confidence = 0,
})
Flush()
local canReq = FindSent("REQ", "Politepaz")
Receive("1;CAN;" .. canReq[3] .. ";1", "Politepaz")
check(PP.Booking.MyRide() == nil and not PP.State.IsLetDown("Politepaz"),
  "booking: a provider cancel is never penalized (5.5)")

-- An accepted ride retains a real expiry clock and records an uncompleted trip.
OUTBOX = {}
PP.Booking.Request({
  provider = "Expiryrider", service = "SUMMON", dest = "zone:Tanaris",
  fare = 100, state = "OPEN", confidence = 0,
})
Flush()
local expiryReq = FindSent("REQ", "Expiryrider")
Receive("1;ACC;" .. expiryReq[3], "Expiryrider")
PP.Booking.MyRide().acceptedAt = CLOCK - (PP.RIDE_EXPIRY + 1)
PP.Booking.Tick()
check(PP.Booking.MyRide() == nil,
  "booking: rider-side accepted rides expire after 20 minutes")
check(PP.DB.trips[#PP.DB.trips].result == "UNCOMPLETED",
  "booking: rider-side expiry records an uncompleted trip")

-- ---------------------------------------------------------------------------
-- Booking, provider side: request in, accept out, arrival in, trip logged
-- ---------------------------------------------------------------------------

ZONE = ""
check(PP.State.SetOffer("PORTAL", "ironforge", 2500) == false,
  "provider: a portal offer cannot be saved without a current source zone")
ZONE = "Stormwind City"
check(PP.State.SetOffer("PORTAL", "ironforge", 2500),
  "provider: a Mage portal offer can be saved for a supported destination")
PP.DB.myOffer.origin = ""
PP.State.Init()
check(PP.DB.myOffer.origin == "zone:Stormwind City",
  "state: legacy portal offers are migrated to the Mage's current source zone")
PP.State.SetOfferState("OPEN")
OUTBOX = {}
PP.Discovery.Advertise()
Flush()
local portalAdvert = FindSent("ADV")
check(portalAdvert ~= nil and portalAdvert[1] == "2"
  and portalAdvert[4] == portalRoute,
  "discovery: portal advertisements use protocol v2 and include their source zone")
PP.State.SetOfferState("BUSY")
Receive("1;REQ;busyRide;PORTAL;portal:ironforge:Stormwind City;2500", "Riderbusy")
check(PP.Booking.incoming["busyRide"] == nil,
  "provider: busy offers do not accept new bookings")
PP.State.SetOfferState("OPEN")
Receive("1;REQ;wrongSummonZone;SUMMON;zone:Westfall;100", "Riderwest")
check(PP.Booking.incoming["wrongSummonZone"] == nil,
  "provider: a Warlock ignores a summon request for another zone")

Receive("1;REQ;ride98;PORTAL;portal:ironforge:Stormwind City;2500", "Earlyrider")
Receive("1;ARR;ride98", "Earlyrider")
check(PP.Booking.incoming["ride98"] ~= nil,
  "provider: arrival is ignored before the booking is accepted")

Receive("1;REQ;ride99;PORTAL;portal:ironforge:Stormwind City;2500", "Ridersue")
check(PP.Booking.incoming["ride99"] ~= nil, "provider: a REQ lands in the incoming queue")
OUTBOX = {}
PP.Booking.Accept("ride99")
Flush()
check(FindSent("ACC", "Ridersue") ~= nil, "provider: accepting sends ACC")
check(PP.Booking.incoming["ride99"].acceptedAt == CLOCK,
  "provider: acceptance records the ride expiry clock")
Receive("1;ARR;ride99", "Ridersue")
check(PP.Booking.incoming["ride99"] == nil, "provider: arrival closes the booking")
local lastTrip = PP.DB.trips[#PP.DB.trips]
check(lastTrip ~= nil and lastTrip.name == "Ridersue" and lastTrip.result == "COMPLETED",
  "provider: the completed trip is in my local trip log")
Receive("1;REQ;wrongPortalOrigin;PORTAL;portal:ironforge:Westfall;2500",
  "Riderwrongplace")
check(PP.Booking.incoming["wrongPortalOrigin"] == nil,
  "provider: portal requests must match the Mage's advertised source zone")
Receive("1;REQ;movingMage;PORTAL;portal:ironforge:Stormwind City;2500", "Ridermoving")
ZONE = "Ironforge"
PP.Booking.Accept("movingMage")
check(PP.Booking.incoming["movingMage"] == nil,
  "provider: a Mage cannot accept a portal booking after leaving its source zone")
PP.Discovery.OnZoneChanged()
check(PP.DB.myOffer.state == "CLOSED",
  "provider: a Mage's portal offer closes after a source-zone change")
ZONE = "Stormwind City"

PP.State.SetOffer("SUMMON", "zone:Stormwind City", 100)
PP.State.SetOfferState("OPEN")
Receive("1;REQ;rideTimeout;SUMMON;zone:Stormwind City;100", "Timeoutrider")
PP.Booking.incoming["rideTimeout"].receivedAt = CLOCK - (PP.ANSWER_TIMEOUT + 1)
PP.Booking.Tick()
check(PP.Booking.incoming["rideTimeout"] == nil,
  "provider: unanswered inbound requests expire after 60 seconds")

PP.State.SetOffer("PORTAL", "ironforge", 2500)
PP.State.SetOfferState("OPEN")
Receive("1;REQ;rideProviderExpiry;PORTAL;portal:ironforge:Stormwind City;2500", "Expiryprov")
PP.Booking.Accept("rideProviderExpiry")
PP.Booking.incoming["rideProviderExpiry"].acceptedAt =
  CLOCK - (PP.RIDE_EXPIRY + 1)
PP.Booking.Tick()
check(PP.Booking.incoming["rideProviderExpiry"] == nil,
  "provider: accepted rides expire after 20 minutes")
check(PP.DB.trips[#PP.DB.trips].result == "UNCOMPLETED",
  "provider: accepted ride expiry records an uncompleted trip")

-- ---------------------------------------------------------------------------
-- Fares: zero is legal, and a saved fare is never rewritten (T3)
-- ---------------------------------------------------------------------------

PP.State.SetOffer("SUMMON", "zone:Stormwind City", 0)
PP.State.SetOfferState("OPEN")
Flush() -- drain any queued messages into the old OUTBOX before resetting it
OUTBOX = {}
PP.Discovery.Advertise()
Flush()
local advFields = FindSent("ADV")
check(advFields ~= nil and advFields[5] == "0" and advFields[6] == "OPEN",
  "fares: a 0-copper offer advertises as 0")
PP.State.Init() -- a "relog": structure is refilled, values are not touched
check(PP.DB.myOffer.fare == 0, "fares: Init never rewrites a saved fare (T3)")
check(PP.State.SetOffer("PORTAL", "zone:Westfall", 10) == false,
  "fares: portal offers cannot save an arbitrary summon zone")
check(PP.State.SetOffer("SUMMON", "zone:Westfall", 10) == false,
  "destinations: Warlocks cannot save an offer for a different zone")

PP.State.SetOffer("SUMMON", "zone:Stormwind City", 0)
PP.State.SetOfferState("OPEN")
ReceiveLegacy("1;REQ;legacyIncoming;SUMMON;zone:Stormwind City;0", "Oldrider")
check(PP.Booking.incoming["legacyIncoming"] ~= nil,
  "booking: previous-protocol summon requests are accepted")
OUTBOX = {}
PP.Booking.Accept("legacyIncoming")
Flush()
local legacyAccept = FindSent("ACC", "Oldrider")
check(legacyAccept ~= nil and legacyAccept[1] == "1",
  "booking: provider replies preserve the previous protocol version")
ReceiveLegacy("1;ARR;legacyIncoming", "Oldrider")
check(PP.Booking.incoming["legacyIncoming"] == nil,
  "booking: previous-protocol arrival confirmations are honored")
OUTBOX = {}
Receive("1;REQ;oldZoneRide;SUMMON;zone:Stormwind City;0", "Riderold")
check(PP.Booking.incoming["oldZoneRide"] ~= nil,
  "destinations: a Warlock accepts requests for the current offered zone")
ZONE = "Ironforge"
PP.Booking.OnZoneChanged()
PP.Discovery.OnZoneChanged()
Flush()
local closedSummon = FindSent("ADV")
check(closedSummon ~= nil and closedSummon[4] == "zone:Stormwind City"
  and closedSummon[6] == "CLOSED" and PP.DB.myOffer.state == "CLOSED",
  "destinations: moving zones withdraws and closes an open summon offer")
check(PP.Booking.incoming["oldZoneRide"] == nil,
  "destinations: moving zones cancels pending summons for the old location")
ZONE = "Stormwind City"

-- Fare and state writes reject malformed values rather than persisting them.
check(PP.State.SetOffer("SUMMON", "zone:Stormwind City", -1) == false,
  "fares: negative fares are rejected")
check(PP.State.SetOffer("SUMMON", "zone:Stormwind City", 1.5) == false,
  "fares: fractional copper fares are rejected")
check(PP.State.SetOffer("SUMMON", "zone:Stormwind City", math.huge) == false,
  "fares: non-finite copper fares are rejected")
check(PP.State.SetOfferState("UNKNOWN") == false,
  "availability: unknown states are rejected")

-- Malformed provider requests are ignored before entering the queue.
PP.State.SetOffer("SUMMON", "zone:Stormwind City", 0)
PP.State.SetOfferState("OPEN")
OUTBOX = {}
Receive("1;REQ;badride;SUMMON;zone:Stormwind City;-25", "Badfare")
check(PP.Booking.incoming["badride"] == nil,
  "booking: malformed negative fares do not enter the provider queue")
Receive("1;REQ;fractionride;SUMMON;zone:Stormwind City;12.5", "Badfare")
check(PP.Booking.incoming["fractionride"] == nil,
  "booking: fractional copper fares do not enter the provider queue")

-- ---------------------------------------------------------------------------
-- Version news: believed only in aggregate (7.7)
-- ---------------------------------------------------------------------------

local malformedBefore = PP.Transport.Diagnostics.malformed
PP.Transport.Receive(nil, "WHISPER", "Badpayload")
PP.Transport.Receive("not-a-protocol-envelope", "WHISPER", "Badpayload")
PP.Transport.Receive("1;ACC", "WHISPER", "Badpayload")
PP.Transport.Receive("1;REQ;badride;SUMMON;stormwind;-25", "WHISPER", "Badpayload")
PP.Transport.Receive("1;ACC;ride;unexpected-extra", "WHISPER", "Badpayload")
PP.Transport.Receive("1.0;ACC;ride", "WHISPER", "Badpayload")
check(PP.Transport.Diagnostics.malformed == malformedBefore + 6,
  "transport: malformed inbound payloads are retained as local diagnostics")
local malformedAfter = PP.Transport.Diagnostics.malformed
PP.Transport.Receive("1;CAN;optionalreason", "WHISPER", "Badpayload")
check(PP.Transport.Diagnostics.malformed == malformedAfter,
  "transport: cancel reason remains optional")

local droppedBefore = PP.Transport.Diagnostics.dropped
check(PP.Transport.Send(string.rep("x", 251), "GUILD") == false
  and PP.Transport.Diagnostics.lastDrop == "payload-too-large"
  and PP.Transport.Diagnostics.dropped == droppedBefore + 1,
  "transport: oversized sends are rejected with a typed local refusal")

local queuedBefore = PP.Transport.Queued()
for i = 1, 101 - queuedBefore do
  PP.Transport.Send("1;TEST;" .. i, "GUILD")
end
check(PP.Transport.Queued() == 100
  and PP.Transport.Diagnostics.lastDrop == "queue-full"
  and PP.Transport.Diagnostics.dropped == droppedBefore + 2,
  "transport: outbound queue capacity is bounded and queue overflow is retained")

PP.Version.Note("Dfour", "1.2.-1")
PP.Version.Note("Efive", "1.2.3.4")
PP.Version.Note("Fsix", "x.2.3")
check(PP.DB.versionReports["1.2.-1"] == nil
  and PP.DB.versionReports["1.2.3.4"] == nil
  and PP.DB.versionReports["x.2.3"] == nil,
  "version: malformed semver reports are rejected")

PP.Version.Note("Aone", "0.4.0")
PP.Version.Note("Btwo", "0.4.0")
check(PP.DB.versionNoticeDay == 0, "version: two reports are not believed")
PP.Version.Note("Cthree", "0.4.0")
check(PP.DB.versionNoticeDay == math.floor(CLOCK / 86400),
  "version: three distinct reporters trigger the one-line notice")
local noticeSeen = false
for _, line in ipairs(LOG) do
  if string.find(line, "newer PortalPool", 1, true) then
    noticeSeen = true
  end
end
check(noticeSeen, "version: the notice is a single dismissible chat line")

-- ---------------------------------------------------------------------------
-- Bridge (SPEC 7.9-7.15): the Wuber-network adapter. This whole section is
-- guarded so that deleting Net/Bridge.lua (and its FILES line above)
-- leaves the suite above untouched and green -- the module is cuttable
-- by construction and nothing else in the addon references it.
-- ---------------------------------------------------------------------------

if PP.Bridge then
  -- Channel and faction stubs for the walk (BRIDGE.md 1.2).
  local JOINED_CHANS = {}
  UnitFactionGroup = function()
    return "Horde"
  end
  GetRealmName = function()
    return "Test Realm"
  end
  JoinChannelByName = function(name)
    JOINED_CHANS[name] = true
  end
  LeaveChannelByName = function(name)
    JOINED_CHANS[name] = nil
  end
  GetChannelName = function(name)
    if JOINED_CHANS[name] then
      return 7, name
    end
    return 0
  end

  local function BReceive(payload, chatType, sender)
    PP.Bridge.Receive(payload, chatType, sender)
  end
  local function BFlush(n)
    for _ = 1, (n or 12) do
      PP.Bridge.Tick(1)
    end
  end
  local function BFind(kind, target)
    for _, msg in ipairs(OUTBOX) do
      if msg.prefix == "WUBER" then
        local parts = PP.Split(msg.payload, "~")
        if parts[1] == kind and (target == nil or msg.target == target) then
          return parts, msg
        end
      end
    end
    return nil
  end
  local function BCount(kind)
    local n = 0
    for _, msg in ipairs(OUTBOX) do
      if msg.prefix == "WUBER" and PP.Split(msg.payload, "~")[1] == kind then
        n = n + 1
      end
    end
    return n
  end
  local function BBarrensOffer(provider)
    for _, offer in ipairs(PP.Discovery.ListFor("SUMMON", "zone:The Barrens")) do
      if offer.provider == provider then
        return offer
      end
    end
    return nil
  end
  -- Build a D advert from a field table (dossier field numbers), with
  -- the F1 full-advert defaults; trailing empty fields are omitted, as
  -- the wire permits.
  local function BuildD(over)
    local f = {}
    for i = 1, 35 do
      f[i] = ""
    end
    f[1] = "Ratchet"
    f[2] = "1456"
    f[3] = "512"
    f[4] = "487"
    f[5] = "10000"
    f[7] = "open"
    f[10] = "H"
    f[11] = "4.2.0"
    if over then
      for k, v in pairs(over) do
        f[k] = v
      end
    end
    local last = 35
    while last > 1 and f[last] == "" do
      last = last - 1
    end
    local parts = { "D", "1" }
    for i = 1, last do
      parts[#parts + 1] = f[i]
    end
    return table.concat(parts, "~")
  end

  check(PP.Bridge.Enabled() == true, "bridge: on by default (7.15)")
  check(PP.Bridge.WalkName(1) == "WuberRideH"
    and PP.Bridge.WalkName(13) == "WuberRideH2",
    "bridge: walk names follow the documented ladder (1.2)")

  -- (a) Valid adverts become ordinary offers, fares exact, 0 included.
  -- Fixtures F1, F2, F3 from BRIDGE.md section 9, verbatim.
  BReceive("D~1~Ratchet~1456~512~487~10000~~open~1~5~H~4.2.0~star~2~1~CAMWOW EU5 Realm 5 PvE~1~~~1~~120~37~Back in 5~~~5234567~1~~B~~~B6939",
    "CHANNEL", "Bea Stone")
  local beaOffer = BBarrensOffer("Bea Stone")
  check(beaOffer ~= nil and beaOffer.fare == 10000 and beaOffer.confidence == 0,
    "bridge: a full advert (F1) becomes a first-hand offer at the exact fare")
  BReceive("D~1~Ratchet~1456~512~487~5000~~open", "CHANNEL", "Cy Vale")
  local cyOffer = BBarrensOffer("Cy Vale")
  check(cyOffer ~= nil and cyOffer.fare == 5000,
    "bridge: a minimal advert (F2) is kept at 5000, no floor applied by us")
  BReceive("D~1~Ratchet~1456~512~487~0~~open~~~~2.9.31", "CHANNEL", "Wren Ash")
  local wrenOffer = BBarrensOffer("Wren Ash")
  check(wrenOffer ~= nil and wrenOffer.fare == 0,
    "bridge: a free Wyft-dialect advert (F3) becomes a 0-copper offer")

  -- The order number is honoured: an overtaken copy is stale (4.1).
  BReceive(BuildD({ [26] = "100" }), "CHANNEL", "Olga Renn")
  BReceive(BuildD({ [26] = "99", [5] = "1" }), "CHANNEL", "Olga Renn")
  local olgaOffer = BBarrensOffer("Olga Renn")
  check(olgaOffer ~= nil and olgaOffer.fare == 10000,
    "bridge: an advert overtaken by a later order number is dropped as stale")

  -- (b) Malformed traffic is dropped and counted, never acted on.
  local malformedB = PP.Bridge.Diagnostics.malformed
  local droppedB = PP.Bridge.Diagnostics.dropped
  BReceive("D~2~Ratchet~1456~512~487~10000~~open", "CHANNEL", "Proto Pete")
  check(BBarrensOffer("Proto Pete") == nil
    and PP.Bridge.Diagnostics.dropped == droppedB + 1,
    "bridge: a newer protocol number is dropped, never errored on (1.1)")
  BReceive("D~1~" .. string.rep("x", 300), "CHANNEL", "Proto Pete")
  check(PP.Bridge.Diagnostics.malformed == malformedB + 1,
    "bridge: an oversized frame is malformed and dropped")
  BReceive(BuildD({ [5] = "abc" }), "CHANNEL", "Bad Price")
  check(BBarrensOffer("Bad Price") == nil
    and PP.Bridge.Diagnostics.malformed == malformedB + 2,
    "bridge: a non-numeric fare is malformed and creates no offer")
  BReceive(BuildD({ [10] = "X" }), "CHANNEL", "Bad Faction")
  check(BBarrensOffer("Bad Faction") == nil
    and PP.Bridge.Diagnostics.malformed == malformedB + 3,
    "bridge: a garbled faction field is malformed")
  BReceive(BuildD({ [10] = "A" }), "CHANNEL", "Other Faction")
  check(BBarrensOffer("Other Faction") == nil,
    "bridge: an advert for the other faction is not translated")
  local unmappedB = PP.Bridge.Diagnostics.unmapped
  BReceive(BuildD({ [1] = "Nowhereville" }), "CHANNEL", "Lost Larry")
  check(BBarrensOffer("Lost Larry") == nil
    and PP.Bridge.Diagnostics.unmapped == unmappedB + 1,
    "bridge: an unmapped place name is dropped and counted, never guessed")

  -- Route rules (1.7): adverts do not count from guild chat; booking
  -- kinds count only by whisper.
  local droppedR = PP.Bridge.Diagnostics.dropped
  BReceive(BuildD(), "GUILD", "Guild Gary")
  check(BBarrensOffer("Guild Gary") == nil
    and PP.Bridge.Diagnostics.dropped == droppedR + 1,
    "bridge: an advert arriving on guild chat is dropped")
  BReceive("R~1~AbCdEf~Ratchet~10000", "CHANNEL", "Rob Fen")
  check(PP.Bridge.incoming["AbCdEf"] == nil
    and PP.Bridge.Diagnostics.dropped == droppedR + 2,
    "bridge: a booking request on a channel is dropped (whisper only)")

  -- A sign-off removes the driver (F4).
  BReceive(BuildD(), "CHANNEL", "Dee Lark")
  check(BBarrensOffer("Dee Lark") ~= nil, "bridge: advert heard before sign-off")
  BReceive("X~1", "CHANNEL", "Dee Lark")
  check(BBarrensOffer("Dee Lark") == nil,
    "bridge: a sign-off (F4) withdraws the offer")

  -- Gossip (F9) suggests names and nothing more: no offers, no contact.
  OUTBOX = {}
  BReceive("K~1~Bea Stone:4~Cy Vale~Dee Lark:12", "WHISPER", "Gossip Gary")
  BFlush(6)
  local gossiped = BBarrensOffer("Dee Lark") ~= nil
  local contactedGossip = false
  for _, msg in ipairs(OUTBOX) do
    if msg.prefix == "WUBER" and msg.channel == "WHISPER"
      and (msg.target == "Bea Stone" or msg.target == "Cy Vale"
        or msg.target == "Dee Lark") then
      contactedGossip = true
    end
  end
  check(not gossiped and not contactedGossip,
    "bridge: gossip creates no offers and contacts nobody (4.4)")

  -- (c) The poison is dropped by construction (BRIDGE.md 7).
  local ignoredB = PP.Bridge.Diagnostics.ignored
  BReceive("VG~1~2~a91f~12345.abcdefghij~klmnopqrstuv", "WHISPER", "Vig Vic")
  check(BBarrensOffer("Vig Vic") == nil
    and PP.Bridge.Diagnostics.ignored == ignoredB + 1,
    "bridge: a VIG proof (F13) is dropped on sight")
  BReceive(BuildD({ [25] = "1", [34] = "1", [5] = "7000" }),
    "CHANNEL", "Claim Clara")
  local claraOffer = BBarrensOffer("Claim Clara")
  check(claraOffer ~= nil and claraOffer.fare == 7000,
    "bridge: VIG claim flags on an advert are ignored; the summon content stands")
  local noticeDayB = PP.DB.versionNoticeDay
  BReceive(BuildD({ [11] = "9.9.9" }), "CHANNEL", "Hype Hank")
  check(PP.DB.versionReports["9.9.9"] == nil
    and PP.DB.versionNoticeDay == noticeDayB,
    "bridge: version fields on the bridge wire are never acted on (7.14)")

  -- (e) My own advert: documented field layout, exact fare, order
  -- number present and increasing. (My offer here is the Stormwind
  -- summon at 0 copper left open by the fares section.)
  OUTBOX = {}
  PP.Bridge.SendAdvert()
  BFlush(4)
  local myAdv = BFind("D")
  check(myAdv ~= nil and myAdv[3] == "Stormwind City" and myAdv[7] == "0"
    and myAdv[9] == "open",
    "bridge: my advert names my place and carries my fare exactly (0 included)")
  check(myAdv ~= nil and tonumber(myAdv[28]) ~= nil and myAdv[29] == "1",
    "bridge: my advert carries an order number and my channel place")
  local firstOrder = myAdv and tonumber(myAdv[28])
  PP.Bridge.SendAdvert()
  BFlush(4)
  local secondAdv = nil
  for _, msg in ipairs(OUTBOX) do
    if msg.prefix == "WUBER" and PP.Split(msg.payload, "~")[1] == "D" then
      secondAdv = PP.Split(msg.payload, "~")
    end
  end
  check(secondAdv ~= nil and firstOrder ~= nil
    and tonumber(secondAdv[28]) > firstOrder,
    "bridge: order numbers increase per advert (4.1)")
  -- Closing my offer signs off the walk with a bare X~1 (F4 shape).
  OUTBOX = {}
  PP.State.SetOfferState("CLOSED")
  BFlush(4)
  local signoff, signoffMsg = BFind("X")
  check(signoff ~= nil and signoffMsg.payload == "X~1",
    "bridge: closing my offer sends the bare sign-off")

  -- A question is answered with my advert by whisper; the VIG-proof
  -- request riding on it (F7) is dropped with the rest of the claims.
  PP.State.SetOffer("SUMMON", "zone:Stormwind City", 5000)
  PP.State.SetOfferState("OPEN")
  OUTBOX = {}
  BReceive("Q~1~1~~~~~~4.2.0~a1b2~B6939~~1", "WHISPER", "Quiz Quinn")
  BFlush(4)
  check(BFind("D", "Quiz Quinn") ~= nil
    and PP.DB.versionReports["4.2.0"] == nil,
    "bridge: a question (F7) is answered; its proof request is ignored")
  PP.State.SetOfferState("CLOSED")
  BFlush(2)

  -- The channel budget: at most 6 channel messages per rolling minute
  -- (1.6). Seven questions are queued; six go, the seventh waits out
  -- the window.
  PP.Bridge.Tick(61) -- let earlier channel stamps age out of the window
  OUTBOX = {}
  for _ = 1, 7 do
    PP.Bridge.AskChannel()
  end
  PP.Bridge.Tick(0)
  PP.Bridge.Tick(1)
  PP.Bridge.Tick(1)
  PP.Bridge.Tick(1)
  check(BCount("Q") == 6 and PP.Bridge.Queued() == 1,
    "bridge: the channel budget holds the seventh message in the minute")
  PP.Bridge.Tick(61)
  check(BCount("Q") == 7 and PP.Bridge.Queued() == 0,
    "bridge: the held message goes once the window rolls")

  -- (f) A full booking round trip against a scripted peer (F10 shapes),
  -- rider side first. Bea Stone's F1 advert above is the entry point.
  OUTBOX = {}
  check(PP.Bridge.Request("Bea Stone") == true, "bridge: request starts")
  BFlush(4)
  local rParts = BFind("R", "Bea Stone")
  check(rParts ~= nil and rParts[4] == "Ratchet" and rParts[5] == "10000",
    "bridge: R repeats the destination exactly as advertised, at the exact fare")
  local rideId = rParts and rParts[3]
  BReceive("A~1~" .. rideId .. "~10000~240", "WHISPER", "Bea Stone")
  check(PP.Bridge.MyRide() ~= nil and PP.Bridge.MyRide().phase == "ACTIVE",
    "bridge: the driver's A activates the ride")
  BReceive("S~1~" .. rideId .. "~invited~Bea Stone", "WHISPER", "Bea Stone")
  BReceive("P~1~" .. rideId .. "~2~300", "WHISPER", "Bea Stone")
  BReceive("S~1~" .. rideId .. "~summoning~Bea Stone", "WHISPER", "Bea Stone")
  check(PP.Bridge.MyRide().stage == "summoning",
    "bridge: stages move the ride forward")
  OUTBOX = {}
  check(PP.Bridge.NotifySummonAccepted() == true, "bridge: summon taken")
  BFlush(4)
  check(BFind("Y", "Bea Stone") ~= nil, "bridge: Y reports the taken summon")
  ZONE = "The Barrens"
  OUTBOX = {}
  check(PP.Bridge.ConfirmArrival() == true, "bridge: arrival can be confirmed")
  BFlush(4)
  check(BFind("L", "Bea Stone") ~= nil, "bridge: L reports the landing")
  BReceive("S~1~" .. rideId .. "~arrived~Bea Stone", "WHISPER", "Bea Stone")
  BReceive("S~1~" .. rideId .. "~paid~Bea Stone", "WHISPER", "Bea Stone")
  check(PP.Bridge.MyRide() == nil, "bridge: the paid stage closes the ride")
  local bridgeTrip = PP.DB.trips[#PP.DB.trips]
  check(bridgeTrip ~= nil and bridgeTrip.name == "Bea Stone"
    and bridgeTrip.fare == 10000 and bridgeTrip.result == "COMPLETED",
    "bridge: the completed trip is in my local trip log (7.13)")
  OUTBOX = {}
  PP.Bridge.RateLast(5)
  BFlush(4)
  local tParts = BFind("T", "Bea Stone")
  check(tParts ~= nil and tParts[3] == rideId and tParts[4] == "5"
    and PP.State.MyRatingFor("Bea Stone") == 5,
    "bridge: rating is stored locally and sent on the wire (T)")
  ZONE = "Stormwind City"

  -- An accept naming more than the advertised fare is rejected with a
  -- cancel (4.5); the fare confirmed is the fare owed.
  OUTBOX = {}
  PP.Bridge.Request("Bea Stone")
  BFlush(4)
  local r2 = BFind("R", "Bea Stone")
  BReceive("A~1~" .. r2[3] .. "~20000~240", "WHISPER", "Bea Stone")
  BFlush(4)
  check(PP.Bridge.MyRide() == nil and BFind("C", "Bea Stone") ~= nil,
    "bridge: an over-fare accept is rejected and the ride cancelled")

  -- A decline is a let-down on this client only (R5), as natively.
  OUTBOX = {}
  PP.Bridge.Request("Bea Stone")
  BFlush(4)
  local r3 = BFind("R", "Bea Stone")
  BReceive("N~1~" .. r3[3] .. "~price", "WHISPER", "Bea Stone")
  check(PP.Bridge.MyRide() == nil and PP.State.IsLetDown("Bea Stone"),
    "bridge: a decline ends the ride and records my let-down (R5)")

  -- Driver side: an incoming request waits for the player's own accept
  -- -- nothing is answered automatically (SPEC 5.3, 7.13).
  ZONE = "The Barrens"
  PP.State.SetOffer("SUMMON", "zone:The Barrens", 10000)
  PP.State.SetOfferState("OPEN")
  OUTBOX = {}
  BReceive("R~1~xKqPzA~Ratchet~10000~1~12~4.2.0", "WHISPER", "Rob Fen")
  BFlush(4)
  check(PP.Bridge.incoming["xKqPzA"] ~= nil and BFind("A", "Rob Fen") == nil,
    "bridge: an incoming request is NOT auto-accepted")
  PP.Bridge.Accept("xKqPzA")
  BFlush(4)
  local aParts = BFind("A", "Rob Fen")
  check(aParts ~= nil and aParts[4] == "10000",
    "bridge: my accept sends A at the ride's fare")
  BReceive("Y~1~xKqPzA", "WHISPER", "Rob Fen")
  BReceive("L~1~xKqPzA", "WHISPER", "Rob Fen")
  local driverTrip = PP.DB.trips[#PP.DB.trips]
  check(driverTrip ~= nil and driverTrip.name == "Rob Fen"
    and driverTrip.result == "COMPLETED",
    "bridge: a rider's landing logs the trip on the driver's side too")
  PP.Bridge.SendStage("xKqPzA", "done")
  BFlush(4)
  local sParts = BFind("S", "Rob Fen")
  check(sParts ~= nil and sParts[4] == "done"
    and PP.Bridge.incoming["xKqPzA"] == nil,
    "bridge: the done stage closes the driver's ride")
  -- A decline by hand, and the wire's 30-second auto-decline.
  BReceive("R~1~AbCdEf~Ratchet~10000~0~~4.2.0", "WHISPER", "Rob Fen")
  PP.Bridge.Decline("AbCdEf")
  BFlush(4)
  local nParts = BFind("N", "Rob Fen")
  check(nParts ~= nil and nParts[4] == "busy",
    "bridge: declining sends N with a documented reason")
  OUTBOX = {}
  BReceive("R~1~QwErTy~Ratchet~10000", "WHISPER", "Rob Fen")
  PP.Bridge.incoming["QwErTy"].receivedAt = CLOCK - (30 + 1)
  PP.Bridge.Tick(0)
  BFlush(4)
  local autoN = BFind("N", "Rob Fen")
  check(autoN ~= nil and autoN[4] == "busy"
    and PP.Bridge.incoming["QwErTy"] == nil,
    "bridge: an unanswered request is declined N busy at 30 s (wire flow)")
  PP.State.SetOfferState("CLOSED")
  BFlush(2)
  ZONE = "Stormwind City"

  -- (d) The switch: off means total silence -- nothing processed,
  -- nothing sent, no requests started.
  PP.Bridge.SetEnabled(false)
  check(PP.Bridge.Enabled() == false, "bridge: the switch turns it off")
  OUTBOX = {}
  BReceive(BuildD(), "CHANNEL", "New Ned")
  check(BBarrensOffer("New Ned") == nil,
    "bridge: while off, adverts are not even processed")
  PP.State.SetOffer("SUMMON", "zone:Stormwind City", 0)
  PP.State.SetOfferState("OPEN")
  check(PP.Bridge.SendAdvert() == false
    and PP.Bridge.Request("Bea Stone") == false,
    "bridge: while off, nothing can be queued or requested")
  BFlush(4)
  local anyBridgeSend = false
  for _, msg in ipairs(OUTBOX) do
    if msg.prefix == "WUBER" then
      anyBridgeSend = true
    end
  end
  check(not anyBridgeSend, "bridge: while off, the wire stays silent")
  PP.Bridge.SetEnabled(true)
  check(PP.Bridge.Enabled() == true, "bridge: the switch turns it back on")
  PP.State.SetOfferState("CLOSED")
else
  io.write("skip - bridge section (module not loaded)\n")
end

-- ---------------------------------------------------------------------------

io.write(failures == 0 and "\nALL CHECKS PASSED\n" or "\n" .. failures .. " CHECK(S) FAILED\n")
os.exit(failures == 0 and 0 or 1)
