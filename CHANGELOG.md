# Changelog — Colony Core Lite

## [1.0.0] - 2026-12-25
### Added
- Deterministic fixed-tick `ColonySim` with 64-bit FNV-1a state hashing.
- Priority job board with chunked spatial index, atomic reservations with lease expiry.
- Work priorities, skills, manual prioritisation.
- Filtered stockpiles and hauling with partial stacks and merging.
- Deterministic grid pathfinding with failure backoff.
- Versioned JSON save/load with migration hook.
- Example definitions in `data/` (JSON and .tres).
- Playable 20-colonist demo with audio, priority grid, stock panel, stockpile tools and ongoing supply.
- 40 headless tests, 429 checks.
