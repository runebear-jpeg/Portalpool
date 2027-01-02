# BRIDGE.md — The Wuber network wire format: a dossier for the PortalPool Bridge

**Status:** reference documentation for implementing `Net/Bridge.lua` (SPEC v0.2
§7.9–§7.15). Written January 2027 against **Wuber 4.2.0** and **Wyft 1.0.12**
(wire version 2.9.31), the two dialects SPEC §7.15 pins.

**Method and licence note.** This dossier describes formats and behaviour in
original prose, from reading the two projects' published sources and docs. No
source code is reproduced here beyond short example wire strings, which are
data, not code. The Bridge is to be implemented fresh from this document
(SPEC §7.15, AUDIT §4).

**Scope.** Summons only (SPEC §7.9). Everything below is about the foreign
network PortalPool bridges *to*: its driver adverts, its discovery chatter,
and its booking conversation. PortalPool's own protocol is specified in
SPEC.md and is not repeated here.

---

## 1. Transport

### 1.1 Addon messages: one prefix, one protocol number

All structured traffic is WoW addon messages under a single registered
prefix:

- **Prefix:** `WUBER` (registered with the game's addon-message API at login).
  Wyft uses the *same* prefix — there is no separate Wyft prefix.
- **Protocol number:** every message carries `1` as its second field
  (`PROTO = 1`). It has never been bumped; the protocol evolves by appending
  fields and adding message kinds, never by changing existing ones. A receiver
  drops any message whose protocol number is **greater than 1**, and drops any
  message whose kind it does not know. Old clients are therefore invisible to
  new features and vice versa, by construction.
- **Version strings** (the addon's own release number, e.g. `4.2.0`) ride
  inside specific fields of specific messages (§4). They are data, not
  framing, and §7 of this dossier explains why the Bridge must never act
  on them.

### 1.2 The channel walk (where adverts live)

Since Wuber 2.6.5 the network does **not** live on one fixed channel. It
lives on a per-world ladder ("walk") of hidden custom chat channels:

- A **world** is one ruleset (region + realm type: EU/US × PvE, PvP, RP,
  RPPvP, HC) crossed with one faction. If a client cannot determine its
  ruleset, its walk is keyed by its realm name instead — so traffic from
  different worlds never mixes, and an unknown realm never shares a walk
  with a known one.
- Channel names are computed, never announced: the word `Wuber`, then one of
  twelve words in fixed order — **Ride, Lift, Road, Trip, Fare, Route,
  Wheel, Lane, Mile, Path, Hop, Way** — then the faction letter `H` or `A`,
  then, after the first twelve, a round number. Place 1 for Horde is
  `WuberRideH`; place 13 is `WuberRideH2`. The walk is capped at 400 places.
- **Only open drivers speak on a channel**, and what they say there is
  almost only the advert kind `D` and the sign-off `X` (§4.1, §4.2). A small
  shared allowance also lets a few side kinds (`H`, `W`, `E`, `U`, `VG`)
  use the channel; everything else is whisper traffic.
- A driver holds **two** names: LIVE (the lowest-numbered name that works
  for them; they beacon there) and NEXT (the next name after it; they listen
  there, so drivers who had to move up the walk are still heard). Which name
  is live is a local, empirical question — each client tests names by
  whether its own messages echo back — and is never taken from another
  client's word.
- **Riders join one name and only listen.** Which name: the one most heard
  drivers say they speak on (carried in field 27 of the advert, §4.1),
  corroborated by at least two drivers, else the lowest usable name.
  Riders do all their real work by whisper.
- Joins are spaced at least ~4 seconds apart, nothing is joined at login
  (the first join waits for the client to settle), channels are hidden from
  the player's chat windows, and clients stop at 18 joined channels (the
  game allows 20).
- Names fail in practice (passworded, banned, silently dead), so clients
  keep elaborate skip/back-off state per name. The Bridge does not need to
  replicate the full state machine, but it must expect the population of a
  walk to be spread over the first few names, not concentrated on place 1.

**Wyft runs two walks.** Wyft computes a second, identical walk with the
prefix word `Wyft` (place 1: `WyftRideH`; its legacy name is `WyftNet`).
A Wyft driver beacons on its Wyft walk **and copies every channel message
onto the Wuber walk**; a Wyft client likewise follows the Wuber walk with
a speaking name plus a listen-only second name. Consequence for the
Bridge: listening on the Wuber walk alone reaches both populations'
drivers (Wyft copies its adverts there), but a Bridge driver who speaks
only on the Wuber walk is fully visible to Wuber riders and to Wyft
riders (Wyft listens there too). The Wyft walk is a redundancy, not a
separate network.

### 1.3 The legacy name `WuberNet`

`WuberNet` is the single channel clients of Wuber ≤ 2.6.4 know. In the
current protocol it is a **bridge name held only on demand**:

- A driver who has heard a ≤ 2.6.4 client within the last 1800 s holds
  `WuberNet` in its NEXT slot and beacons/answers there.
- A rider who finds nobody on its walk name may visit `WuberNet` once and
  send exactly one cold question (§4.3) there.

A bridge that joined only `WuberNet` would mostly hear legacy clients and
miss the live network. This is the single largest difference between the
network as casually described ("the WuberNet channel") and the network as
it actually runs.

### 1.4 The community route

A copy of the channel traffic (kinds `D`, `X`, `Q`) may also flow over a
WoW **Community** (club) stream: if the player belongs to a club named
"Wuber", its General stream carries the same messages, handled exactly
like channel traffic. This route can cross the game's internal realm
splits. It switches itself off after two failed sends, and the source
itself flags it as unproven on the Forever client. The Bridge should
treat it as optional and off by default; nothing in the booking flow
depends on it.

### 1.5 Whispers

Everything except adverts happens by addon-message whisper:

- Addressing uses the game's whisper target in `Name-Realm` macro form
  (character names are two words, "Firstname Surname"; the realm part is
  the game's, and name matching locally is case-insensitive with the realm
  suffix dropped).
- Before whispering a stranger, a client may probe reachability with the
  game's local-whisper-target request. On a "no player named …" answer it
  backs off: 5 minutes normally, 30 minutes for built-in directory names
  or a second bounce, 1 hour from the third.
- Identity is the game's sender field, always. Names *inside* payloads
  (a payee, a summoner, a gossip suggestion) are claims, never identity
  (SPEC §7.8, §7.14).

### 1.6 Rate limits and the outbox

One outbound queue carries everything, for both dialects:

- **Token bucket:** a burst of 4 messages, then 1 per second; maximum
  queue depth 40. Priorities: booking whispers first, then channel
  adverts, then the rest. A queued advert or sign-off is *replaced* by a
  newer one rather than sent twice (coalescing); repeat questions, gossip
  and proofs to the same player also coalesce.
- **Channel budget:** at most **6 channel messages per rolling minute**
  across all of a client's channel names (the sign-off `X` is exempt and
  always goes). After a throttle event, other channel sends are held —
  60 s, doubling up to 900 s.
- **Per-kind discipline** (observed; the Bridge should stay at or under
  these): a driver answers at most one channel question per 15 s; a rider
  whispers a question to the same driver at most once per 45 s, at most
  16 whispered questions per 60 s, in rounds of at most 8 spaced 1 s
  apart; gossip to the same peer at most once per 10 minutes and at most
  6 per 60 s; ritual-tracker updates at least 1.5 s apart and at most 15
  per ride.

### 1.7 Trust rules: which routes may carry which kinds

Receivers enforce, and the Bridge must enforce on its own intake:

- `D`, `X`, `Q` count from the channel (or the community stream), or by
  whisper **from the sender itself** (a driver whispering you its own
  advert). A `D` whispered by a third party about someone else is dropped.
- `R`, `A`, `N`, `C`, `S`, `T`, `P`, `K` count **only by whisper**.
  Within a ride, `A`/`N`/`S` count only from that ride's driver; `C`/`T`
  only from that ride's rider.
- Over guild/party/raid addon channels, only `Q` and `K` are heard (plus
  `E` for the food side-feature). A `D` arriving there is dropped.

---

## 2. Encoding rules (all messages)

- **Framing:** `kind~proto~field~field~…` — fields separated by the tilde
  character `~`. The first field after the kind is always the protocol
  number (`1`). Total message length is capped at **255 bytes**; adverts
  are built to fit in 250.
- **Numbers** are decimal integers, clamped on decode to 0…999999999.
  Money is always **copper** (100 copper = 1 silver, 100 silver = 1 gold;
  a fare of `10000` is 1 gold, `5000` is 50 silver).
- **Booleans** are `1` / `0`; most flag fields are instead *present as `1`
  or absent/empty* (see the per-field notes in §4).
- **Text** fields are cleaned on encode and on decode: no `~`, no `|`, no
  line breaks, and progressively truncated until the message fits.
- **Positional parsing:** fields are read by position; trailing fields are
  simply absent, and a field a receiver does not understand is ignored.
  Garbled or missing fields read as empty. This is how the protocol has
  grown from a handful of fields to 35 on the advert without a version
  bump.
- **Overflow sacrifice order (adverts):** if an advert would exceed 250
  bytes, fields are dropped in this order — the free-text note (23), the
  summoner name (17), the destination (1), the realm name (15). The order
  number (26) is never dropped. A Bridge sender should mirror this; a
  Bridge receiver must tolerate adverts missing any of those fields.
- **Ride IDs** are exactly 6 random letters, `[A-Za-z]{6}`, minted by the
  rider for each booking.
- **Character names** are two words ("Firstname Surname"). A local "key"
  form (lowercased, realm dropped) is used for matching. The whisper
  address form appends `-Realm`.

---

## 3. Destinations: how a summon target is named

There are no zone IDs for destinations on this wire. A destination is a
**place name** — a specific summon spot from the client's built-in places
table (a town or named location, e.g. `Ratchet`):

- The advert's field 1 carries the place's **wire name**. For most places
  that is simply the place's name. Where a place is a flight town that
  older clients don't know, the sender substitutes the containing **zone**
  name instead, and newer receivers reconstruct the town from the
  coordinates. (One known special case: a driver standing in the Ruins of
  Lordaeron advertises the above-ground Undercity entrance position, not
  the halls below.)
- Fields 2–4 pin the place down: the map id (`uiMapID`) and the driver's
  position on it as integers 0…1000 (coordinate × 1000).
- A booking request (kind `R`, §4.5) repeats the destination **exactly as
  the driver's advert carried it** — the string is the key, and a driver
  matches it against its own current advert.
- Plain-chat fallback lines name the place the same way (§4.7).

For the Bridge this means a mapping table between Wuber-network place
names and PortalPool destination ids is unavoidable, and an advert whose
place name PortalPool cannot map is an offer it cannot translate — drop
it, don't guess.

---

## 4. Message catalogue

Conventions: "fields" are numbered from 1, after `kind~proto`. "Absent"
means the field is empty or the message ends before it. Kinds marked
**ignore** are ones the Bridge must parse-and-drop (or never even decode
beyond the kind): they are listed so their shapes are recognisable.

### 4.1 `D` — driver advert (beacon)

Routes: channel (primary), community stream, and whisper (a driver
whispering its own advert, e.g. in answer to a `Q`). Sent by open drivers
only, repeated every **60 s ± 10 s jitter** (changes beaconed at most
every 5 s). A driver row goes stale **150 s** after its last advert
(whisper-learned rows are kept longer, ~660 s).

| # | Field | Encoding / meaning |
|---|-------|--------------------|
| 1 | destination | place wire name (§3); may be sacrificed on overflow |
| 2 | map id | uiMapID of the driver's position |
| 3 | x | 0…1000 (coordinate × 1000) |
| 4 | y | 0…1000 |
| 5 | price | fare in copper |
| 6 | service name | free text (the driver's trade name), anti-spam cleaned; may be empty |
| 7 | state | `open`, `busy`, or `paused`; anything else reads as paused |
| 8 | team size | 1–3 (driver plus clickers) |
| 9 | seats | 0–40 group seats; empty = unknown. Only the driver's own 0 means "group full" |
| 10 | faction | `H`, `A`, or empty |
| 11 | version | sender's addon version string (e.g. `4.2.0`; test builds suffix `-dev`) — **never act on this (§7)** |
| 12 | badge id | cosmetic id from a small fixed set (`bolt`, `star`, `flame`, `moon`, `crystal`, `skull`); unknown = none |
| 13 | queue length | 0–40 riders waiting |
| 14 | on-network flag | `1` if the driver has heard others on the channel in the last 180 s, else `0` |
| 15 | realm name | display only, ≤ 32 chars; may be sacrificed on overflow |
| 16 | listed flag | `0` = driver opted out of starter lists; `1`/absent = listed |
| 17 | summoner name | set when the advertiser is a non-Warlock "runner" advertising for the Warlock who will actually cast; stripped by receivers if it names a founder or proven-VIG player other than the sender |
| 18 | danger | `level:seconds`, level 0–2 (PvP danger near the spot); absent = none |
| 19 | passphrase flag | `1` = riders are shown the ride passphrase |
| 20 | emblem hide | `0` = hide the Pioneer emblem (hide-only; absence shows it) |
| 21 | average summon time | seconds, only if plain digits in 20–900 |
| 22 | lifetime summons | driver's verified lifetime summon count, 1–99999; receivers sanity-cap it against their own records |
| 23 | driver note | free text; first field sacrificed on overflow |
| 24 | on-call flag | `1` = driver is on call with a crew |
| 25 | VIG claim | `1` = claims the VIG mark — **ignore (§7)** |
| 26 | order number | per-sender monotone sequence (see below); inserted by the sender's outbox at transmit time |
| 27 | channel place | the place number of the driver's LIVE channel in the walk (§1.2) |
| 28 | riders ahead | 1 or 2, only while open |
| 29 | ruleset code | one letter, the sender's ruleset in the client's own code table (opaque to us) |
| 30 | glow char | `1`–`9`, `X`, or `0` — cosmetic "GLOW UP" state; Wyft no longer sends it |
| 31 | guild-free flag | `1` = this driver's guild rides free |
| 32 | realm claim tag | ruleset code + server id, e.g. the shape `B6939` — a claim about which world the sender is in; informational only |
| 33 | event flag | `1` = a network-wide promotional fare hour is active |
| 34 | VIG proof held | `1` = sender holds a VIG proof — **ignore (§7)** |
| 35 | scale pass | on channel copies only: names of drivers speaking on the sender's *other* channel name, packed into what space remains |

**Price floors (a dialect difference that matters):** a Wuber 4.2.0
receiver **drops any advert priced below 5000 copper (50 s)** — that is a
receiver-side rule (`MIN_PRICE_HEARD`), while a Wuber *driver* cannot set
a price below 10000 (1 g). Wyft has **no floor on either side**: its
drivers may advertise 0 and its riders accept 0. SPEC §7.12 already
decides PortalPool's posture: fares cross exactly as advertised,
including 0 outbound, and if Wuber clients drop a cheap Bridge advert
that is their behaviour. The Bridge must not reprice.

**Order number (field 26):** every `D` and `X` a client sends carries a
sequence number equal to max(previous + 1, seconds since 2026-11-01
00:00 UTC), persisted per character across sessions. Receivers drop a
`D`/`X` that a later-numbered one from the same sender has overtaken
(this kills stale copies arriving late via different routes). The Bridge
must generate these on send and honour them on receive.

### 4.2 `X` — sign-off

`X~1` on the channel, no fields (a whispered/numbered copy carries the
order number in field 26, as §4.1). Removes the driver from every list
that hears it. Exempt from the channel budget (§1.6).

### 4.3 `Q` — question ("who is out there?")

Routes: channel, whisper, community, guild/party/raid. A driver answers a
`Q` by whispering its `D` back. Base layout:

| # | Field | Meaning |
|---|-------|---------|
| 1 | on-network flag | `1`/`0`; empty on channel copies |
| 2 | emblem hide | `0` = asker's Pioneer emblem hidden |
| 3 | VIG claim | `1` = asker claims VIG — **ignore (§7)** |
| 4–6 | — | **deliberately empty.** In Wuber 2.6.4 these held list-question codes; putting anything there changes the question's meaning for old drivers. The call variant (below) reuses 4–6 differently — the two are told apart by field 5 |
| 7 | version | asker's version string — never act on it (§7) |
| 8 | cold-ask id | ≥ 4 alphanumeric chars, or empty; identifies a cold ask (§6) |
| 9 | realm claim tag | as §4.1 field 32; only sent with a version present |
| 10 | — | empty in the base question |
| 11 | proof request | `1` = "send your VIG proof" — **ignore (§7)** |

**Call variant (Wuber 3.0.0+, absent from the Wyft dialect):** field 4 =
the wanted place's travelling name, field 5 = the literal letter `w`,
field 6 = try number `1`–`3`, field 8 = a 4-char call id, field 10 =
empty, the literal `+` (pass it on), or the original caller's name in a
passed-on call. A call is a rider asking the network to *fetch* a driver
for a named place rather than listing who exists.

### 4.4 `K` — gossip (name suggestions)

Whisper (also heard over guild/party/raid). Up to 8 fields, each a driver
**name** ("Firstname Surname"), optionally suffixed `:minutes` — how long
ago the sender last directly heard that driver's own advert.

Semantics are strict: a `K` only *suggests names to ask* with a `Q`.
Price, state and destination are never taken from a `K`; a name becomes
an offer only when that driver answers with its own `D`. The Bridge must
keep exactly this posture (it is also PortalPool's native R2 rule:
gossip is second-hand until confirmed first-hand).

### 4.5 Booking kinds (all whisper-only)

**`R` — request (rider → driver)**

| # | Field | Meaning |
|---|-------|---------|
| 1 | ride id | the rider's 6-letter id |
| 2 | destination | the place name **exactly as the driver's advert carried it** |
| 3 | price | fare in copper the rider asks at (normally the advertised fare) |
| 4 | tier | 0–3 (booking priority tier) |
| 5 | rider ride count | rider's lifetime rides, 0–9999, optional |
| 6 | version | rider's version string — never act on it |
| 7 | — | unused (legacy raincheck id; not read) |
| 8 | rider's own offer | copper, optional (an "offers" variant: the rider naming their own price) |
| 9 | group flag | `g` = this is about a ride already grouped/finished, not a new request (Wuber 3.0.0-era; not in the Wyft dialect) |

Driver-side answers: `N price` if the fare is below 5000 or below the
driver's own price (Wuber drivers only — Wyft has no floor); `N full`
when the driver already holds 20 open incoming requests; `N hold` (or
`busy`, for pre-2.7.0 riders) when the same rider is asking too fast.

**`A` — accept (driver → rider):** field 1 ride id, 2 agreed price in
copper, 3 ETA in seconds (0–3600), 4 empty, 5 `1` = fare locked to the
promotional hour. The agreed price may be *lower* than asked; a rider
rejects (and cancels) an `A` naming *more* than they asked. A price of 0
means the driver covers the fare (gift and crew rides stay 0).

**`N` — decline (driver → rider):** field 1 ride id, 2 reason — one of
`busy full closed blocked price helper crew hold group invite` (unknown
reasons read as `busy`), 3 optional: the word `closed`, sent with the
reason as `busy`, meaning the driver pressed Stop after having invited
this rider.

**`S` — stage (driver → rider):** field 1 ride id, 2 stage — one of
`invited summoning portal arrived paid done failed` (the alias `waiting`
reads as `portal`; extension stages `gift`, and `crew` beside it, are
sent as the stage word with field 3 = `g` for a guild ride on the house),
3 payee full name — who actually casts / is to be paid; empty = the
driver — 4 and on: crew members' full names (about 6 at most, as space
allows). Stages only move forward; a late or out-of-order stage is
ignored by the rider.

**`P` — queue place (driver → rider):** field 1 ride id, 2 position
(1 = next; 1–40), 3 ETA seconds. Sent whenever the place changes, and
re-sent unchanged every ~60 s as a keep-alive.

**`C` — cancel (either direction):** field 1 ride id, 2 optional flag:
`t` = the request timed out (2.9.31+), `n` = the rider declined the
game's summon prompt (Wuber 3.0.0+; not in the Wyft dialect); absent =
plain cancel. A `C` naming an unknown ride id still does work: the
receiver drops any matching state of its own — and a driver that
receives an `A` for a ride it isn't waiting for answers with a `C`.

**`T` — rating (rider → driver):** field 1 ride id, 2 stars (clamped
1–5). Counted once per ride, only from that ride's rider, only for rides
that ended `paid`/`done` (or a landed ride still open).

**`V` — no summon here (rider → driver):** fixed shape
`V~1~nosummon~<rideId>`. Sent once per summon prompt when 20 s pass and
the rider's game never showed a summon. (Pre-2.9 versions of `V` were a
raincheck vocabulary — ask/give/ok/no/void; current clients do not read
those words.)

**`Y` — summon accepted (rider → driver):** one field, the ride id.
Tells the driver's queue the rider took the summon.

**`L` — landed (rider → driver):** one field, the ride id (≤ 24 chars
accepted). The rider's arrival report; feeds the driver's lifetime count
and rank. Heavily rule-gated on the receiving side (must match an
in-progress ride from this client, once per rider per day).

**`G` — ritual tracker (driver → rider):** shape
`G~1~<rideId>~<phase>~<tapped>~<need>~<caster>~<danger>` — sent only to
riders whose `R` announced version ≥ 2.3.0. Phase is one of
`q t c h s f w` (the ritual's progress letters), tapped/need are single
digits 0–9, caster ≤ 24 chars (may be a bare first name), danger 0–2.
At most 45 bytes, sent on change only, ≥ 1.5 s apart, ≤ 15 per ride.
Riders derive a two-word passphrase from ride id + rider name locally;
the `G` stream is what they check it against. The Bridge can treat `G`
as progress detail: a PortalPool rider mid-bridge-ride mainly needs the
`S` stages; `G` is safe to parse-and-ignore in v1 of the Bridge.

### 4.6 Parse-and-ignore kinds

These exist on the wire and a Bridge receiver will meet them. None is
needed for summons; all are dropped after at most a kind check.

| Kind | What it is | Shape sketch |
|------|-----------|--------------|
| `W` | bounty: a want-to-go reward posted for a place (channel + community + whisper) | place (≤ 32 chars), copper, faction `H`/`A`, minutes 1–30; copper 0 cancels it |
| `U` | "BALLER" cosmetic notice (channel + whisper) | ride id, flag `0`–`4`, optional seconds/tip fields (a tip is the literal 25000 in field 3 or 4 when the flag is 1/2). **Not an update message**, despite the letter. Wyft 1.0.10+ removed the feature; the kind may still be parsed there but is inert |
| `VG` | VIG proof (channel + whisper) | §7.1 — **drop on sight** |
| `H` | clickers-wanted crew coordination (channel + whisper) | first field `O`, then a faction letter |
| `E` | WuberEats: courier beacon / "any Mages?" ask (channel + whisper + guild/group routes) | food-delivery side-feature; portals are not summons — out of scope |
| `O` | WuberEats order (whisper) | as above |
| `F` | shared flight-path prices (whisper) | piggybacks on other exchanges |
| `J` | ScrollHop: rides via a Scroll of Liminal Passage between network users (whisper) | not a Warlock summon |
| `M` `Z` `I` | the opt-in "Rings" system (whisper): packed member list (`Z`), code list (`I`), misc (`M`) | a social-graph side system |
| `B` | "booked elsewhere" note (whisper, since 2.2) | legacy; current relevance nil |

### 4.7 Plain-chat fallback (not an addon kind)

Riders whose accounts cannot send addon whispers (trial/veteran
accounts) book by ordinary chat text. The line format, whispered to the
driver as plain text, is:

`WTB summon to <place> for <money>`

where `<money>` is the client's money rendering of the fare (`50s`,
`1g`, `1g50s`; `0g` for a guild ride on the house). Driver clients parse
an incoming line of exactly this shape as a chat request equivalent to
an `R` arriving ~2 s later. Separately, drivers may post public **advert
lines** in ordinary chat; Wuber's own are stamped with the literal tag
`[Wuber]` so that clients can recognise (and skip) them, and the default
advert template reads: *<service> — instant summons to <dest> for
<price>! Whisper me "<keyword>" for an invite.* Whether Wyft stamps its
own advert lines `[Wyft]` was not confirmed from the sources read; its
chat parser still skips `[wuber]`-tagged lines. The Bridge does not need
the chat fallback for v1 (PortalPool users can send addon messages), but
a Bridge *driver* will receive these lines from foreign riders and
should expect them.

---

## 5. The booking state machine, as seen on the wire

A normal ride, in order (all steps whisper except the advert):

1. **Advert.** Driver's `D` is heard (channel, or whispered in answer to
   the rider's `Q`).
2. **Request.** Rider sends `R` (ride id, destination exactly as
   advertised, fare). If no answer: the rider **resends `R` once after
   8 s**; the request **times out at 40 s**. A booking flow tries at
   most **3 drivers**, moving on after **20 s of silence** from each.
3. **Answer.** Driver sends `A` (agreed price, ETA) or `N` (reason).
   On the driver side, an incoming request left unanswered for **30 s**
   is auto-declined with `N busy` (Wuber's own driver mode and Wyft's
   both do this). A driver at 20 open requests answers `N full`; a
   too-cheap fare gets `N price` (Wuber drivers only).
4. **Stages.** After `A`, the driver sends `S` as the ride progresses:
   `invited` → `summoning` → `portal` → `arrived` → `paid` → `done`.
   `failed` is not a step but a reset: the summon didn't go through and
   the ride drops back to `invited`. While the rider waits in line, the
   driver sends `P` on every place change and at least every ~60 s; the
   rider gives up after **150 s of driver silence**. During the cast,
   the driver may stream `G` ritual ticks (§4.5).
5. **The summon itself** is the game's: the driver (or the payee named
   in `S` field 3) invites and casts; the rider's client shows the
   summon prompt. If the rider accepts, they send `Y`. If 20 s pass and
   no summon appeared, they send `V nosummon`. If they decline the
   prompt, the ride ends with `C` (flag `n` in the Wuber 3.0.0+
   dialect).
6. **Arrival and payment.** On landing the rider sends `L`. Payment is
   **through the ordinary trade window — the protocol never moves gold**;
   the `S paid` stage is the driver's word that it happened.
7. **Rating.** After `paid`/`done`, the rider may send `T` with 1–5
   stars.
8. **Cancellation** is possible at almost any point, by either side,
   with a bare `C`.

Timeout summary (seconds): advert repeat 60 ± 10 · driver row stale
150 (whisper rows ~660) · `R` resend 8 · request timeout 40 ·
booking step (per driver) 20 · driver answer window 30 · queue silence
150 · no-summon report 20 · ride restored after a reload if ≤ 600 s old ·
an arrived ride auto-ends after 10 min, or 60 s after the rider leaves
the driver's group/zone.

Rider-side state lifetimes (how long a ride may sit in a state before
the client itself fails it): accepted 120 s, invited 60 s, in-group
600 s, summoning 300 s.

---

## 6. Discovery and bootstrap (how a cold client finds anyone)

- At login and in rounds afterwards, a client whispers `Q` to: players
  it has whispered with in the last 14 days, drivers it already knows,
  its favourites — and the built-in **seed list** (§7.3). Seeds and
  founders get a 30-minute back-off when offline.
- Whisper rounds are small: ≤ 8 questions, 1 s apart; every 60 s while
  the window is open (with an opening burst of up to 40), every 300 s
  while closed.
- Drivers also push: an open driver whispers its own `D` to each founder
  every 900 s (the founders' directory feed, §7.2), and answers channel
  `Q`s subject to the 1-per-15 s rule.
- Answers compound: a `Q` answer is a `D`; a founder's answer may be a
  `K` of names to ask next. Two or three rounds of this is normally
  enough to populate a rider's list — the "gossip mesh".
- The Bridge ships **no** seed list and contacts **nobody** first
  (SPEC §7.14, §7.3): it listens on the walk, asks `Q` only of drivers
  it has already heard or as the native discovery rules permit, and
  treats `K` names as unconfirmed until the named driver answers.

---

## 7. Ignore by design (SPEC §7.14) — what the poison looks like

Everything in this section is real traffic the Bridge **will** receive.
Each item is identified by its exact wire shape so the Bridge can drop
it by construction — no code path may honour any of it.

### 7.1 VIG proofs and proof claims

- **Kind `VG`** (channel + whisper): fields are `2` (a format number), a
  stamp (a checksum over proof + sender name + public key + world), then
  the proof itself in up to 3 fields of ≤ 60 chars each. A proof string
  has the shape `<serial>.<171 base64url chars>`, is bound to one
  character name and one ruleset "world", and is verified against an
  embedded public key (an RSA-style construction: 1024-bit modulus,
  exponent 3, MGF1-SHA-256). **Drop the whole kind.**
- **Claim flags riding on other kinds:** advert field 25 = `1` (claims
  the mark), advert field 34 = `1` (holds a proof), question field 3 =
  `1` (asker claims), question field 11 = `1` ("send your proof").
  Parse the messages for their summon content; never read these fields.
- In Wuber 4.2.0 the mark buys display only (a gold nameplate look); the
  ranking code never reads it. Wyft removed the machinery outright: no
  `VG` kind, fields 25/34 never set. The issuing infrastructure (key,
  minting tooling) nevertheless ships inside Wuber, which is exactly why
  §7.14 names it: a proof is a payload claim about identity/status, and
  identity comes from the transport, never the payload.

### 7.2 Founders and the directory

- Founderhood is a **hardcoded local name list**, not a wire claim: in
  Wuber 4.2.0 the set is four character names — "Anita Lift", "Farra
  Way", "Hayley Cab", "Wuber Rocks" — matched against game-reported
  sender names, and only on the founders' own ruleset. Nothing a sender
  puts in a payload can claim it. Wyft's copy of the list is **empty**:
  no character gets special treatment.
- What founder *clients* do on the wire, which the Bridge will observe
  and must not imitate or honour: they answer a `Q` with a `K` drawn
  from a private directory (up to 8 names, rotating; their unconfirmed
  cap is 150 names vs. the usual 60); drivers announce to them by
  whispering their `D` every 900 s; they are seeded first at login.
- Bridge posture: a `K` is a `K` whoever sent it (§4.4) — suggestions,
  never listings. The Bridge keeps no directory, announces to nobody,
  and gives no sender's gossip more weight than another's.

### 7.3 Seeds

- Wuber 4.2.0 ships a built-in list of **30 driver names for EU-PvE
  only**; every other ruleset's list (EU-PvP/RP/RPPvP/HC and all US
  lists) is **empty** in 4.2.0. Wyft ships **all lists empty**. Seeds
  are whispered a `Q` at login like founders.
- There is no "seed message" to drop — the traffic is ordinary `Q`
  whispers aimed at listed names. What §7.14 forbids is the *list*: the
  Bridge ships none and never whispers a stranger merely because some
  list named them.

### 7.4 Version and update claims

- **There is no update message kind.** Version claims are piggybacked
  fields: advert field 11, request field 6, question field 7. (Kind `U`
  is *not* an update message — it is the cosmetic notice of §4.6.)
- Wuber's belief rule for "a newer version exists": the claim is
  believed if the sender is a founder, **or** at least 2 distinct
  players have said that-or-higher within 24 h (once more than 6
  players have reported, at least a third of them), and never more than
  1 major version above one's own. `-dev` versions are never heard.
- Bridge posture (§7.14, §7.7): version fields are parsed only to know
  what dialect features a peer might speak (e.g. whether `G` may be
  sent, §4.5). Nothing heard on this wire may feed a PortalPool version
  notice, corroborate one, or change Bridge behaviour beyond dialect
  feature-gating.

---

## 8. Wyft vs. Wuber 4.2.0 — and what the Bridge targets

Wyft 1.0.12 is a fork of **Wuber 2.9.31** (December 2026), not of 4.2.0.
The shared core is therefore the 2.9.31 protocol: same prefix (`WUBER`),
same protocol number (1), same framing, same kinds, same advert field
layout through field 35 (including the order number at 26, channel place
at 27, realm tag at 32, scale pass at 35). The deltas:

| Area | Wuber 4.2.0 | Wyft 1.0.12 |
|------|-------------|-------------|
| Wire version string | `4.2.0` | **`2.9.31`** — Wyft kept the fork base's number on the wire; its release number (1.0.12) appears only in its `.toc`. A peer's version field therefore does **not** tell you which addon they run |
| Channels | the `Wuber…` walk (+ `WuberNet` on demand) | its own `Wyft…` walk (+ `WyftNet` legacy), **plus** copies of everything onto the Wuber walk, and listen coverage of both walks |
| Fare floor | drivers can't set < 10000; receivers drop adverts < 5000 | **none on either side** (`MIN_PRICE = 0`; no heard floor). Free summons are normal traffic |
| Founders | 4-name hardcoded set with directory behaviour | the set is **empty**; no crown, no directory, no tie-breaks |
| Seeds | 30 names, EU-PvE only | **all lists empty** |
| VIG | proofs (`VG`), claim flags, gold-nameplate display | **removed entirely**: no `VG`, fields 25/34 never set |
| Cosmetics | GLOW UP (advert field 30), BALLER notices (kind `U`) | removed in 1.0.10–1.0.12; field 30 absent, `U` inert |
| Post-2.9.31 features | call questions (§4.3), `C` flag `n`, `R` field 9 `g` | **absent** — the fork predates them. Wyft riders don't send calls and don't flag prompt-declines |
| Ranking (local only) | price, then standing rules incl. VIG/founder effects in display | own favourites first, then cheapest; recent let-downs lower. Not a wire property — noted because it shapes what Wyft *riders* do with Bridge adverts: they sort by fare |

**Targeting (SPEC §7.15: Wuber 4.2.0 / Wyft 1.0.x).** On the wire there
is effectively **one dialect**: proto 1, the §4 layouts. The Bridge
should:

1. Speak and listen on the **Wuber walk** (that is where both
   populations are reachable; §1.2). Joining the Wyft walk as a second
   listening name is optional redundancy.
2. Send the shared core only: advert fields through 24 plus 26/27 as
   applicable; never set 25/34 (VIG), and treat 28–33/35 as
   optional colour it may send (29/32) or skip.
3. Accept both dialects' traffic: fares of 0 are valid (Wyft), the
   5000-copper heard-floor is **not** applied to Bridge intake (that is
   a Wuber-receiver rule, not a wire rule — and §7.12 forbids repricing
   or filtering by it), call questions and `C~…~n` may arrive from
   Wuber 4.x riders and must parse even though Wyft never sends them.
4. Expect a Wyft driver's version field to say `2.9.31` forever. Do not
   feature-gate anything the Bridge *receives* on version fields; gate
   only what it *sends* (e.g. send `G` only to riders announcing
   ≥ 2.3.0, per §4.5).
5. Degrade silent on incompatible change, per §7.15: an unknown kind or
   a proto > 1 is already a drop by the framing rules (§1.1); anything
   weirder stops translation, never errors.

---

## 9. Test fixtures (constructed)

All strings in this section were **constructed by hand from the formats
above** for use as Bridge test fixtures. They are not captures. Names,
places, ids and numbers are invented; field-by-field keys follow each
string. The prefix is `WUBER` for all of them; the route column says
where the message would travel.

**F1 — full driver advert (channel, Wuber walk).** Sender: "Bea Stone".

```
D~1~Ratchet~1456~512~487~10000~~open~1~5~H~4.2.0~star~2~1~CAMWOW EU5 Realm 5 PvE~1~~~1~~120~37~Back in 5~~~5234567~1~~B~~~B6939
```

Key: 1 Ratchet · 2 map 1456 · 3 x 512 · 4 y 487 · 5 price 10000 (1 g) ·
6 service (empty) · 7 open · 8 team 1 · 9 seats 5 · 10 H · 11 version
4.2.0 · 12 badge star · 13 queue 2 · 14 on-network 1 · 15 realm name ·
16 listed 1 · 17 summoner (empty) · 18 danger (empty) · 19 passphrase 1 ·
20 emblem (absent) · 21 avg summon 120 · 22 lifetime 37 · 23 note
"Back in 5" · 24 on-call (empty) · 25 VIG claim (empty) · 26 order
5234567 · 27 channel place 1 · 28 riders ahead (empty) · 29 ruleset
code B · 30 glow (empty) · 31 guild-free (empty) · 32 realm tag B6939 ·
33–35 absent.

**F2 — minimal advert (channel).** Price exactly at the Wuber heard
floor; a Wuber receiver keeps it, and so must the Bridge.

```
D~1~Ratchet~1456~512~487~5000~~open
```

**F3 — free advert, Wyft dialect (channel, copied from the Wyft walk).**
Price 0 and version `2.9.31` are both normal here.

```
D~1~Ratchet~1456~512~487~0~~open~~~~2.9.31
```

(Fields 8, 9, 10 empty; field 11 is the version.)

**F4 — sign-off (channel).**

```
X~1
```

**F5 — plain question (channel).**

```
Q~1
```

**F6 — whispered question with a cold-ask id (whisper).**

```
Q~1~1~~~~~~4.2.0~a1b2~B6939
```

Key: 1 on-network 1 · 2–6 empty · 7 version 4.2.0 · 8 cold-ask id a1b2 ·
9 realm tag B6939.

**F7 — question carrying a VIG-proof request (whisper) — the Bridge
answers the question and drops the request.** F6 with field 11 set:

```
Q~1~1~~~~~~4.2.0~a1b2~B6939~~1
```

**F8 — call question, Wuber 3.0.0+ dialect (whisper).**

```
Q~1~~~~Ratchet~w~2~4.2.0~c3d4
```

Key: 1–3 empty · 4 place Ratchet · 5 `w` · 6 try 2 · 7 version 4.2.0 ·
8 call id c3d4.

**F9 — gossip (whisper).** Two names heard, one 4 minutes ago, one 12:

```
K~1~Bea Stone:4~Cy Vale~Dee Lark:12
```

**F10 — a complete booking (all whisper).** Rider "Rob Fen", driver
"Bea Stone", ride id `xKqPzA`.

```
R~1~xKqPzA~Ratchet~10000~1~12~4.2.0
A~1~xKqPzA~10000~240
S~1~xKqPzA~invited~Bea Stone
P~1~xKqPzA~2~300
S~1~xKqPzA~summoning~Bea Stone
G~1~xKqPzA~t~2~3~Bea~0
S~1~xKqPzA~portal~Bea Stone
Y~1~xKqPzA
S~1~xKqPzA~arrived~Bea Stone
L~1~xKqPzA
S~1~xKqPzA~paid~Bea Stone
S~1~xKqPzA~done~Bea Stone
T~1~xKqPzA~5
```

(`R` key: ride id · destination · price · tier 1 · rider rides 12 ·
version. `A` key: ride id · agreed price · ETA 240 s. `G` key: ride id ·
phase t · tapped 2 of 3 · caster "Bea" · danger 0.)

**F11 — declines and cancels (whisper).**

```
N~1~xKqPzA~price
N~1~xKqPzA~full
N~1~xKqPzA~hold
C~1~xKqPzA
C~1~xKqPzA~t
C~1~xKqPzA~n
```

**F12 — no-summon report (whisper).**

```
V~1~nosummon~xKqPzA
```

**F13 — VIG proof (channel or whisper) — drop on sight.** Schematic: the
stamp and proof chunks are abbreviated; real ones are longer.

```
VG~1~2~a91f~12345.abcdefghij~klmnopqrstuv
```

**F14 — bounty (channel) — parse-and-ignore.**

```
W~1~Ratchet~25000~H~15
```

**F15 — plain-chat fallback lines (ordinary chat, not addon messages).**

```
WTB summon to Ratchet for 1g
[Wuber] Wuber - instant summons to Ratchet for 1g! Whisper me "summon" for an invite.
```

---

## 10. Open unknowns

Things the sources read do not settle; each is a place the Bridge
implementation should be conservative until live traffic answers it.

1. **Community route on Forever.** The club-stream transport is flagged
   unproven on this client by the source itself. Whether Forever builds
   support it at all is untested here.
2. **Wyft's own advert tag.** Wyft's chat parser skips `[wuber]`-tagged
   lines; whether Wyft stamps its own public advert lines `[Wyft]`,
   `[Wuber]`, or nothing was not confirmed from the sources read.
3. **Ruleset-code letters.** Advert field 29 / the letter inside the
   field-32 realm tag come from a client-internal code table not fully
   reproduced here; treat both as opaque strings.
4. **The places table.** The full list of valid place wire names (and
   which names older clients need zone-substituted, §3) lives in the
   foreign clients' data files. The Bridge's name mapping will have to
   be built from PortalPool's own destination list plus live
   observation; an unmapped name must be dropped, not guessed.
5. **Exact `G` phase semantics.** The phase letters' order and the
   passphrase derivation are used by riders to verify a cast is really
   for them; the derivation inputs (ride id + rider name) are known but
   the exact construction was not documented here. A Bridge v1 that
   ignores `G` (§4.5) doesn't need it; a Bridge driver that wants Wyft/
   Wuber riders to see ritual progress would.
6. **How full the walks actually are.** Channel population, and how far
   up the walk real drivers sit at real hours, is empirical. The Bridge's
   listening strategy (place 1 first, follow the voices) follows the
   foreign clients' own, but live Forever numbers may differ.
7. **Post-1.0.12 Wyft / post-4.2.0 Wuber.** Both projects are live; the
   continuation of Wuber itself had already moved past 4.2.0 by the
   time of writing. §7.15's re-pin rule applies: this dossier describes
   the pinned snapshot, and drift is absorbed by the drop rules until a
   re-pin says otherwise.
