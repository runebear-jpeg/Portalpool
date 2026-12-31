-- PortalPool -- Net/Rank.lua
-- THE ranking function (SPEC 6). This is the only place in PortalPool where
-- offers are ordered. If it is not an input listed here, it does not move an
-- offer. Anyone can verify that by reading this one file (SPEC T8).
--
-- Complete input list (SPEC 6.2), applied in SPEC 6.3 order:
--   R1 State:      Open = 0 ranks before Busy = 1. Closed is never listed.
--   R2 Confidence: first-hand (the provider's own advertisement) = 0 ranks
--                  before second-hand (learned via gossip) = 1.
--   R5 Let-down:   a provider who declined or timed out THIS rider's booking
--                  in the last 24 h ranks after all who did not. Binary,
--                  local to this rider, expires. (Applied third, per 6.3.)
--   R3 Fare:       the provider's stated fare in copper, exactly as
--                  advertised. The fare compared is the fare displayed; no
--                  queue, load, or demand adjustment is ever applied.
--   R4 Own rating: this rider's own past average rating of this provider;
--                  higher first. Unrated counts as 3.0 for ordering only and
--                  is never displayed as a rating.
--   R6 Tie-break:  a hash of the viewing rider's own character name plus the
--                  provider's name, ascending -- deterministic for that
--                  rider, different across riders, so no provider is first
--                  for everyone.
--
-- Forbidden inputs include (SPEC 6.4, T1): provider identity or account,
-- donation or payment history, install age, lifetime ride counts, guild
-- membership, time of day, promotional windows, and any provider's fare
-- relative to other providers (no anti-undercut demotion). None of those
-- appear below.

local _, PP = ...

PP.Rank = {}

-- Sort offers for one rider. offers: array of
--   { provider, service, dest, fare, state, confidence }
-- ctx: { riderName = string,
--        ratingFor = function(name) -> average or nil,
--        isLetDown = function(name) -> boolean }
-- Returns a new array, best first. Pure: no game state is read here.
function PP.Rank.SortOffers(offers, ctx)
  local decorated = {}
  for i, offer in ipairs(offers) do
    decorated[i] = {
      offer = offer,
      tie = PP.HashString(ctx.riderName .. "+" .. offer.provider),
    }
  end
  table.sort(decorated, function(a, b)
    local x, y = a.offer, b.offer
    -- R1: state.
    local xs = PP.STATE_RANK[x.state] or 99
    local ys = PP.STATE_RANK[y.state] or 99
    if xs ~= ys then
      return xs < ys
    end
    -- R2: confidence.
    if x.confidence ~= y.confidence then
      return x.confidence < y.confidence
    end
    -- R5: own let-down (not-let-down first).
    local xl = ctx.isLetDown(x.provider) and 1 or 0
    local yl = ctx.isLetDown(y.provider) and 1 or 0
    if xl ~= yl then
      return xl < yl
    end
    -- R3: fare, exactly as advertised.
    if x.fare ~= y.fare then
      return x.fare < y.fare
    end
    -- R4: own rating, higher first; unrated = 3.0 for ordering only.
    local xr = ctx.ratingFor(x.provider) or 3.0
    local yr = ctx.ratingFor(y.provider) or 3.0
    if xr ~= yr then
      return xr > yr
    end
    -- R6: per-rider hash tie-break.
    if a.tie ~= b.tie then
      return a.tie < b.tie
    end
    -- Hash collision guard: keeps the sort a strict total order. Reachable
    -- only when two R6 hashes are identical; orders nothing else.
    return x.provider < y.provider
  end)
  local out = {}
  for i, entry in ipairs(decorated) do
    out[i] = entry.offer
  end
  return out
end
