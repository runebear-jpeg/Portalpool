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
  "Net/Booking.lua", "Net/Version.lua",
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

local function Receive(payload, sender)
  PP.Transport.Receive(payload, "WHISPER", sender)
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

Receive("1;ADV;SUMMON;stormwind;5000;OPEN;" .. CLOCK, "Providermax")
local offers = PP.Discovery.ListFor("SUMMON", "stormwind")
check(#offers == 1 and offers[1].provider == "Providermax" and offers[1].confidence == 0,
  "discovery: a provider's own advert is first-hand")

Receive("1;GSP;Farfred;SUMMON;stormwind;4000;OPEN;" .. CLOCK, "Gossiper")
offers = PP.Discovery.ListFor("SUMMON", "stormwind")
local farfred
for _, offer in ipairs(offers) do
  if offer.provider == "Farfred" then
    farfred = offer
  end
end
check(farfred ~= nil and farfred.confidence == 1,
  "discovery: a gossiped offer is second-hand")

Receive("1;GSP;Gossiper;SUMMON;stormwind;4000;OPEN;" .. CLOCK, "Gossiper")
offers = PP.Discovery.ListFor("SUMMON", "stormwind")
local selfGossip = false
for _, offer in ipairs(offers) do
  if offer.provider == "Gossiper" then
    selfGossip = true
  end
end
check(not selfGossip, "discovery: gossip naming its own sender is ignored (7.8)")

Receive("1;ADV;SUMMON;stormwind;5000;CLOSED;" .. CLOCK, "Providermax")
offers = PP.Discovery.ListFor("SUMMON", "stormwind")
local provGone = true
for _, offer in ipairs(offers) do
  if offer.provider == "Providermax" then
    provGone = false
  end
end
check(provGone, "discovery: a CLOSED advert withdraws the offer")

PP.State.Block("Farfred")
offers = PP.Discovery.ListFor("SUMMON", "stormwind")
check(#offers == 0, "discovery: my blocklist hides offers in my list only")
PP.State.Unblock("Farfred")

-- ---------------------------------------------------------------------------
-- Booking, rider side: request, stranger interference, accept, arrive, rate
-- ---------------------------------------------------------------------------

Receive("1;ADV;SUMMON;stormwind;5000;OPEN;" .. CLOCK, "Providermax")
offers = PP.Discovery.ListFor("SUMMON", "stormwind")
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

-- Decline marks a let-down on this rider's client only.
OUTBOX = {}
PP.Booking.Request({
  provider = "Decliner", service = "SUMMON", dest = "gadgetzan",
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
  provider = "Slowpoke", service = "SUMMON", dest = "gadgetzan",
  fare = 100, state = "OPEN", confidence = 0,
})
PP.Booking.MyRide().sentAt = PP.Booking.MyRide().sentAt - (PP.ANSWER_TIMEOUT + 1)
PP.Booking.Tick()
check(PP.Booking.MyRide() == nil and PP.State.IsLetDown("Slowpoke"),
  "booking: 60 s of silence ends the ride and records my let-down (R5)")

-- A cancel is never a let-down.
OUTBOX = {}
PP.Booking.Request({
  provider = "Politepaz", service = "SUMMON", dest = "gadgetzan",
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
  provider = "Expiryrider", service = "SUMMON", dest = "gadgetzan",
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

Receive("1;REQ;ride98;PORTAL;ironforge;2500", "Earlyrider")
Receive("1;ARR;ride98", "Earlyrider")
check(PP.Booking.incoming["ride98"] ~= nil,
  "provider: arrival is ignored before the booking is accepted")

Receive("1;REQ;ride99;PORTAL;ironforge;2500", "Ridersue")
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

Receive("1;REQ;rideTimeout;SUMMON;stormwind;100", "Timeoutrider")
PP.Booking.incoming["rideTimeout"].receivedAt = CLOCK - (PP.ANSWER_TIMEOUT + 1)
PP.Booking.Tick()
check(PP.Booking.incoming["rideTimeout"] == nil,
  "provider: unanswered inbound requests expire after 60 seconds")

Receive("1;REQ;rideProviderExpiry;PORTAL;ironforge;2500", "Expiryprov")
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

PP.State.SetOffer("SUMMON", "stormwind", 0)
PP.State.SetOfferState("OPEN")
OUTBOX = {}
PP.Discovery.Advertise()
Flush()
local advFields = FindSent("ADV")
check(advFields ~= nil and advFields[5] == "0" and advFields[6] == "OPEN",
  "fares: a 0-copper offer advertises as 0")
PP.State.Init() -- a "relog": structure is refilled, values are not touched
check(PP.DB.myOffer.fare == 0, "fares: Init never rewrites a saved fare (T3)")

-- Fare and state writes reject malformed values rather than persisting them.
check(PP.State.SetOffer("SUMMON", "stormwind", -1) == false,
  "fares: negative fares are rejected")
check(PP.State.SetOffer("SUMMON", "stormwind", 1.5) == false,
  "fares: fractional copper fares are rejected")
check(PP.State.SetOffer("SUMMON", "stormwind", math.huge) == false,
  "fares: non-finite copper fares are rejected")
check(PP.State.SetOfferState("UNKNOWN") == false,
  "availability: unknown states are rejected")

-- Malformed provider requests are ignored before entering the queue.
OUTBOX = {}
Receive("1;REQ;badride;SUMMON;stormwind;-25", "Badfare")
check(PP.Booking.incoming["badride"] == nil,
  "booking: malformed negative fares do not enter the provider queue")
Receive("1;REQ;fractionride;SUMMON;stormwind;12.5", "Badfare")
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

PP.Version.Note("Aone", "0.2.0")
PP.Version.Note("Btwo", "0.2.0")
check(PP.DB.versionNoticeDay == 0, "version: two reports are not believed")
PP.Version.Note("Cthree", "0.2.0")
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

io.write(failures == 0 and "\nALL CHECKS PASSED\n" or "\n" .. failures .. " CHECK(S) FAILED\n")
os.exit(failures == 0 and 0 or 1)
