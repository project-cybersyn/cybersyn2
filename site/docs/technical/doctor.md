# Doctor

The Cybersyn 2 doctor runs automated diagnostics and can attempt repairs.

## Usage

Run `/cs2-doctor` to diagnose without changing game state. Reports appear in chat
and in the Factorio log.

**Back up your save** before running `/cs2-doctor fix` to attempt automatic
repairs. Repairs are checked again and unresolved issues are reported.

## Current Diagnostics

### Combinator Diagnostics

For each real input-mode combinator, the doctor checks:

- The detector mine and both edge detector combinators are present.
- The required detector wiring is connected.
- The mine is in the proper armed state.
- Cached inputs match live circuit signals, or the combinator and its associated
  node are dirty so the pending change will be read.

Ghost combinators are skipped. Dirty combinators may legitimately have an armed
mine after a same-tick deferred read; a clean combinator must have an armed mine.

With `fix`, damaged detectors are repaired and all real input-mode combinators
are force reread, including healthy ones. Associated nodes are marked dirty so
normal logistics polling can update their orders and inventories. Inventory
updates can still be deferred while a train is parked.
