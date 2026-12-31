# PortalPool — Build Notes

Readings taken where SPEC v0.1 (draft) was silent, ambiguous, or in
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

4. **Places table contents (8.3).** The spec requires a static
   destinations table but does not enumerate it. v0.1 ships 12 classic
   cities and hubs with PortalPool-local ids. Forever's new zones were
   left out because their exact in-game zone text is unverified from
   here, and arrival detection (5.4) matches on zone text. Adding them
   is a data amendment once verified in-game.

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

19. **Ride offers paging (UI fix, PR #1 follow-up).** In the redesigned
    layout only four offer rows fit above the bottom panel; rows five
    and six rendered behind it, visible in the file's own coordinates.
    The list now pages at four with prev/next controls in the offer
    header and an "N offers · p/q" count when more than one page
    exists. The request queue pages the same way at two per page with
    a page label, so the status count and the reachable rows agree.

20. **Drive layout reflow (UI fix).** The destination grid's fourth
    row overlapped the fare controls, and the request-queue panel
    covered the fare boxes' lower half. Drive now uses a compact
    destination grid (smaller cards, tighter pitch), and both side
    panels end exactly at the queue panel's top edge. No element is
    drawn underneath another panel.

21. **Drive class gate (UI fix).** Characters who are neither warlock
    nor mage get an inert Drive panel: service/destination buttons,
    availability, Save, and the fare boxes are disabled, and the save
    and availability actions refuse with a printed reason. A listing
    the character cannot perform must not be advertiseable. UI-level
    only; State and the protocol are unchanged.

22. **Backdrop repaint caching (UI fix).** StyleButton, the
    destination grids, and the offer rows repaint their backdrops
    only when their visual state actually changes, instead of on
    every Refresh.

23. **Fare normalization; frame position (UI fix).** Saving an offer
    rewrites the fare boxes normalized (150 silver becomes 1 gold
    50 silver in the boxes; the stored fare was already correct).
    Frame position is deliberately NOT persisted: SPEC 8.1 fixes the
    PortalPoolDB shape, so remembering the window position is a spec
    change, not a UI fix.
