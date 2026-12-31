-- PortalPool -- Core/Places.lua
-- The places table (SPEC 8.3): static data shipped in the source.
-- Zone and city names and ids only -- game data, no player data.
--
-- "zone" is the text GetRealZoneText() reports at the destination; the
-- arrival prompt (SPEC 5.4) matches it against the real zone or subzone.
-- The spec requires this table but does not enumerate its contents; this
-- starter set is PortalPool-local data and grows by spec amendment
-- (see NOTES.md).

local _, PP = ...

PP.Places = {
  { id = "stormwind",    name = "Stormwind City",    zone = "Stormwind City",    faction = "Alliance" },
  { id = "ironforge",    name = "Ironforge",         zone = "Ironforge",         faction = "Alliance" },
  { id = "darnassus",    name = "Darnassus",         zone = "Darnassus",         faction = "Alliance" },
  { id = "orgrimmar",    name = "Orgrimmar",         zone = "Orgrimmar",         faction = "Horde" },
  { id = "thunderbluff", name = "Thunder Bluff",     zone = "Thunder Bluff",     faction = "Horde" },
  { id = "undercity",    name = "Undercity",         zone = "Undercity",         faction = "Horde" },
  { id = "bootybay",     name = "Booty Bay",         zone = "Stranglethorn Vale", faction = "Neutral" },
  { id = "gadgetzan",    name = "Gadgetzan",         zone = "Tanaris",           faction = "Neutral" },
  { id = "everlook",     name = "Everlook",          zone = "Winterspring",      faction = "Neutral" },
  { id = "ratchet",      name = "Ratchet",           zone = "The Barrens",       faction = "Neutral" },
  { id = "menethil",     name = "Menethil Harbor",   zone = "Wetlands",          faction = "Alliance" },
  { id = "theramore",    name = "Theramore Isle",    zone = "Dustwallow Marsh",  faction = "Alliance" },
}

PP.PlacesById = {}
for _, place in ipairs(PP.Places) do
  PP.PlacesById[place.id] = place
end

-- True if the player is currently at the given place (real zone or subzone
-- text matches the place name or its zone). Used only to decide when to
-- offer the Confirm Arrival button (SPEC 5.4); it gates nothing else.
function PP.AtPlace(place)
  if not place then
    return false
  end
  local zone = PP.PlainString(GetRealZoneText(), "")
  local sub = PP.PlainString(GetSubZoneText(), "")
  return zone == place.zone or zone == place.name
      or sub == place.zone or sub == place.name
end
