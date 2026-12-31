# PortalPool

Two-sided booking for Warlock summons and Mage portals in World of
Warcraft: Forever — built fresh, in the open, on one rule: **everything
the software does to order, price, or promote an offer is published in
the spec and visible in the code.** No hidden priority, no fare floor,
no seed lists, no founder.

## Repository layout

| Path | What it is |
|---|---|
| `PortalPool/` | The addon itself (this is the folder that goes in `_forever_\Interface\AddOns`). Its own `README.md` has install and use instructions. |
| `SPEC.md` | The binding specification (draft v0.3). Rules change only by spec amendment. |
| `AUDIT.md` | Static audit of the predecessor addon (Wuber 4.2.0) that this project's rules were written against. Evidence, with file/line citations. |
| `NOTES.md` | Build log: every place the spec was silent or ambiguous, the reading taken, and why. |
| `tests/` | Out-of-game Lua tests for the ranking function, protocol, and booking flows (spec section 9.5). Run: `lua tests/run_tests.lua` from the repository root. |

## Status

v0.3.0 — current development build against spec draft v0.3. Not yet
tested in-game. Open design decisions are listed in `SPEC.md` section 13.

## License

GPL-3.0 (see `PortalPool/LICENSE`). The PortalPool name and icon are the
project's; forks must rebrand (spec section 11.3).
