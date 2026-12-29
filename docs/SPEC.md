# Colony Core Lite — Specification

Product: **Colony Core Lite** (Godot 4 colony simulation kit), the free MIT edition. Pro is sold separately: https://huginhelm.itch.io/colony-core
Requirements owner: Produkt Bot. This document follows the requirements spec of 2026-12-25; where the original build brief differed (a smaller Lite scope), the requirements spec wins.

## 1. Buyer Problem

Solo and small-team Godot 4 developers building colony sims, settlement games and city builders with many simulated agents keep hitting the same walls once they outgrow a node-per-agent design:

- **Reservation races:** two colonists claim the same job, item, tile or workstation, because "check then claim" is spread across nodes and frames.
- **Priority job queues:** combining per-colonist work priorities, job priority, distance and stable tie-breaks into one predictable choice is fiddly and easy to get subtly wrong.
- **Pathfinding cost and failures:** unreachable targets cause hot loops of failed attempts unless failure, release and retry backoff are designed in.
- **Stockpile and room state:** hauling, filters, stacking and enclosure detection need incremental updates instead of full rescans.
- **Reproducibility:** bugs in long simulations are hard to reproduce without a deterministic core and a state hash.

Free tutorials and routine schedulers do not provide job queues, reservations or hauling, and paid templates are genre-locked games rather than a decoupled, headless-tested core. Colony Core is that core: pure, statically typed GDScript 4 logic with no dependency on the SceneTree, rendering or audio, so the same simulation can drive a 2D or 3D view and run thousands of ticks per second in tests.

## 2. What the Kit Does

- Runs a deterministic integer fixed-tick colony simulation (`ColonySim.step()` / `step_n(n)`, 60 ticks/s).
- Owns an integer grid (`ColonyGrid`) with passability, tag bitmasks and occupancy.
- Keeps colonists as plain data (`ColonyAgent`): position, state machine (IDLE, SEEKING_JOB, MOVING, WORKING), per-work-type priority (0 = disabled, 1 = highest, 4 = lowest) and skills that scale work speed.
- Posts, cancels and prioritises jobs on a `ColonyJobBoard` with a binary heap per work type, ordered by job priority then job id.
- Reserves targets atomically through one generic `ColonyReservationRegistry` covering jobs, items, tiles and workstations, with owner checks, tokens and optional lease expiry.
- Picks the best job for an agent by work priority, then job priority, then Manhattan distance, then job id.
- Finds paths with deterministic grid A* (`ColonyGridPath`, 4- or 8-way), and handles unreachable targets by releasing the job and backing off.
- Emits per-tick events (`job_reserved`, `job_started`, `job_completed`, `job_failed`, `job_released`, `job_cancelled`, `agent_removed`, `reservation_released`) for the view.
- Computes a 64-bit FNV-1a state hash (`compute_hash()`) over canonically ordered state for determinism and replay tests.

## 3. Edition Boundary (MIT Lite vs Pro)

Both editions expose **the same API**: class names, method signatures, events and data formats are identical, and Pro is a superset of the Lite files. A project upgrades from Lite to Pro by replacing the `addons/colony_core/` folder, with no code changes. Upgrading needs no changes to game code that uses the shared API.

| Feature | Lite (MIT, free) | Pro (EULA) |
|---|---|---|
| Deterministic integer fixed-tick colony sim, headless-capable | Yes | Yes |
| Job board: post/cancel jobs, job types, priority score, stable id tie-break | Yes | Yes |
| Atomic reservations for jobs, items, tiles and workstations | Yes | Yes |
| Work types + per-colonist work priorities (1-4 / disabled), manual "prioritise this" | Basic (priority per work type) | Full priority grid incl. per-job override |
| Hauling: loose items to stockpiles, carry capacity, partial stacks | Yes | Yes |
| Stockpile zones: item filters, priority between zones, merge stacks | Single zone priority | Per-zone priorities + filters per zone |
| Grid pathfinding (A*, 4/8-way), unreachable-target handling, job failure + retry/backoff | Yes | Yes + region/connectivity cache |
| Colonists: skills affecting work speed, simple needs (rest, food) | Skills only | Needs, mood, daily schedule |
| Build blueprints with material delivery and construction jobs | — | Yes |
| Production bills at workstations (N times / until N in stock / forever), input delivery | — | Yes |
| Production chains + economy stats (stock over time, throughput, shortages) | — | Yes |
| Room/enclosure detection + room stats (size, indoors) | — | Yes |
| Save/load (JSON, versioned, migration hook) | Yes | Yes + mid-job / mid-haul correctness tests |
| Command log + deterministic replay | — | Yes |
| Debug overlay (job lines, reservations, zones, paths) | Minimal | Full |
| Demo | About 20 colonists: hauling, stockpiles, priorities | 40+ colonists: full loop incl. blueprints, bills, needs/schedule, rooms, save/load |
| Headless tests | At least 80 checks | At least 250 checks |
| Upgrade link | Plain-text link to Pro only, no popups | — |

Out of scope for both editions: combat, raids, factions, weather, multiplayer, 3D art, dialogue, modding SDK, mobile touch UI, and generic inventory/crafting UI frameworks.

## 4. Performance Target

Pro: 100 colonists, 2,000 open jobs and 5,000 items on a 256x256 map at 60 ticks/s, mean sim step <= 4 ms and p99 <= 8 ms headless on a mid-range PC (Ryzen 7 3700X class). No per-tick full rescan of all jobs for all colonists; use indexing and dirty lists. Lite demo: about 20 colonists comfortably at 60 ticks/s. The Pro package includes a benchmark script that prints the measured numbers.

M1 status: job selection currently scans the open entries of an agent's enabled work types. That is correct but is not designed for the 2,000-job budget; M3 replaces it with spatial buckets and dirty lists.

## 5. Milestone Roadmap and Acceptance Criteria

### M1 — Spec, architecture, deterministic sim core, job board and reservation
- `docs/SPEC.md`, `docs/ARCHITECTURE.md`.
- `ColonyGrid`, `ColonySim`, `ColonyAgent`, `ColonyJob`, `ColonyJobBoard`, `ColonyReservationRegistry`, `ColonyGridPath`, plugin files, headless runner.
- Acceptance: headless import with no errors or warnings; M1 suite passes twice with identical counts and 0 failures; no double reservation under contention; release paths return jobs to OPEN exactly once; same seed gives identical hashes.

### M2 — Hauling, stockpiles, work priorities, save/load, Pro economy and rooms
- Lite: loose items and stacks, hauling jobs, carry capacity and partial stacks, stockpile zones with allow/deny filters and stack merging, manual "prioritise this", versioned JSON save/load with migration hook, data definitions (`ColonyDB.validate()`).
- Pro: full work-priority grid with per-job overrides, per-zone stockpile priorities, blueprints with material delivery, production bills and chains, economy stats, room detection (flood fill with incremental updates), needs, mood and schedules.
- Acceptance: hauling never double-claims an item or stockpile cell; save/load round-trip mid-job and mid-haul continues identically; room detection matches a full flood fill after incremental edits.

Scope note (2026-12-25): the M2 build task scoped M2 to the full Lite feature set in the sim layer. The Pro items listed above (priority grid with per-job overrides, per-zone stockpile priorities, blueprints, bills and chains, economy stats, rooms, needs/mood/schedules) are deferred to M3 unless Produkt Bot decides otherwise. Zone priority and the prioritise flag already exist in the shared API.

### M3 — Pro systems, command log replay and strict test runner
- Full priority grid with per-job-type and per-job overrides, per-zone stockpile priorities (higher pulls from lower without ping-pong).
- Region/reachability cache with map-change invalidation.
- Needs, mood and 24-hour schedules with work interrupt and resume.
- Blueprints with material delivery subjobs, construction and finished structures.
- Production bills (REPEAT_N, DO_UNTIL_X, FOREVER) at workstations with workstation/input reservation and multi-step chains.
- Economy stats (windowed production/consumption, stock levels, history, shortages).
- Room detection (walls/doors flood fill with incremental updates matching full rebuild).
- Command log with deterministic replay, v3 save/load with v2 migration, 10,000-tick post-load determinism test, and `tools/run_tests.sh`.
- Acceptance: all Pro systems headless-tested including contention and mid-production save/load; replay hash identical; full M1-M3 suite passes twice with 0 failures.

### M4 — Scale (1,000 agents / perf benchmark), Lite/Pro isolation, playable demo, docs, soak and release gate
- Spatial job index, time-sliced scheduling, perf benchmark meeting section 4, and Lite/Pro isolation test.
- Playable top-down 2D demo with original or CC0 art, animation, UI and audio; debug overlays; soak test; full `godot-verify`.
- Discoverability and packaging files (later, jointly with Produkt Bot): `README.md`, `docs/API.md`, `llms.txt`, `AGENTS.md`, `CHANGELOG.md`, `CREDITS.md`, `ASSET_LICENSES.md`, `LICENSE` (MIT, "Copyright (c) 2026 Joey Vice"), `tools/run_tests.sh`.
- Acceptance: all 16 quality-gate criteria below pass; nothing is published without Joey's explicit yes.

## 6. Quality-Gate Criteria Mapped to Milestones

| # | Criterion (short) | Milestone |
|---|---|---|
| 1 | Headless import with zero errors and warnings (Lite and Pro) | M1 for the current tree; re-checked every milestone; both editions in M4 |
| 2 | `tools/run_tests.sh` prints `RESULT: PASS N checks, 0 failures`; Lite >= 80, Pro >= 250 | Runner output format in M1; strict script and counts in M4 |
| 3 | Coverage minimums per core system | M1: job board, reservations, pathfinding, determinism (partial counts); M2: priorities, hauling, save/load, data validation, Pro systems; M3: replay |
| 4 | Determinism over >= 10,000 ticks, also after save/load | M1: twice-run 10,000 ticks; M2: save/load part |
| 5 | Reservation stress: >= 50 colonists, scarce targets, >= 5,000 ticks, no double or leaked reservations | M1 |
| 6 | Performance benchmark meets section 4 | M3 |
| 7 | Strictly typed GDScript, no unfinished-work markers or placeholder strings | M1 onward; final grep in M4 |
| 8 | Demo from F5 with real art, UI, audio; 60-second scenario | M4 |
| 9 | `CREDITS.md` with source and licence for every asset | M4 |
| 10 | Lite MIT LICENSE with year and holder; Pro EULA; no popups | M4 |
| 11 | Docs set present in both editions | M1: SPEC and ARCHITECTURE; rest in M4 |
| 12 | Search terms used naturally in README and llms.txt | M4 |
| 13 | Every doc code sample runs as written | M4 |
| 14 | Stated test counts match runner output | M4 |
| 15 | Release zips clean; Lite and Pro separate packages | M4 |
| 16 | Lite to Pro upgrade without code changes | M3 (isolation test), re-checked M4 |

M1 evidence: criteria 1 and 7 hold for the M1 tree; criterion 4 holds for the twice-run part; criterion 5 is covered by the 60-agent, 5,000-tick stress test and the 200-agent / 50-job contention test; criterion 3 is partially covered.
