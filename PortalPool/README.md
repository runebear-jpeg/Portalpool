# PortalPool

A free World of Warcraft: Forever addon that runs a two-sided booking
network for player-provided travel:

- **Warlocks** offer Ritual of Summoning rides to a destination, for a fare.
- **Mages** offer portals to a destination, for a fare.
- **Riders** browse the offers, book one, ride, and pay by ordinary trade.

PortalPool is a booking and coordination layer only. It never casts a
spell, never moves gold, and never confirms a trade — those stay your
clicks, in the game's own UI.

## The point of PortalPool: no hidden anything

PortalPool is the successor to a popular summon addon whose developer
retired it after players found a hidden priority system in its code.
PortalPool is built the opposite way:

- **The ranking rule is published and complete.** Offers are ordered by
  exactly the inputs listed in `SPEC.md` section 6 — availability,
  first-hand vs. second-hand knowledge, your own past let-downs, the fare
  exactly as advertised, your own past ratings, and a per-viewer
  tie-break. There is no founder, no VIP class, no seed list, no donation
  effect, nothing. The ranking code is a single file (`Net/Rank.lua`);
  read it and check.
- **No fare floor.** A provider may charge 0 — a free ride — and the
  software will never raise, round, or "correct" a saved fare.
- **No word filtering.** Your service is yours to describe.
- **No hardcoded player names** anywhere in the source. Discovery works
  by meeting people: guildmates, group members, and players you have
  actually booked with.
- **No obfuscation, no telemetry, no remote control.** Plain commented
  Lua, GPL-3.0, public source. Version news is believed only when three
  or more distinct players report the same newer version.

The full contract is `SPEC.md` in the project repository; `AUDIT.md`
there documents, with file and line evidence, what the predecessor did
and why each rule above exists.

## Install

1. Download the release zip and extract it, or copy the `PortalPool`
   folder from the repository.
2. Put the `PortalPool` folder in your Forever client's AddOns folder:
   `World of Warcraft\_forever_\Interface\AddOns\PortalPool`
   (the folder must contain `PortalPool_Forever.toc` directly inside it,
   not nested one level deeper).
3. Restart the game (new addons are not picked up by `/reload`).
4. On the character select screen, open **AddOns** and tick PortalPool.
5. In game, type `/pp` (or `/portalpool`) to open the window.

## Use

- **Ride panel:** choose Portal or Summon and filter destinations by
  typing a zone or capital name. Portal destinations are the classic
  capital cities; the selected offer shows the Mage's source zone, and you
  must meet the Mage there to request the portal. Summon destinations appear as
  your client learns offers for zones from guild, group, and gossip.
  Select an offer, press **Request ride**, wait for the provider to accept,
  take the summon or portal when it comes, and press **Confirm arrival**
  once you are there. Payment is a normal trade for the fare shown — the
  fare you confirmed is the fare owed.
- **Drive panel (Warlocks and Mages):** pick a service and destination,
  set a fare (0 is allowed), **Save offer**, then set availability to
  **Open**. Warlock summon offers are for the zone where the Warlock is
  currently standing and close automatically on a zone change. Mage
  portal offers are limited to supported capital-city destinations and
  close if the Mage leaves the advertised source zone. Incoming requests
  appear with Accept / Decline; after accepting, invite the rider and cast
  as usual — the panel just tracks the booking.
- `/pp block <name>` hides a provider in your list only. It is never
  transmitted and affects nobody else.

A cold start is normal: a fresh install knows nobody until it has spent
a little time around guildmates, groups, and other PortalPool users.
That is the deliberate price of shipping no seed lists.

## License

GNU GPL-3.0 — see `LICENSE`. Forks must stay open under the same terms
and must use a different name and icon (`SPEC.md` section 11).

There are no donation requests inside the addon, by design and by
Blizzard's add-on policy. If a support link exists, it lives on the
download page only.
