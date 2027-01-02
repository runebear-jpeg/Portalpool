# PortalPool — Build Notes

Readings taken where SPEC v0.3 (draft) was silent, ambiguous, or in
tension with itself, plus implementation choices the spec left open.
Rule followed throughout: the most literal reading wins; nothing here
invents a rule. Each item is a candidate for a spec amendment.

1. **Food and water.** The build brief mentioned Mage food & water, but
   SPEC 2.2 puts food/water delivery explicitly out of scope for v1.0.
   The spec governs: v0.1 offers SUMMON and PORTAL only.

2. **Protocol citation.** The brief cited "SPEC section 9" for the
   protocol; the protocol is section 7 and section 9 is the technical
   architecture. Followed section 7 for the wire and section 9 for the
   module layout (Core / Net / UI, ranking isolated in `Net/Rank.lua`).

3. **Service name (7.4 vs 7.5).** Section 7.4 fixes the advertisement's
   fields — protocol version, service, destination, fare, state,
   timestamp, "no other fields" — while 7.5 mentions a provider's
   service name as the one free-text field the protocol carries. The
   explicit field list wins: v0.1 transmits no service name and stores
   none. If one is wanted, an amendment must say which message carries
   it. (T4 is unaffected: nothing is filtered; the field simply does not
   exist yet.)

4. **Service-specific destinations (4.2, 4.3, 5.1, 8.3).** Mage
   portals use the six classic capital destinations supported by their
   Portal spells and are bound to the Mage's current zone. The wire
   destination encodes both capital and source zone as
   `portal:<capital-id>:<GetRealZoneText()>`; riders must be in that zone
   to request the portal. Warlock summons use the current game zone,
   encoded as `zone:<GetRealZoneText()>`; this lets summon offers work
   outside the portal list without inventing a bundled list of every
   zone. A zone change withdraws and closes either kind of active offer
   and cancels bookings tied to the old location. The game-reported zone
   text is carried as location data, not provider-authored text.
   The route encoding is protocol v2; v1 Summon messages remain usable,
   while v1 Portal offers are ignored because they cannot prove the Mage's
   source zone.

5. **Discovery transport (Q2).** Took the draft default: whispers plus
   guild/group channels. No hidden custom channel in v0.1.

6. **Advertisement refresh cadence.** Section 5.1 fixes a 30-minute
   expiry but no refresh rate. Chosen: re-advertise every 5 minutes
   while Open or Busy, and immediately on any offer or state change.

7. **Offer TTL clock.** Expiry is measured from local receipt time, not
   the advertisement's timestamp field (sender clocks may skew). The
   timestamp is still carried, per 7.4.

8. **Gossip vs. impersonation hygiene (7.3 vs 7.8).** Gossip messages
   necessarily name third-party providers, while 7.8 says identity
   claims inside payloads are never honored. Reading: a gossip entry is
   second-hand data (input R2), never identity proof; it cannot upgrade
   an offer's confidence, and first-hand status comes only from the
   provider's own message, where the game verifies the sender.

9. **One outbound ride at a time (rider side).** A v0.1 implementation
   constraint of the minimal UI, not a protocol or spec rule. The
   provider side queues multiple incoming requests. Lifting this needs
   no protocol change.

10. **Trade pre-fill (5.6).** Not attempted in v0.1: whether an addon
    may call the trade-money setter on the Forever client is unverified
    from outside the game. PortalPool displays the booked fare in chat
    when a trade opens with the ride's counterparty; the player types
    the amount and confirms. If the API proves permissive in-game, a
    later version may pre-fill — still never confirm.

11. **Group invite (5.3).** The Drive panel's Invite button calls
    `C_PartyInfo.InviteUnit` (falling back to `InviteUnit`) at the
    provider's own click, and prints the rider's name if neither exists.
    Unverified in-game; worst case it degrades to the printed name.

12. **R6 hash details (6.2).** The hash is djb2 over
    `riderName .. "+" .. providerName`, names exactly as the game
    reports them (no case folding). A final provider-name comparison
    exists in Rank.lua only as a strict-ordering guard for the
    (near-impossible) case of two identical hashes; it can only order
    offers that every published input already tied.

13. **Version news vehicle (7.7).** The advertisement's field list (7.4)
    has no room for an addon version, so the version rides in the HELLO
    message. The corroboration rule itself — three or more distinct
    players, 24 hours, one notice per day — is implemented exactly as
    written.

14. **Cancel reason codes (5.5, Q6).** Presets only, per the draft:
    0 none, 1 changed plans, 2 took another offer, 3 no longer
    available. No free text is carried by any v0.1 message.

15. **Portal fares (Q9).** v0.1 books per rider at the advertised fare —
    the literal 5.2 reading ("the fare confirmed is the fare owed"). A
    Mage may accept several riders for one cast, each on their own
    booking; per-cast group pricing is reserved as an open question
    in the spec (Q9), not something the code decides.

16. **Ratings display (5.7, 6.2 R4).** The rider's own average rating of
    a provider is shown in that rider's own offer list (the one place
    5.7 permits) and feeds R4. It is never transmitted.

17. **`.toc` set.** Both `PortalPool.toc` and `PortalPool_Forever.toc`
    ship with identical contents; the Forever client picks the
    flavor-specific file, and `## AllowLoadGameType: forever` keeps the
    addon from loading anywhere else. No bundled libraries (spec 9.2):
    v0.1 needs none, so there are no Dependencies to declare.

18. **Names as keys (7.8).** Player names are used verbatim, exactly as
    the game's sender field and UnitName report them — no case folding,
    no realm normalization. Self-consistent within a client, which is
    all v0.1's local data requires.

19. **Retained protocol diagnostics and bounded sends (release-hardening
    reading).** The transport records malformed-message and dropped-send
    reasons locally, rejects malformed known-message fields, and keeps a
    bounded 100-message queue. Cancel reasons remain optional as specified.
    This follows
    the useful "retain partial evidence and report the measured limit"
    pattern in rea-agents 7.2.0 without changing the wire protocol or
    ranking inputs. It does not transmit diagnostics.

20. **Acceptance clocks and inbound expiry.** Both sides now stamp
    acceptedAt when ACC activates a ride, so the existing 20-minute
    expiry clock works in both directions. Provider-side inbound requests
    also expire after the published 60-second answer timeout.

21. **List paging (UI fix).** Only four offer rows fit above the Ride
    panel's bottom panel; rows five and six rendered behind it. The
    offer list now pages at four with prev/next controls in the offer
    header and an "N offers · p/q" count when more than one page
    exists. The Drive request queue pages the same way at two per
    page with a page label, so the status count and the reachable
    rows agree.

22. **Drive fare reflow (UI fix).** The fare boxes and their unit
    labels sat below the request-queue panel's top edge and were
    drawn underneath it. The fare block moves up into the space
    under the destination grid, and both Drive side panels end
    exactly at the queue panel's top edge. No element is drawn
    underneath another panel.

23. **Drive class gate (UI fix).** Characters who are neither warlock
    nor mage get an inert Drive panel: service/destination buttons,
    availability, Save, and the fare boxes are disabled, and the save
    and availability actions refuse with a printed reason. A listing
    the character cannot perform must not be advertiseable. UI-level
    only; State and the protocol are unchanged.

24. **Backdrop repaint caching (UI fix).** StyleButton, the
    destination grids, and the offer rows repaint their backdrops
    only when their visual state actually changes, instead of on
    every Refresh.

25. **Fare sanity; frame position (UI fix).** The fare-validation
    work already clamps silver and copper to 0–99 at save time, so
    the stored fare is always normalized; no separate display
    normalization is needed. Frame position is deliberately NOT
    persisted: SPEC 8.1 fixes the PortalPoolDB shape, so remembering
    the window position is a spec change, not a UI fix.

27. **In-game layout fixes (Jan 2, 2027).** First real-client test
    found two defects the harness cannot see. (a) The Ride destination
    list used UIPanelScrollFrameTemplate, whose scrollbar chrome
    renders at the scroll frame's right edge — x=530, straight into
    the offers column, sitting on the AVAILABLE PROVIDERS header.
    Replaced with a plain ScrollFrame plus an OnMouseWheel handler;
    no visible scrollbar, nothing outside the list's own area.
    (b) The Drive destination grid reused the Ride grid's card metrics
    (106 wide, 112 pitch = 330 total) inside a 332-wide panel at a
    16px inset, so the third column overflowed the panel border by
    ~14px. UpdateDestinationGrid gained a compact mode (98 wide, 104
    pitch) used by both Drive call paths.

28. **Green suite; three cleanups (Jan 2, 2027).** The one red check
    ("fares: a 0-copper offer advertises as 0") was a test-harness
    artifact, not a product bug: the check reset OUTBOX while older
    messages still sat in Transport's token-bucket queue, and the
    following Flush() drained a stale 2500-copper PORTAL advert into
    the fresh OUTBOX ahead of the new 0-copper one, so FindSent("ADV")
    matched the stale advert. Test-side fix only: Flush() before the
    OUTBOX reset, the drain pattern the harness already uses
    elsewhere. Suite now runs 93 pass / 0 fail. Cleanups, all
    behavior-identical: OnHello no longer redeclares
    recipientProtocol (the second local held the identical value);
    the myOffer.dest comment in State.lua now says what dest actually
    is (portal: places table id; summon: zone-encoded id); NameKey's
    dead `or ""` is gone (PlainString with a "" fallback can never
    return nil).
