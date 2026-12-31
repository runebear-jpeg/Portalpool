-- PortalPool -- Core/Places.lua
-- Portal destinations are static game data (SPEC 8.3). Summon destinations
-- are validated current-zone labels read from the game API.
--
-- "zone" is the text GetRealZoneText() reports at the destination; the
-- arrival prompt (SPEC 5.4) matches it against the real zone or subzone.

local _, PP = ...

PP.Places = {
  { id = "stormwind",    name = "Stormwind City",    zone = "Stormwind City",    faction = "Alliance", portal = true },
  { id = "ironforge",    name = "Ironforge",         zone = "Ironforge",         faction = "Alliance", portal = true },
  { id = "darnassus",    name = "Darnassus",         zone = "Darnassus",         faction = "Alliance", portal = true },
  { id = "orgrimmar",    name = "Orgrimmar",         zone = "Orgrimmar",         faction = "Horde", portal = true },
  { id = "thunderbluff", name = "Thunder Bluff",     zone = "Thunder Bluff",     faction = "Horde", portal = true },
  { id = "undercity",    name = "Undercity",         zone = "Undercity",         faction = "Horde", portal = true },
}

PP.PlacesById = {}
PP.PortalPlaces = {}
for _, place in ipairs(PP.Places) do
  PP.PlacesById[place.id] = place
  if place.portal then
    PP.PortalPlaces[#PP.PortalPlaces + 1] = place
  end
end

local function ValidZoneText(zone)
  -- Semicolons split protocol fields; pipes separate offer-key components.
  return type(zone) == "string" and zone ~= "" and #zone <= 80
    and not string.find(zone, "[;%c|]")
end

local function ResolveSummonZone(dest)
  if type(dest) ~= "string" or string.sub(dest, 1, 5) ~= "zone:" then
    return nil
  end
  local zone = string.sub(dest, 6)
  if not ValidZoneText(zone) then
    return nil
  end
  return {
    id = dest,
    name = zone,
    zone = zone,
    faction = "Summon location",
    summonZone = true,
  }
end

function PP.Places.CurrentSummonDestination()
  local zone = PP.PlainString(GetRealZoneText(), "")
  if not ValidZoneText(zone) then
    return nil
  end
  return "zone:" .. zone
end

function PP.Places.Resolve(service, dest)
  local place = PP.PlacesById[dest]
  if service == PP.SERVICE.PORTAL then
    return place and place.portal and place or nil
  end
  if service == PP.SERVICE.SUMMON then
    return ResolveSummonZone(dest)
  end
  return nil
end

function PP.Places.IsValidDestination(service, dest)
  return PP.Places.Resolve(service, dest) ~= nil
end

-- True if the player is currently at the given static destination or
-- advertised summon zone. Used only for arrival confirmation (SPEC 5.4).
function PP.AtPlace(place)
  if not place then
    return false
  end
  local zone = PP.PlainString(GetRealZoneText(), "")
  local sub = PP.PlainString(GetSubZoneText(), "")
  return zone == place.zone or zone == place.name
      or sub == place.zone or sub == place.name
end
