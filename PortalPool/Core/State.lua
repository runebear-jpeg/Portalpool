-- PortalPool -- Core/State.lua
-- SavedVariables handling. One table, PortalPoolDB (SPEC 8.1), containing
-- exactly: my offers and settings; my trip log (last 90 days); per-provider
-- local notes (my ratings, my let-down marks); my blocklist.
-- Nothing here is transmitted except as the protocol requires during a
-- booking with that counterparty (SPEC 8.2).
--
-- T3 note: Init fills in missing structure only. It NEVER rewrites a saved
-- fare or any other saved value -- the audited predecessor silently raised
-- saved fares to its floor on login (AUDIT 3.4); PortalPool has no floor
-- and no such code path, by construction.

local _, PP = ...

PP.State = {}

local function FreshDB()
  return {
    version = 1,
    settings = {
      discoverGuild = true,  -- answer and send discovery traffic on guild chat
      discoverGroup = true,  -- same for party/raid chat
    },
    -- My current offer (SPEC 5.1). state CLOSED = not advertised.
    myOffer = {
      service = nil,       -- "SUMMON" or "PORTAL"
      origin = "",          -- current zone for portals; empty for summons
      dest = nil,          -- portal: places table id; summon: zone-encoded id ("zone:<name>")
      fare = 0,            -- copper; 0 is a legal fare (T3)
      state = "CLOSED",    -- OPEN / BUSY / CLOSED
    },
    trips = {},            -- { name, service, dest, fare, result, rating, ts }
    notes = {},            -- [providerName] = { ratingSum, ratingCount, letDownUntil }
    blocklist = {},        -- [name] = true; my client only, never transmitted (SPEC 8.1)
    versionReports = {},   -- [version] = { senders = { [name] = true }, firstSeen = ts }
    versionNoticeDay = 0,  -- day number of the last version notice (SPEC 7.7)
  }
end

function PP.State.Init()
  local db = PortalPoolDB
  if type(db) ~= "table" then
    db = FreshDB()
    PortalPoolDB = db
  end
  if type(db.settings) ~= "table" then
    db.settings = {}
  end
  if type(db.myOffer) ~= "table" then
    db.myOffer = {}
  end
  if type(db.trips) ~= "table" then
    db.trips = {}
  end
  if type(db.notes) ~= "table" then
    db.notes = {}
  end
  if type(db.blocklist) ~= "table" then
    db.blocklist = {}
  end
  if type(db.versionReports) ~= "table" then
    db.versionReports = {}
  end
  -- Fill any missing structure (e.g. after an upgrade). Existing values,
  -- above all a saved fare, are left exactly as the player set them.
  local fresh = FreshDB()
  for k, v in pairs(fresh) do
    if db[k] == nil then
      db[k] = v
    end
  end
  for k, v in pairs(fresh.settings) do
    if db.settings[k] == nil then
      db.settings[k] = v
    end
  end
  for k, v in pairs(fresh.myOffer) do
    if db.myOffer[k] == nil then
      db.myOffer[k] = v
    end
  end
  if db.myOffer.service == PP.SERVICE.PORTAL and db.myOffer.origin == "" then
    db.myOffer.origin = PP.Places.CurrentSummonDestination() or ""
  end
  PP.DB = db
  PP.State.Prune()
end

function PP.State.Prune()
  local db = PP.DB
  if not db then
    return
  end
  local now = PP.Now()
  local kept = {}
  for _, trip in ipairs(db.trips) do
    if now - (trip.ts or 0) <= PP.TRIPLOG_KEEP then
      kept[#kept + 1] = trip
    end
  end
  db.trips = kept
  -- Version reports older than 24 h no longer corroborate anything (SPEC 7.7).
  for version, report in pairs(db.versionReports) do
    if now - (report.firstSeen or 0) > 24 * 3600 then
      db.versionReports[version] = nil
    end
  end
end

-- ---------------------------------------------------------------------------
-- My offer (SPEC 5.1)
-- ---------------------------------------------------------------------------

function PP.State.SetOffer(service, dest, fare)
  if service ~= PP.SERVICE.SUMMON and service ~= PP.SERVICE.PORTAL then
    return false
  end
  if not PP.Places.IsValidDestination(service, dest) then
    return false
  end
  local origin = ""
  if service == PP.SERVICE.PORTAL then
    origin = PP.Places.CurrentSummonDestination()
    if not origin then
      return false
    end
  end
  if service == PP.SERVICE.SUMMON
    and dest ~= PP.Places.CurrentSummonDestination() then
    return false
  end
  fare = PP.PlainNumber(fare, nil)
  if fare == nil or fare < 0 or fare >= math.huge
    or fare ~= math.floor(fare) then
    return false
  end
  local offer = PP.DB.myOffer
  offer.service = service
  offer.origin = origin
  offer.dest = dest
  offer.fare = fare
  return true
end

function PP.State.SetOfferState(state)
  if state ~= PP.STATE.OPEN and state ~= PP.STATE.BUSY
    and state ~= PP.STATE.CLOSED then
    return false
  end
  PP.DB.myOffer.state = state
  return true
end

-- ---------------------------------------------------------------------------
-- Per-provider local notes: my ratings (R4) and my let-down marks (R5).
-- These live only on this client and are never transmitted (SPEC 5.7, 8.1).
-- ---------------------------------------------------------------------------

local function NoteFor(name)
  local notes = PP.DB.notes
  local note = notes[name]
  if not note then
    note = { ratingSum = 0, ratingCount = 0, letDownUntil = 0 }
    notes[name] = note
  end
  return note
end

-- This rider's own past average rating of this provider, or nil if unrated.
-- Feeds ranking input R4 (SPEC 6.2) and nothing else.
function PP.State.MyRatingFor(name)
  local note = PP.DB.notes[name]
  if note and note.ratingCount and note.ratingCount > 0 then
    return note.ratingSum / note.ratingCount
  end
  return nil
end

-- Record that this provider declined or timed out MY booking (SPEC 6.2 R5).
function PP.State.RecordLetDown(name)
  NoteFor(name).letDownUntil = PP.Now() + PP.LETDOWN_WINDOW
end

function PP.State.IsLetDown(name)
  local note = PP.DB.notes[name]
  return note ~= nil and (note.letDownUntil or 0) > PP.Now()
end

-- ---------------------------------------------------------------------------
-- Trip log (SPEC 8.1) and ratings (SPEC 5.7)
-- ---------------------------------------------------------------------------

-- Append a trip and return the stored entry (so a rating can attach to it).
function PP.State.AddTrip(entry)
  entry.ts = entry.ts or PP.Now()
  local trips = PP.DB.trips
  trips[#trips + 1] = entry
  return entry
end

-- Rate a completed trip 1-5 (SPEC 5.7). Stored locally; shown only as this
-- rider's own aggregate in their own future lists (input R4).
function PP.State.RateTrip(entry, stars)
  if not entry or entry.rating then
    return
  end
  stars = math.floor(PP.PlainNumber(stars, 0))
  if stars < 1 or stars > 5 then
    return
  end
  entry.rating = stars
  local note = NoteFor(entry.name)
  note.ratingSum = note.ratingSum + stars
  note.ratingCount = note.ratingCount + 1
end

-- ---------------------------------------------------------------------------
-- My blocklist (SPEC 8.1): names I chose not to see. Local only.
-- ---------------------------------------------------------------------------

function PP.State.Block(name)
  PP.DB.blocklist[PP.NameKey(name)] = true
end

function PP.State.Unblock(name)
  PP.DB.blocklist[PP.NameKey(name)] = nil
end

function PP.State.IsBlocked(name)
  return PP.DB.blocklist[PP.NameKey(name)] == true
end
