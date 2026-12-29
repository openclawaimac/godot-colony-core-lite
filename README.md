# Colony Core Lite — Job Queue & Hauling for Godot 4

![Godot 4.7](https://img.shields.io/badge/Godot-4.7%2B-478cbf)
![License: MIT](https://img.shields.io/badge/license-MIT-green)
![Tests: 429 checks](https://img.shields.io/badge/tests-429%20checks%20passing-brightgreen)

**Free MIT edition of Colony Core: a deterministic, headless-tested colony simulation core in pure typed GDScript 4.**
Use it as the **job queue** and **task scheduling** layer of a **colony sim**, a **management game** with **settlers**, a base builder, or a **RimWorld-like** work-priority system.

- **Engine:** Godot 4.7+ (pure typed GDScript, no C# or GDExtension)
- **Simulation:** fixed-tick deterministic core (60 ticks/s), 64-bit FNV-1a state hash, bit-for-bit save/load
- **Verified:** 40 headless tests, 429 checks, 0 failures
- **Upgrade path:** game code written against Lite runs on Colony Core Pro unchanged

## Get Pro

Colony Core Pro adds blueprints, production bills and chains, rooms, needs and schedules, economy stats and command replay.
It is a drop-in replacement for the Lite `addons/colony_core/` folder.

- Colony Core Pro: https://huginhelm.itch.io/colony-core
- Other HuginHelm kits: https://huginhelm.itch.io
- Store front page: huginhelm.itch.io

These are plain-text links only; the kit never shows popups or ads.

## Features

- Deterministic fixed-tick `ColonySim` with state hashing
- Priority job board (`ColonyJobBoard`) with a chunked spatial index (`ColonySpatialIndex`)
- Atomic single-writer reservations for jobs, items, tiles and workstations, with lease expiry
- Work priorities 1-4 / off, skills, and manual "Prioritise this"
- Stockpiles with allow-all, allow-list and deny-list filters; hauling with carry capacity, partial stacks and stack merging
- Deterministic 4/8-way grid pathfinding with failure backoff and replanning
- Versioned JSON save/load with a migration hook
- Data definitions from JSON (`data/colony_definitions.json`) or a `.tres` resource (`data/colony_definitions.tres`)
- Playable demo with 20 colonists, audio, priority grid, stock panel, and tools to paint, erase and filter stockpiles

## Quickstart

```gdscript
var sim := ColonySim.new(32, 32, 42)
sim.db.define_item("wood", 50)

var zone: int = sim.create_stockpile(0)
sim.add_stockpile_cell(zone, Vector2i(20, 10))
sim.spawn_item("wood", 10, Vector2i(4, 10))

var worker: int = sim.add_agent(Vector2i(10, 10))
sim.set_work_priority(worker, "haul", 1)

sim.step_n(200)
assert(sim.logistics.hauled_units_total == 10)

# Bit-for-bit deterministic save & reload
var saved: String = sim.save_json()
var restored := ColonySim.new(1, 1, 0)
assert(restored.load_json(saved))
assert(restored.compute_hash() == sim.compute_hash())
```

Open the project in Godot 4 and press **F5** to launch `demo/lite_demo.tscn`.

Demo controls: left-drag applies the selected tool (Inspect, Stockpile, Erase zone, Filter), right-click returns to Inspect, Space pauses, D toggles the debug overlay, and +Supply drops extra resources. Supply caravans also arrive periodically, and forests and rocks regrow, so the colonists keep working.

## Lite vs Pro

| Feature | Lite (MIT) | Pro |
| --- | :---: | :---: |
| Deterministic core, job board, spatial index, reservations | Yes | Yes |
| Priorities, skills, filtered stockpiles, hauling, pathfinding, save/load | Yes | Yes |
| Per-job priority overrides, stockpile priority pulling, region cache | — | Yes |
| Blueprints, production bills and chains, economy stats | — | Yes |
| Rooms, needs, mood, schedules, command replay | — | Yes |

## Running the Tests

```bash
bash tools/run_tests.sh /path/to/godot
```

The Lite suite reports `40 tests, 429 asserts, 0 failures` and `RESULT: PASS 429 checks, 0 failures`.

## Files

- `docs/API.md` — Lite API reference
- `docs/ARCHITECTURE.md`, `docs/SPEC.md` — architecture and design notes
- `llms.txt`, `AGENTS.md` — guides for coding agents
- `CHANGELOG.md` — release history
- `CREDITS.md`, `ASSET_LICENSES.md` — demo art and audio (CC0-1.0)
- `LICENSE` — MIT License, Copyright (c) 2026 Joey Vice
