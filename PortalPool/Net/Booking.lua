-- PortalPool -- Net/Booking.lua
-- The booking state machine (SPEC 5.2-5.5, 7.6). Messages:
--   REQ rideId ; service ; dest ; fare   rider -> provider (fare as seen)
--        Portal dest is the encoded source-zone-to-capital route (PROTO 2).
--   ACC rideId                           provider -> rider
--   DEC rideId                           provider -> rider
--   STG rideId ; stage                   provider -> rider
--        stage is one of INVITED, CASTING, READY
--   CAN rideId ; reasonCode              either direction; reason codes are
--        presets only (SPEC 5.5): 0 none, 1 changed plans,
--        2 took another offer, 3 no longer available
--   ARR rideId                           rider -> provider (arrival, 5.4)
--
-- Rules enforced here by construction:
--   * Messages about a ride are honored only from that ride's counterparty
--     (SPEC 7.6). Unknown ride ids are ignored.
--   * The fare in REQ is the fare the rider saw; it is stored once and never
--     adjusted by either client afterwards (SPEC 5.2).
--   * No auto-accept (SPEC 5.3): a booking waits for the provider's click.
--   * Cancellation is never penalized (SPEC 5.5). Only a decline or a
--     60-second silence marks a let-down, and only on the rider's client
--     that lived it (input R5).
--   * PortalPool never casts, invites by itself, or confirms a trade
--     (SPEC 5.6, 8.4). The Invite button below performs the player's own
--     invite action at the player's click; payment is a fare reminder
--     beside the trade window, nothing more.

local _, PP = ...

PP.Booking = {}

PP.Booking.rides = {}    -- rides where I am the rider, keyed by ride id
PP.Booking.incoming = {} -- rides where I am the provider, keyed by ride id
PP.Booking.lastTrip = nil -- my most recent completed trip entry (for rating)

local rideCounter = 0
local STAGES = { INVITED = true, CASTING = true, READY = true }

local function RideProtocol(ride)
  return ride.protocol or PP.PROTO
end

local function NewRideId()
  rideCounter = rideCounter + 1
  local seed = PP.Now() .. ":" .. rideCounter .. ":" .. math.random(0, 65535)
  return string.format("%08x", PP.HashString(seed))
end

local function NotifyUI()
  if PP.UI then
    PP.UI.Refresh()
  end
end

-- My current outbound ride (v0.1 allows one at a time; see NOTES.md).
function PP.Booking.MyRide()
  for _, ride in pairs(PP.Booking.rides) do
    return ride
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Rider side
-- ---------------------------------------------------------------------------

-- Request a ride from an offer shown in my list (SPEC 5.2). The fare sent
-- is the fare displayed, taken from the offer itself.
function PP.Booking.Request(offer)
  if not offer or offer.state ~= PP.STATE.OPEN then
    PP.Print("only open offers can be requested.")
    return false
  end
  if PP.Booking.MyRide() then
    PP.Print("you already have a ride in progress; cancel it first.")
    return false
  end
  if offer.service == PP.SERVICE.PORTAL
    and offer.origin ~= PP.Places.CurrentSummonDestination() then
    local origin = PP.Places.Resolve("SUMMON", offer.origin)
    PP.Print("meet the Mage in " .. (origin and origin.name or "their zone")
      .. " before requesting this portal.")
    return false
  end
  local encoded = PP.Places.EncodeDestination(offer.service, offer.origin or "", offer.dest)
  if not encoded then
    PP.Print("that travel offer has an invalid route.")
    return false
  end
  local ride = {
    id = NewRideId(),
    provider = offer.provider,
    service = offer.service,
    protocol = offer.protocol or PP.PROTO,
    origin = offer.origin or "",
    dest = offer.dest,
    fare = offer.fare, -- the fare confirmed is the fare owed (SPEC 5.2)
    phase = "OUTBOUND",
    stage = nil,
    sentAt = PP.Now(),
    acceptedAt = nil,
  }
  PP.Booking.rides[ride.id] = ride
  PP.Transport.Whisper(PP.Transport.Join(RideProtocol(ride), "REQ", ride.id,
    ride.service, encoded, ride.fare), ride.provider)
  PP.Print("requested a ride from " .. ride.provider .. " ("
    .. PP.FormatMoney(ride.fare) .. ").")
  NotifyUI()
  return true
end

-- Confirm arrival at the destination (SPEC 5.4): sends ARR, logs the trip,
-- and unlocks rating.
function PP.Booking.ConfirmArrival()
  local ride = PP.Booking.MyRide()
  if not ride or ride.phase ~= "ACTIVE" then
    return false
  end
  local place = PP.Places.Resolve(ride.service, ride.dest)
  if not PP.AtPlace(place) then
    PP.Print("confirm arrival only after reaching " .. (place and place.name or ride.dest) .. ".")
    return false
  end
  PP.Transport.Whisper(PP.Transport.Join(RideProtocol(ride), "ARR", ride.id), ride.provider)
  local entry = PP.State.AddTrip({
    name = ride.provider, service = ride.service, dest = ride.dest,
    fare = ride.fare, result = "COMPLETED",
  })
  PP.Booking.lastTrip = entry
  PP.Booking.rides[ride.id] = nil
  PP.Print("arrival confirmed. You can rate this ride in the Ride panel.")
  NotifyUI()
  return true
end

-- Rate my most recent completed ride (SPEC 5.7). Local only; nothing is
-- transmitted.
function PP.Booking.RateLast(stars)
  if PP.Booking.lastTrip then
    PP.State.RateTrip(PP.Booking.lastTrip, stars)
    NotifyUI()
  end
end

-- ---------------------------------------------------------------------------
-- Provider side
-- ---------------------------------------------------------------------------

function PP.Booking.Accept(rideId)
  local ride = PP.Booking.incoming[rideId]
  if not ride or ride.phase ~= "INBOUND" then
    return
  end
  if ride.service == PP.SERVICE.SUMMON
    and ride.dest ~= PP.Places.CurrentSummonDestination() then
    PP.Print("your zone changed before this summon was accepted.")
    PP.Booking.CancelIncoming(rideId, 3)
    return
  end
  if ride.service == PP.SERVICE.PORTAL
    and ride.origin ~= PP.Places.CurrentSummonDestination() then
    PP.Print("your zone changed before this portal booking was accepted.")
    PP.Booking.CancelIncoming(rideId, 3)
    return
  end
  ride.phase = "ACTIVE"
  ride.acceptedAt = PP.Now()
  PP.Transport.Whisper(PP.Transport.Join(RideProtocol(ride), "ACC", ride.id), ride.rider)
  PP.Print("accepted " .. ride.rider .. "'s booking. Invite them to your group when ready.")
  NotifyUI()
end

function PP.Booking.Decline(rideId)
  local ride = PP.Booking.incoming[rideId]
  if not ride or ride.phase ~= "INBOUND" then
    return
  end
  PP.Transport.Whisper(PP.Transport.Join(RideProtocol(ride), "DEC", ride.id), ride.rider)
  PP.Booking.incoming[rideId] = nil
  NotifyUI()
end

function PP.Booking.SendStage(rideId, stage)
  local ride = PP.Booking.incoming[rideId]
  if not ride or ride.phase ~= "ACTIVE" or not STAGES[stage] then
    return
  end
  ride.stage = stage
  PP.Transport.Whisper(PP.Transport.Join(RideProtocol(ride), "STG", ride.id, stage), ride.rider)
  NotifyUI()
end

-- The provider's own invite click, prepared by the addon (SPEC 5.3, 8.4).
function PP.Booking.InviteRider(rideId)
  local ride = PP.Booking.incoming[rideId]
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
  PP.Booking.SendStage(rideId, "INVITED")
end

-- ---------------------------------------------------------------------------
-- Cancellation (either side; never penalized, SPEC 5.5)
-- ---------------------------------------------------------------------------

function PP.Booking.CancelMine(reasonCode)
  local ride = PP.Booking.MyRide()
  if not ride then
    return
  end
  PP.Transport.Whisper(PP.Transport.Join(RideProtocol(ride), "CAN", ride.id,
    reasonCode or 0), ride.provider)
  PP.Booking.rides[ride.id] = nil
  PP.Print("ride cancelled.")
  NotifyUI()
end

function PP.Booking.CancelIncoming(rideId, reasonCode)
  local ride = PP.Booking.incoming[rideId]
  if not ride then
    return
  end
  PP.Transport.Whisper(PP.Transport.Join(RideProtocol(ride), "CAN", ride.id,
    reasonCode or 0), ride.rider)
  PP.Booking.incoming[rideId] = nil
  PP.Print("booking cancelled.")
  NotifyUI()
end

-- ---------------------------------------------------------------------------
-- Inbound handlers. Every one first checks that the sender is the ride's
-- counterparty (SPEC 7.6); anything else is ignored.
-- ---------------------------------------------------------------------------

local function OnRequest(fields, sender)
  local protocol = tonumber(fields[1])
  local rideId, service, encoded = fields[3], fields[4], fields[5]
  local origin, dest = PP.Places.DecodeDestination(service, encoded, protocol)
  local fare = tonumber(fields[6])
  if not rideId or rideId == "" then
    return
  end
  if service ~= PP.SERVICE.SUMMON and service ~= PP.SERVICE.PORTAL then
    return
  end
  if not PP.Places.IsValidRoute(service, origin, dest)
    or not fare or fare < 0 or fare >= math.huge then
    return
  end
  local mine = PP.DB.myOffer
  if mine.service ~= service or mine.origin ~= origin or mine.dest ~= dest
    or mine.state ~= PP.STATE.OPEN then
    return
  end
  if service == PP.SERVICE.SUMMON
    and dest ~= PP.Places.CurrentSummonDestination() then
    return
  end
  if service == PP.SERVICE.PORTAL
    and origin ~= PP.Places.CurrentSummonDestination() then
    return
  end
  if fare ~= math.floor(fare) then
    return
  end
  if PP.Booking.incoming[rideId] then
    return
  end
  PP.Booking.incoming[rideId] = {
    id = rideId, rider = sender, service = service, protocol = protocol,
    origin = origin, dest = dest,
    fare = fare, phase = "INBOUND", receivedAt = PP.Now(),
  }
  local place = PP.Places.Resolve(service, dest)
  local route = service == PP.SERVICE.PORTAL
    and ("from " .. string.sub(origin, 6) .. " to " .. (place and place.name or dest))
    or (place and place.name or dest)
  PP.Print(sender .. " requests a " .. string.lower(service) .. " to "
    .. route .. " for " .. PP.FormatMoney(fare) .. ". See the Drive panel.")
  NotifyUI()
end

local function OnAccept(fields, sender)
  local ride = PP.Booking.rides[fields[3]]
  if not ride or sender ~= ride.provider or ride.phase ~= "OUTBOUND" then
    return
  end
  if ride.service == PP.SERVICE.PORTAL
    and ride.origin ~= PP.Places.CurrentSummonDestination() then
    PP.Booking.CancelMine(3)
    return
  end
  ride.phase = "ACTIVE"
  ride.acceptedAt = PP.Now()
  PP.Print(ride.provider .. " accepted. Watch for the group invite; payment is by trade after you arrive.")
  NotifyUI()
end

local function OnDecline(fields, sender)
  local ride = PP.Booking.rides[fields[3]]
  if not ride or sender ~= ride.provider then
    return
  end
  PP.State.RecordLetDown(ride.provider)
  PP.Booking.rides[ride.id] = nil
  PP.Print(ride.provider .. " declined. They rank lower in your list for 24 hours (your list only).")
  NotifyUI()
end

local function OnStage(fields, sender)
  local ride = PP.Booking.rides[fields[3]]
  if not ride or sender ~= ride.provider or not STAGES[fields[4]] then
    return
  end
  ride.stage = fields[4]
  PP.Print(ride.provider .. ": " .. string.lower(fields[4]) .. ".")
  NotifyUI()
end

local function OnArrival(fields, sender)
  local ride = PP.Booking.incoming[fields[3]]
  if not ride or sender ~= ride.rider or ride.phase ~= "ACTIVE" then
    return
  end
  PP.State.AddTrip({
    name = ride.rider, service = ride.service, dest = ride.dest,
    fare = ride.fare, result = "COMPLETED",
  })
  PP.Booking.incoming[ride.id] = nil
  PP.Print(ride.rider .. " confirmed arrival.")
  NotifyUI()
end

local function OnCancel(fields, sender)
  local ride = PP.Booking.rides[fields[3]]
  if ride and sender == ride.provider then
    PP.Booking.rides[ride.id] = nil
    PP.Print(ride.provider .. " cancelled the ride.")
    NotifyUI()
    return
  end
  local inc = PP.Booking.incoming[fields[3]]
  if inc and sender == inc.rider then
    PP.Booking.incoming[inc.id] = nil
    PP.Print(inc.rider .. " cancelled their booking.")
    NotifyUI()
  end
end

PP.Transport.On("REQ", OnRequest)
PP.Transport.On("ACC", OnAccept)
PP.Transport.On("DEC", OnDecline)
PP.Transport.On("STG", OnStage)
PP.Transport.On("ARR", OnArrival)
PP.Transport.On("CAN", OnCancel)

function PP.Booking.OnZoneChanged()
  local currentDest = PP.Places.CurrentSummonDestination()
  for rideId, ride in pairs(PP.Booking.incoming) do
    if (ride.service == PP.SERVICE.SUMMON and ride.dest ~= currentDest)
      or (ride.service == PP.SERVICE.PORTAL and ride.origin ~= currentDest) then
      PP.Booking.CancelIncoming(rideId, 3)
    end
  end
  local ride = PP.Booking.MyRide()
  if ride and ride.phase == "OUTBOUND" and ride.service == PP.SERVICE.PORTAL
    and ride.origin ~= currentDest then
    PP.Booking.CancelMine(3)
  end
end

-- ---------------------------------------------------------------------------
-- Timeouts and expiry, driven from Bootstrap
-- ---------------------------------------------------------------------------

function PP.Booking.Tick()
  local now = PP.Now()
  for id, ride in pairs(PP.Booking.rides) do
    if ride.phase == "OUTBOUND" and now - ride.sentAt > PP.ANSWER_TIMEOUT then
      -- 60 seconds of silence is a let-down (SPEC 5.3), recorded locally.
      PP.State.RecordLetDown(ride.provider)
      PP.Booking.rides[id] = nil
      PP.Print(ride.provider .. " did not answer. They rank lower in your list for 24 hours (your list only).")
      NotifyUI()
    elseif ride.phase == "ACTIVE" and ride.acceptedAt
      and now - ride.acceptedAt > PP.RIDE_EXPIRY then
      PP.State.AddTrip({
        name = ride.provider, service = ride.service, dest = ride.dest,
        fare = ride.fare, result = "UNCOMPLETED",
      })
      PP.Booking.rides[id] = nil
      PP.Print("the ride with " .. ride.provider .. " expired without an arrival.")
      NotifyUI()
    end
  end
  for id, ride in pairs(PP.Booking.incoming) do
    if ride.phase == "INBOUND" and now - ride.receivedAt > PP.ANSWER_TIMEOUT then
      PP.Booking.incoming[id] = nil
      PP.Print(ride.rider .. "'s unanswered request expired.")
      NotifyUI()
    elseif ride.phase == "ACTIVE" and ride.acceptedAt
      and now - ride.acceptedAt > PP.RIDE_EXPIRY then
      PP.State.AddTrip({
        name = ride.rider, service = ride.service, dest = ride.dest,
        fare = ride.fare, result = "UNCOMPLETED",
      })
      PP.Booking.incoming[id] = nil
      PP.Print(ride.rider .. "'s ride expired without an arrival.")
      NotifyUI()
    end
  end
end

-- ---------------------------------------------------------------------------
-- Payment coordination (SPEC 5.6): display the booked fare beside the trade
-- window. PortalPool never pre-fills or confirms a trade in v0.1 (the
-- Forever client's trade-money API permissions are unverified; see
-- NOTES.md). The players trade; the addon only reminds.
-- ---------------------------------------------------------------------------

function PP.Booking.OnTradeShow()
  local partner = PP.PlainString(UnitName("npc"), nil)
  if not partner then
    return
  end
  local ride = PP.Booking.MyRide()
  if ride and ride.provider == partner then
    PP.Print("booked fare with " .. partner .. ": " .. PP.FormatMoney(ride.fare)
      .. ". Put it in the trade yourself and confirm when it looks right.")
    return
  end
  for _, inc in pairs(PP.Booking.incoming) do
    if inc.rider == partner and inc.phase == "ACTIVE" then
      PP.Print("booked fare with " .. partner .. ": " .. PP.FormatMoney(inc.fare)
        .. ". Confirm the trade yourself when it looks right.")
      return
    end
  end
end
