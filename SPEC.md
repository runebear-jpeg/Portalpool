# PortalPool — Specification

**Version:** 0.2 (DRAFT — for review; nothing in this document is final until v1.0 is approved)
**Date:** 2027-01-01
**Status:** Draft spec. This document is the binding contract for any PortalPool build. Changes require a version bump of this spec and a changelog entry in §14. No rule changes mid-release.
**License of the future code:** GNU GPL-3.0 (see §11).
**Companion document:** `AUDIT.md` (the Wuber 4.2.0 audit this spec is written against).

---

## 1. Product definition

1.1 **PortalPool** is a free World of Warcraft: Forever addon (client 1.60.1, Interface 16001 at spec time) that operates a two-sided booking network for player-provided travel services:

- **Summoners** — Warlocks offering Ritual of Summoning rides to stated destinations for a stated fare in in-game gold.
- **Portal Mages** — Mages offering portals to stated destinations for a stated fare in in-game gold.
- **Riders** — any player who books a summon or a portal through the network.

1.2 PortalPool's reason to exist is trust: it is the successor to Wuber (development ended 2026-12-31) built on the rule that **everything the software does to order, price, or promote an offer is published in this spec and visible in the code**. There are no hidden inputs. Ever.

1.3 PortalPool is a booking and coordination layer only. It never casts spells, never moves gold, and never accepts a trade or a summon on the player's behalf; the game's own protected actions remain the player's clicks (see §8.4).

## 2. Scope

2.1 **In scope for v1.0:**

- Provider offers for (a) Warlock summons and (b) Mage portals, each with destination, fare, and availability state.
- Rider browsing, ranking (§6), booking, cancellation, arrival confirmation, and optional rating (§5).
- Discovery of providers without any hardcoded player names (§7.3).
- Payment coordination through the ordinary trade window (§5.6).
- Distribution via CurseForge (§11).

2.2 **Out of scope for v1.0** (may be proposed only by spec amendment): food/water delivery (WuberEats' niche), flight-path timetables, group/crew tooling beyond the two clickers a summon requires, cross-realm play, any web service or account system, any feature requiring data to leave the game client.

2.3 PortalPool has no server component. All state lives in the client and in addon messages between clients. There is no telemetry.

## 3. Transparency Non-Negotiables (hard rules)

These rules override any other section. A build that violates one is not PortalPool, whatever it calls itself.

- **T1 — No hidden priority.** The complete set of inputs to offer ranking is the list in §6.2. No identity, status, history, payment, donation, or relationship of any player may add an input. There is no founder, no VIG, no pioneer, no seed, no verified class of provider.
- **T2 — No hardcoded player names.** The shipped source contains no character names of real players in any functional role (no bootstrap lists, no allowlists, no blocklists, no easter-egg privileges). Test fixtures use invented names only.
- **T3 — No fare floor set by the software.** A provider may set any fare from 0 (a free ride) upward. PortalPool publishes no minimum fare and never rewrites a player's saved fare. (Whether any floor exists at all is Open Question Q3; the default under this draft is *none*.)
- **T4 — No word filtering.** PortalPool does not block, rewrite, or penalize any word in a provider's service name, advert line, or messages — including "cheap". The only text constraints are the game's own chat rules and the technical length limits in §7.5.
- **T5 — No obfuscation.** All shipped Lua is plain, commented, human-readable source. No encoded payloads, no string-built code, no `loadstring` of remote or stored text. (Blizzard policy also requires this; see §10.)
- **T6 — No remote authority.** No player's client can change another client's behavior, beliefs about versions, or data, beyond the booking messages defined in §7. Version news travels by the corroboration rule in §7.7 or not at all; no identity is trusted by name.
- **T7 — No silent data collection.** PortalPool sends only the protocol messages defined in §7. It sends nothing to any specific player except counterparties to the user's own bookings and the discovery traffic defined in §7.3. Saved data is listed exhaustively in §8.
- **T8 — Public source, public process.** The full source is public under GPL-3.0 from the first public release, in a public repository, with the changelog discipline of §12. Anyone can verify T1–T7 by reading it; the design must keep that verification *easy* (small core, named modules, the ranking function in exactly one place).

## 4. Roles

4.1 **Rider.** Any character with PortalPool installed. Needs no class requirement.

4.2 **Summoner.** A Warlock who knows Ritual of Summoning. Registers offers per destination (§5.1). A summon requires two clickers at cast time; PortalPool coordinates asking, it does not conjure clickers.

4.3 **Portal Mage.** A Mage who knows the relevant Portal spell. Registers offers per destination (§5.1).

4.4 One character may hold both provider roles only if it has both classes' spells (in practice: one role per character). A player may ride and provide on different characters; roles are per-character state.

4.5 **No other roles exist.** There is no admin, moderator, founder, or support role inside the software. Support happens out of game, on the distribution page.

## 5. Flows

### 5.1 Offer a ride (provider)

1. Provider opens the Drive panel and selects service type (Summon or Portal), destination (from the places table, §8.3), and fare in copper (0 allowed; see T3).
2. Provider sets availability: **Open** (accepting bookings now), **Busy** (in service; visible, not bookable), or **Closed** (not advertised).
3. While Open or Busy, the client advertises per §7.3–7.4. Closing, logging out, or the offer expiring (30 minutes without refresh) ends the advertisement.

### 5.2 Request a ride (rider)

1. Rider opens the Ride panel, selects a destination and service type.
2. The client lists matching offers ranked by §6, showing for each: provider name, fare (exact, as set — the compared fare *is* the shown fare), availability state, and first-hand/second-hand confidence (§6.2, input R2).
3. Rider selects one offer and confirms the fare shown. **The fare confirmed is the fare owed**; the booking message (§7.6) carries it, and neither side's client may present a different number later.

### 5.3 Accept / decline (provider)

1. The provider's client presents the booking (rider name, destination, fare). Provider accepts or declines; no auto-accept in v1.0.
2. On accept: the provider invites the rider to a group (the provider's click; the addon prepares, the player sends). For summons, the provider gathers two clickers by ordinary means; PortalPool shows a clicker checklist only.
3. Declines and timeouts (60 seconds unanswered) return the rider to the list with the offer marked as let-down *for that rider only* (§6.2, input R5).

### 5.4 Complete

1. Summoner casts Ritual of Summoning / Mage casts Portal (protected actions: the provider's own clicks).
2. Rider takes the summon/portal. On zone-in at the destination, the rider's client offers a one-click **Confirm arrival**; confirming sends the arrival message (§7.6) and unlocks rating.
3. Payment per §5.6. A ride with no arrival confirmation within 20 minutes of accept expires as *uncompleted* on both clients; no rating, no record beyond the local trip log (§8.2).

### 5.5 Cancel

- Rider may cancel any time before arrival: sends the cancel message; the provider's queue slot frees immediately.
- Provider may cancel any time before casting: sends the cancel message with an optional preset reason (no free text in v1.0 — see Q6).
- A cancellation is never penalized in ranking. Only a completed-ride no-show pattern *by the rider's own experience* feeds input R5, and R5 is strictly local and per-rider (§6.2).

### 5.6 Payment

1. Payment is ordinary player-to-player trade in in-game gold, initiated and confirmed by the players in the game's trade window.
2. PortalPool may pre-fill the trade amount with the booked fare as a convenience where the API permits, and must display the booked fare beside the trade window. It must never confirm a trade.
3. PortalPool takes no cut, fee, or percentage of any fare. There is no mechanism by which value flows to the developers through the software.

### 5.7 Rating (optional, local-first)

After a confirmed arrival, the rider may rate the provider 1–5. Ratings are stored locally and are shown only as an aggregate **in the rider's own future lists** (input R6, §6.2) unless and until a future spec version defines a gossiped aggregate with published math. No rating data is transmitted in v1.0.

## 6. Ranking and ordering rule (exact)

6.1 Ranking is computed identically by every client from the inputs below. The ranking function lives in one module (`Net/Rank.lua` in the reference layout, §9) and nowhere else.

6.2 **The complete input list.** For a rider viewing offers for one destination, each offer has:

- **R1 — State:** Open = 0, Busy = 1. (Closed offers are not listed.) Smaller ranks first.
- **R2 — Confidence:** first-hand (this client received the provider's own advertisement) = 0; second-hand (learned via gossip) = 1. Smaller first.
- **R3 — Fare:** the provider's stated fare in copper, exactly as advertised. Smaller first. The fare compared is the fare displayed; no queue, load, or demand adjustment is applied, ever.
- **R4 — Own rating:** this rider's own past average rating of this provider, if any (higher first); unrated = neutral (treated as 3.0 for ordering only, never displayed as a rating).
- **R5 — Own let-down:** a provider who declined or timed out *this rider's* booking within the last 24 hours ranks after all who did not. Binary, local, expires.
- **R6 — Tie-break:** a hash of the viewing rider's own character name + the provider's name, ascending — deterministic for that rider, different across riders, so ties rotate by viewer and no provider is first for everyone.

6.3 Sort order: R1, then R2, then R5 (not-let-down first), then R3, then R4, then R6. That is the whole rule. (Ordering of R3/R4 relative to each other is Open Question Q4; this draft puts fare first because PortalPool's founding complaint was price games.)

6.4 **Forbidden inputs** (non-exhaustive, by T1): provider identity or account; donation or payment history to anyone; install age; lifetime ride counts except as *displayed* information (never ordering); guild membership except a guild-only visibility filter the rider sets themselves; time of day or promotional windows (no "happy hour" ordering effects); fare level relative to other providers (no anti-undercut demotion — a 1-copper offer ranks by the same rules as any other).

6.5 The rider may re-sort their *view* by fare or by rating alone; the default order and any auto-suggested "book this one" action always use §6.3.

## 7. Protocol design

7.1 PortalPool speaks its own protocol as its primary and home protocol. Since spec v0.2 it also speaks the Wuber network's protocol through one bridge module, for the summon service only, under §7.9–§7.15 (Q1, decided 2027-01-01). The native protocol is the product; the bridge is an adapter to someone else's network and is designed to be removable without touching it.

7.2 **Prefix and channels.** Addon-message prefix: `PORTALPOOL` (registered via `C_ChatInfo.RegisterAddonMessagePrefix`). Discovery transport: whispers and guild/group channels in v1.0. Whether to also run a hidden custom chat channel (Wuber's `WuberNet` model) is Open Question Q2 — the channel model is what made Wuber's discovery robust and is also its largest patch-risk surface (AUDIT §3.9).

7.3 **Discovery without names.** A client learns providers from: (a) advertisements overheard on the discovery transport; (b) gossip: clients exchange compact provider tables with peers they are grouped/guilded with or who answer a discovery hello sent to *players the client has actually encountered* (group members, guild roster, recent booking counterparties). No client ships with, or is ever given, a list of strangers to contact. A brand-new install on an empty network sees an empty list until it encounters peers — this cold-start cost is accepted as the price of T2 (see Q5).

7.4 **Advertisement message** (provider → network): protocol version, service type, destination id, fare (copper), state, timestamp. No other fields. In particular: no lifetime counts, no titles, no marks of any kind.

7.5 **Message discipline.** All outbound traffic passes through one rate-limited queue (token bucket; parameters fixed in code and listed in an appendix at v1.0). Maximum message length and field encodings are fixed by the protocol appendix. Free-text fields are not carried by the protocol in v1.0 except a provider's service name, which is length-capped (24 characters) and subject to no content rules (T4).

7.6 **Booking messages:** request (rider → provider: ride id, destination, fare as seen), accept, decline, stage (invited / casting / ready), cancel (either direction), arrival (rider → provider). Ride ids are random per booking; messages about a ride are honored only from that ride's counterparty.

7.7 **Version news.** A client may note "a newer PortalPool exists" only when the same newer version has been reported by **three or more distinct players** in 24 hours, or when the user checks the distribution page. No single report — from anyone — is believed. Update notices are one dismissible line, at most once per day.

7.8 **Impersonation hygiene.** Advertisements are believed only as far as their transport allows (a whisper's sender is game-verified; channel messages carry the game's sender field). PortalPool displays the name the *game* reports, and never honors identity claims inside message payloads.

### The Bridge (Wuber-network interop)

7.9 **Scope: summons only.** The bridge connects PortalPool to the still-running Wuber network (the wire spoken by Wuber 4.2.0 and its continuations, including Wyft) for the SUMMON service only. That network has no portal-booking semantics to bridge to; PortalPool's portal marketplace is native-only by design. Portal bookings never traverse the bridge, in either direction.

7.10 **One module, cuttable.** All bridge behavior lives in a single module (`Net/Bridge.lua` in the reference layout, §9) and counts toward the §9.4 size budget. Deleting the module and its one settings toggle (§7.15) leaves the native protocol, ranking, and UI fully functional. No native code path may depend on the bridge; the dependency runs Bridge → Net → Core, never the reverse.

7.11 **Inbound translation; one ranking.** Bridge-heard summon advertisements are translated into ordinary PortalPool offers and ranked by §6 exactly as native offers are. The ranking function (§6.1) neither knows nor records which transport an offer arrived on, and no origin term may be added to §6.2 on the bridge's behalf — giving native or bridge offers an ordering boost would be a §6 amendment, not a bridge feature. Confidence (R2) is computed from how the offer was learned (first-hand vs. gossip) on whichever network carried it, by the same rule.

7.12 **Fares cross as advertised.** A bridge offer's fare is the fare its provider advertised on their network, displayed and compared exactly (R3). That ecosystem's prices may already carry its own conventions (including its historical floor) before PortalPool ever hears them; PortalPool does not adjust, annotate, or apologize for them. The no-floor rule (T3) governs PortalPool's own offers and saved fares, which the software never adjusts. Outbound, a PortalPool summon offer is advertised onto the bridge network exactly as saved — including a 0-copper fare. If foreign clients clamp, reprice, or ignore an offer, that is their behavior on their client; PortalPool never changes its own saved fare to accommodate it.

7.13 **Bookings across the bridge.** A booking with a bridge provider follows that network's booking flow as observed on the wire. PortalPool's player-protection invariants hold on our side regardless: no auto-accept, no auto-invite, no auto-trade (§5.3.1, §5.6.2, §8.4) — the bridge prepares, the player clicks. Locally, the trip is recorded in PortalPoolDB (§8.1) like any other, and the rider's own rating and let-down marks (§6.2 R4/R5) apply to bridge providers exactly as to native ones.

7.14 **The wire is untrusted.** Everything arriving on the bridge network is hostile-until-parsed: strict field validation of every message, malformed messages dropped and counted (never acted on, never errored on — §12.4's posture, applied to a foreign protocol). Specifically ignored by design, with no code path that can honor them: VIG proofs and proof queries; founder/creator/version-authority claims; seed or directory whispers; update and version announcements (§7.7's corroboration rule applies to PortalPool-native reporters only — nothing heard on the bridge wire can contribute to a version notice). Identity comes from the transport (§7.8), never from payloads. The bridge ships with no list of names to contact (§7.3's rule is unchanged); it listens and speaks only within encounters the native discovery rules already permit.

7.15 **Pinning, degradation, and the switch.** The bridge targets the Wuber-network wire format as observed at Wuber 4.2.0 / Wyft 1.0.x (January 2027). That protocol is a moving target owned by other projects; if it changes incompatibly, the bridge degrades to silent — it stops translating, logs nothing at the player, and the native network is unaffected — until a PortalPool update re-pins it. Bridge failure must never error, delay, or degrade the native path. The bridge is **on by default** and can be turned off in settings (a boolean in PortalPoolDB, §8.1); turning it off stops all bridge traffic immediately. Implementation is fresh, from the protocol as documented in `AUDIT.md` and observed wire behavior — no Wuber or Wyft code is copied (the build-fresh verdict of AUDIT §4 stands; GPL-3.0 on both sides makes interop lawful, originality keeps it ours).

## 8. Data and privacy

8.1 SavedVariables: one table, `PortalPoolDB`. Contents, exhaustively: my offers and settings; my trip log (counterparty name, destination, fare, result, my rating) for the last 90 days; per-provider local notes (my ratings, my let-down marks with expiry); my blocklist (names I chose not to see — my choice, my client only, never transmitted).

8.2 Nothing in §8.1 leaves the client except as the protocol requires during a booking with that counterparty.

8.3 The places table (destinations) is static data shipped in the source: zone/city names and ids only — game data, no player data.

8.4 Protected actions: PortalPool never calls a protected function in a way that acts for the player. Group invites, spell casts, trade confirmations, and summon acceptance are the player's own clicks; the addon may prepare UI affordances only where the API allows insecure preparation.

## 9. Technical architecture

9.1 Single addon, one `.toc`, Interface version tracked to the current Forever client (16001 at spec time). Modules: `Core` (constants, places, guards), `Net` (transport, discovery, booking, rank, and — since v0.2 — `Bridge`, the Wuber-network adapter of §7.9–§7.15), `UI` (ride panel, drive panel, settings), in that dependency direction only (UI → Net → Core). The Bridge sits inside `Net`, depends on Net and Core like its siblings, and nothing in the native modules may depend on it (§7.10).

9.2 **Load order needs no tool and none is part of the product:** the client loads addons alphabetically subject to `.toc` `Dependencies`, and files within the addon in `.toc` order; PortalPool declares any real dependency in its `.toc`, keeps its file list in explicit dependency order, and bundles libraries only as properly declared embedded libraries (own `.toc`/XML include), never as a separate load-order utility.

9.3 Secret-values discipline: every value read from a unit/money/trade API passes through a guard (`issecretvalue` check) before comparison or arithmetic, following the pattern the audit found in Wuber (AUDIT §3.9). Booking state machines must complete out of combat; in combat they queue and resume.

9.4 Size discipline: the v1.0 core (Core + Net) targets under 15,000 lines of Lua. Features that would breach the budget are spec amendments, not quiet additions.

9.5 Tests: the ranking function (§6), fare handling, and protocol parsers ship with runnable out-of-game tests in the repo (Lua, no game required), in the spirit of — but far smaller than — the audited project's suite.

## 10. Blizzard policy compliance checklist

Per Blizzard's UI Add-On Development Policy (the rules that govern Forever):

- [ ] Addon is distributed **free of charge**; no premium version, no paid features, no charge for related services. (§1.2, §5.6.3)
- [ ] Source code is **not hidden or obfuscated**. (T5)
- [ ] **No advertising** of goods or services inside the addon. (§2.2: no web service, nothing to advertise)
- [ ] **No donation requests inside the game.** Any donation link lives only on the distribution page / repository page, never in addon UI, messages, or chat output.
- [ ] No in-addon solicitation of ratings, follows, or off-platform engagement.
- [ ] Addon does not automate gameplay decisions: no auto-accept, no auto-cast, no auto-trade-confirm. (§5.3.1, §5.6.2, §8.4)
- [ ] Addon does not duplicate or imitate Blizzard UI in a deceptive way; PortalPool uses its own name, icon, and visuals.
- [ ] The developers accept that Blizzard may disable any addon functionality at its sole discretion; PortalPool's design keeps the loss surface small (one prefix, published protocol).

## 11. Distribution and licensing

11.1 Distribution via **CurseForge** (Forever game flavour), with the GitHub repository as the canonical source. Releases are built from tagged source; the released zip and the repo tag must match byte-for-byte in the addon folder.

11.2 Code license: **GPL-3.0** (chosen so any fork must stay as open as the original — the property whose absence of *enforcement*, not of license, let Wuber's privileges hide in plain sight; see Q7 for the alternative view).

11.3 The PortalPool name and icon are the project's; forks must use a different name and icon (GPL covers code, not branding).

## 12. Versioning and changelog discipline

12.1 Versions are `MAJOR.MINOR.PATCH`. MAJOR = protocol or spec-rule change; MINOR = new spec-covered feature; PATCH = fixes only.

12.2 Every release ships a changelog in the release notes and in `CHANGELOG.md`, written for players, listing: what changed, what was fixed, and — as a standing section — **"Ranking inputs changed: none"** or an explicit list, which must match §6.2 as amended.

12.3 This spec is versioned with the code. Any release whose behavior differs from the spec version it claims is a defect, full stop.

12.4 Deprecation: a protocol version is supported by the current release and the previous one; older protocol messages are ignored, never errored on.

## 13. Open questions (decisions reserved)

- **Q1 — Wuber/Wyft interop. DECIDED 2027-01-01 (spec v0.2): bridge, not merger.** PortalPool keeps its own protocol as primary and adds one removable bridge module speaking the Wuber network's protocol for summons only, under §7.9–§7.15: bridge offers are translated in and ranked by §6 unchanged, fares cross exactly as advertised in both directions, everything on that wire is untrusted and its privilege machinery (VIG, founder authority, seeds, update claims) is ignored by construction, and portal booking stays native-only. Rationale, in the decider's terms: a booking addon is a network, and an empty list loses to a populated one — but the bridge is an adapter, not an identity: if that network dies or turns dirty again, the module is deleted and PortalPool stands alone. The pre-decision framing is preserved in the v0.1 changelog entry.
- **Q2 — Discovery transport.** Hidden custom chat channel (robust, Wuber-proven, largest patch-risk) vs. whisper/guild/group-only discovery (smaller surface, weaker cold network)?
- **Q3 — Fare floor.** None (this draft, T3), or a published minimum (e.g. 1 copper = effectively none, or a real floor like Wuber's 1g) — and if a floor, may a saved fare ever be adjusted by the software? (This draft: never.)
- **Q4 — Ranking order of fare vs. own rating** (§6.3): fare-then-rating (draft) or rating-then-fare?
- **Q5 — Cold start.** Is the no-seed cold start (§7.3) acceptable, or should discovery also listen to public chat adverts (with the parsing/filtering baggage that brought Wuber its word lists — T4 forbids the filtering half of that baggage)?
- **Q6 — Cancel reasons and any free text** in protocol messages (§5.5, §7.5): presets only (draft), or free text with length caps?
- **Q7 — License.** GPL-3.0 (draft, §11.2) vs. a permissive license (MIT) — GPL keeps forks open; MIT maximizes adoption and lets a future fork close its source.
- **Q8 — Ratings transmission.** v1.0 keeps ratings local (§5.7). Should a later version gossip aggregates (with published math), or is local-only a permanent rule?
- **Q9 — Mage portal specifics.** Portal fares are per-portal-cast (which can carry a full group) vs. per-rider: does a Portal Mage offer carry up to 4 riders per cast at one fare, and how are additional riders priced? (Summons are inherently per-rider.)
- **Q10 — Clicker coordination.** How much should PortalPool help a Summoner find two clickers — a "I can click" availability flag like Wuber's crew system, or nothing beyond the checklist (§5.3.2)?

## 14. Spec changelog

- **v0.2 (2027-01-01):** Q1 decided: Wuber-network bridge (§7.9–§7.15, new). §7.1 amended (own protocol primary; bridge as secondary, summons only). §9.1 module list gains `Net/Bridge.lua`. No change to §6 (ranking inputs unchanged — the bridge may not add an origin term), §3, §5, or §8. All other open questions remain as listed in §13.
- **v0.1 (2026-12-31):** Initial draft, written against `AUDIT.md` (Wuber 4.2.0). All sections provisional pending review; §13 lists the decisions that must be settled before v1.0.
