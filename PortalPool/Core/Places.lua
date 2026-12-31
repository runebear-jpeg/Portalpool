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

function PP.Places.EncodeDestination(service, origin, dest)
  if not PP.Places.IsValidDestination(service, dest) then
    return nil
  end
  if service == PP.SERVICE.SUMMON then
    if origin == "" then
      return dest
    end
    return nil
  end
  if service == PP.SERVICE.PORTAL and PP.Places.Resolve("SUMMON", origin) then
    return "portal:" .. dest .. ":" .. string.sub(origin, 6)
  end
  return nil
end

function PP.Places.DecodeDestination(service, encoded, protocol)
  if type(encoded) ~= "string" then
    return nil
  end
  protocol = protocol or PP.PROTO
  if protocol == PP.PROTO - 1 and service == PP.SERVICE.SUMMON then
    if PP.Places.IsValidDestination(service, encoded) then
      return "", encoded
    end
    return nil
  end
  if protocol ~= PP.PROTO then
    return nil
  end
  if service == PP.SERVICE.SUMMON then
    if PP.Places.IsValidDestination(service, encoded) then
      return "", encoded
    end
    return nil
  end
  if service == PP.SERVICE.PORTAL then
    local dest, zone = string.match(encoded or "", "^portal:([^:]+):(.+)$")
    local origin = zone and ("zone:" .. zone) or nil
    if PP.Places.IsValidDestination(service, dest)
      and PP.Places.IsValidDestination("SUMMON", origin) then
      return origin, dest
    end
  end
  return nil
end

function PP.Places.IsValidRoute(service, origin, dest)
  return PP.Places.EncodeDestination(service, origin, dest) ~= nil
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
