# AGENTS.md — Guidelines for Coding Agents (Colony Core Lite)

## Core Rules
- **Pure typed GDScript 4:** every variable, parameter and return type is explicitly typed.
- **Strict determinism:** simulation files under `addons/colony_core/` never touch `SceneTree`, `Time`, `OS`, frame delta, rendering, audio, or global random functions. Randomness uses the seeded RNG owned by `ColonySim`. Iterate Dictionary keys in sorted order when order affects state or hashing.
- **Single-writer reservations:** every job, item, stockpile tile and workstation claim goes through `ColonyReservationRegistry`.
- **Upgrade compatibility:** game code written against Lite must keep running when `addons/colony_core/` is replaced by Colony Core Pro.
- **No placeholders or TODOs.**

## Verification Commands
```bash
# Fresh import (exit 0, no script or parse errors)
godot --headless --path . --import --quit

# Lite headless suite (40 tests, 429 checks)
bash tools/run_tests.sh /path/to/godot
```

## Pro edition
https://huginhelm.itch.io/colony-core
