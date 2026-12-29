class_name ColonyLogistics
extends RefCounted
## Hauling: turns loose ground stacks into haul jobs and executes pickup,
## delivery, partial stacks and stockpile merging. Also tracks material delivery
## subjobs for blueprints and workstations (Pro).
##
## Reservation rules (all through the sim's ColonyReservationRegistry):
## - A haul job claims its source stack (KIND_ITEM, key = stack id) when an agent
##   reserves the job, so two haulers never target the same stack.
## - Stockpile hauls claim their destination cell (KIND_TILE, key = tile index) at
##   the same time, so two haulers never deliver into the same cell at once.
## - Both claims are released when the job is released, cancelled, completed or
##   fails, and when the holder is removed.
##
## Stockpile priority pulling (Pro):
## - A stack already inside an accepting stockpile zone of priority P only needs
##   re-hauling if an accepting zone with strictly higher priority (> P) has space.
## - Because destination priority must be strictly greater than source zone
##   priority, goods never ping-pong back and forth.

const PHASE_TO_SOURCE: int = 0
const PHASE_TO_DEST: int = 1

const HAUL_JOB_TYPE: String = "haul_item"
const HAUL_WORK_TYPE: String = "haul"

const DELIVERY_BLUEPRINT: int = 1
const DELIVERY_WORKSTATION: int = 2

const MIN_PRIORITY_ANY: int = -2147483648

const REASON_NO_DESTINATION: String = "no_destination"
const REASON_SOURCE_GONE: String = "source_gone"

var items: ColonyItemStore
var stockpiles: ColonyStockpileManager

## job id -> Dictionary {source, phase, dest: Vector2i, has_dest, carried, min_prio}
var hauls: Dictionary = {}
var active_hauls: Dictionary = {}
var _sorted_haul_ids: Array[int] = []
var _haul_ids_dirty: bool = true
## source stack id -> haul job id (live jobs only)
var job_by_source: Dictionary = {}
## delivery job id -> Dictionary {kind, target_id, source, item, wanted, dest: Vector2i, phase, carried}
var deliveries: Dictionary = {}

var hauled_units_total: int = 0
var haul_deliveries_total: int = 0


func _init(p_items: ColonyItemStore, p_stockpiles: ColonyStockpileManager) -> void:
	items = p_items
	stockpiles = p_stockpiles


func is_haul(job_id: int) -> bool:
	return hauls.has(job_id)


func is_delivery(job_id: int) -> bool:
	return deliveries.has(job_id)


func haul_ids() -> Array[int]:
	if _haul_ids_dirty:
		_sorted_haul_ids.clear()
		for k: int in hauls:
			_sorted_haul_ids.append(k)
		_sorted_haul_ids.sort()
		_haul_ids_dirty = false
	return _sorted_haul_ids


func delivery_ids() -> Array[int]:
	var ids: Array[int] = []
	for k: int in deliveries:
		ids.append(k)
	ids.sort()
	return ids


## True when a ground stack already lies in a stockpile cell that accepts it.
func is_stored(stack_id: int) -> bool:
	var s: Dictionary = items.get_stack(stack_id)
	if s.is_empty() or int(s["carried_by"]) != ColonyItemStore.NOT_CARRIED:
		return false
	return stockpiles.tile_accepts(s["pos"], String(s["item"]))


## Minimum destination zone priority required to haul this stack.
## If already stored in an accepting zone of priority P, returns P + 1 so only
## strictly higher-priority zones can pull it (preventing ping-pong).
func min_dest_priority_for(stack_id: int) -> int:
	var s: Dictionary = items.get_stack(stack_id)
	if s.is_empty() or int(s["carried_by"]) != ColonyItemStore.NOT_CARRIED:
		return MIN_PRIORITY_ANY
	var pos: Vector2i = s["pos"]
	var item: String = String(s["item"])
	var z: int = stockpiles.zone_at(pos)
	if z != ColonyStockpileManager.NO_ZONE and stockpiles.accepts(z, item):
		return stockpiles.get_zone_priority(z) + 1
	return MIN_PRIORITY_ANY


## True when a ground stack needs hauling: either unstored with a valid destination,
## or stored in a lower-priority zone while a strictly higher-priority zone has space.
func needs_haul(sim: ColonySim, stack_id: int) -> bool:
	var s: Dictionary = items.get_stack(stack_id)
	if s.is_empty() or int(s["carried_by"]) != ColonyItemStore.NOT_CARRIED:
		return false
	var min_p: int = min_dest_priority_for(stack_id)
	return has_any_destination(sim, String(s["item"]), stack_id, min_p)


## Space left for item in a stockpile cell, given the current ground stacks.
func cell_space(cell: Vector2i, item: String, db: ColonyDB) -> int:
	if not stockpiles.tile_accepts(cell, item):
		return 0
	var limit: int = db.stack_limit(item)
	var ids: Array[int] = items.stacks_at(cell)
	if ids.is_empty():
		return limit
	var existing: int = items.ground_stack_of(cell, item)
	if existing == 0:
		return 0
	return maxi(limit - int(items.get_stack(existing)["count"]), 0)


## Best destination cell for item coming from from.
## Zones are tried by priority (desc) then id (asc); zones below min_priority are skipped.
## Within the chosen zone a merge into an existing stack of the same item beats an empty
## cell; ties go to nearer cells, then lower tile index. Cells claimed by other agents are skipped.
func find_destination(sim: ColonySim, item: String, from: Vector2i, agent_id: int, ignore_stack: int = 0, min_priority: int = MIN_PRIORITY_ANY) -> Dictionary:
	for zone_id: int in stockpiles.zone_ids_by_priority():
		if stockpiles.get_zone_priority(zone_id) < min_priority:
			break
		if not stockpiles.accepts(zone_id, item):
			continue
		var best_found: bool = false
		var best_cell := Vector2i.ZERO
		var best_merge: bool = false
		var best_dist: int = 0
		for cell: Vector2i in stockpiles.zone_cells(zone_id):
			if not sim.grid.is_passable_v(cell):
				continue
			var idx: int = stockpiles.tile_index(cell)
			if not sim.reservations.is_available_for(ColonyReservationRegistry.KIND_TILE, idx, agent_id):
				continue
			var ids: Array[int] = items.stacks_at(cell)
			var merge: bool = false
			var space: int = 0
			if ids.is_empty() or (ids.size() == 1 and ids[0] == ignore_stack):
				space = sim.db.stack_limit(item)
			else:
				var existing: int = items.ground_stack_of(cell, item)
				if existing != 0:
					merge = true
					space = sim.db.stack_limit(item) - int(items.get_stack(existing)["count"])
			if space <= 0:
				continue
			var dist: int = ColonyGrid.manhattan(from, cell)
			var better: bool = false
			if not best_found:
				better = true
			elif merge != best_merge:
				better = merge
			elif dist != best_dist:
				better = dist < best_dist
			elif idx < stockpiles.tile_index(best_cell):
				better = true
			if better:
				best_found = true
				best_cell = cell
				best_merge = merge
				best_dist = dist
		if best_found:
			return {"found": true, "cell": best_cell, "zone": zone_id}
	return {"found": false, "cell": Vector2i.ZERO, "zone": 0}


## True if any accepting zone with priority >= min_priority has space (ignoring claims).
func has_any_destination(sim: ColonySim, item: String, ignore_stack: int = 0, min_priority: int = MIN_PRIORITY_ANY) -> bool:
	for zone_id: int in stockpiles.zone_ids_by_priority():
		if stockpiles.get_zone_priority(zone_id) < min_priority:
			break
		if not stockpiles.accepts(zone_id, item):
			continue
		for cell: Vector2i in stockpiles.zone_cells(zone_id):
			if not sim.grid.is_passable_v(cell):
				continue
			var ids: Array[int] = items.stacks_at(cell)
			if ids.is_empty() or (ids.size() == 1 and ids[0] == ignore_stack):
				return true
			var existing: int = items.ground_stack_of(cell, item)
			if existing != 0 and int(items.get_stack(existing)["count"]) < sim.db.stack_limit(item):
				return true
	return false


func register_haul(job_id: int, source: int, min_prio: int = MIN_PRIORITY_ANY) -> void:
	hauls[job_id] = {"source": source, "phase": PHASE_TO_SOURCE, "dest": Vector2i(-1, -1), "has_dest": false, "carried": 0, "min_prio": min_prio}
	job_by_source[source] = job_id
	_haul_ids_dirty = true


func forget_haul(job_id: int) -> void:
	if not hauls.has(job_id):
		return
	var src: int = int((hauls[job_id] as Dictionary)["source"])
	if int(job_by_source.get(src, 0)) == job_id:
		job_by_source.erase(src)
	hauls.erase(job_id)
	active_hauls.erase(job_id)
	_haul_ids_dirty = true


func register_delivery(job_id: int, kind: int, target_id: int, source: int, item: String, wanted: int, dest: Vector2i) -> void:
	deliveries[job_id] = {
		"kind": kind,
		"target_id": target_id,
		"source": source,
		"item": item,
		"wanted": wanted,
		"dest": dest,
		"phase": PHASE_TO_SOURCE,
		"carried": 0,
	}


func forget_delivery(job_id: int) -> void:
	deliveries.erase(job_id)


func to_dict() -> Dictionary:
	var list: Array = []
	for id: int in haul_ids():
		var h: Dictionary = hauls[id]
		var d: Vector2i = h["dest"]
		list.append([id, int(h["source"]), int(h["phase"]), d.x, d.y, bool(h["has_dest"]), int(h["carried"]), int(h.get("min_prio", MIN_PRIORITY_ANY))])
	var dlist: Array = []
	for id: int in delivery_ids():
		var dv: Dictionary = deliveries[id]
		var p: Vector2i = dv["dest"]
		dlist.append([id, int(dv["kind"]), int(dv["target_id"]), int(dv["source"]), String(dv["item"]), int(dv["wanted"]), p.x, p.y, int(dv["phase"]), int(dv["carried"])])
	return {
		"hauls": list,
		"deliveries": dlist,
		"hauled_units_total": hauled_units_total,
		"haul_deliveries_total": haul_deliveries_total,
	}


func restore(data: Dictionary) -> void:
	hauls.clear()
	job_by_source.clear()
	active_hauls.clear()
	_haul_ids_dirty = true
	deliveries.clear()
	for e: Array in data.get("hauls", []):
		var id: int = int(e[0])
		var mp: int = int(e[7]) if e.size() > 7 else MIN_PRIORITY_ANY
		hauls[id] = {"source": int(e[1]), "phase": int(e[2]), "dest": Vector2i(int(e[3]), int(e[4])), "has_dest": bool(e[5]), "carried": int(e[6]), "min_prio": mp}
	for e: Array in data.get("deliveries", []):
		var id: int = int(e[0])
		deliveries[id] = {
			"kind": int(e[1]),
			"target_id": int(e[2]),
			"source": int(e[3]),
			"item": String(e[4]),
			"wanted": int(e[5]),
			"dest": Vector2i(int(e[6]), int(e[7])),
			"phase": int(e[8]),
			"carried": int(e[9]),
		}
	hauled_units_total = int(data.get("hauled_units_total", 0))
	haul_deliveries_total = int(data.get("haul_deliveries_total", 0))


func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, hauled_units_total)
	h = ColonySim.fnv_int(h, haul_deliveries_total)
	for id: int in haul_ids():
		var r: Dictionary = hauls[id]
		var d: Vector2i = r["dest"]
		h = ColonySim.fnv_int(h, id)
		h = ColonySim.fnv_int(h, int(r["source"]))
		h = ColonySim.fnv_int(h, int(r["phase"]))
		h = ColonySim.fnv_int(h, d.x)
		h = ColonySim.fnv_int(h, d.y)
		h = ColonySim.fnv_int(h, 1 if bool(r["has_dest"]) else 0)
		h = ColonySim.fnv_int(h, int(r["carried"]))
		h = ColonySim.fnv_int(h, int(r.get("min_prio", MIN_PRIORITY_ANY)))
	for id: int in delivery_ids():
		var dv: Dictionary = deliveries[id]
		var p: Vector2i = dv["dest"]
		h = ColonySim.fnv_int(h, id)
		h = ColonySim.fnv_int(h, int(dv["kind"]))
		h = ColonySim.fnv_int(h, int(dv["target_id"]))
		h = ColonySim.fnv_int(h, int(dv["source"]))
		h = ColonySim.fnv_string(h, String(dv["item"]))
		h = ColonySim.fnv_int(h, int(dv["wanted"]))
		h = ColonySim.fnv_int(h, p.x)
		h = ColonySim.fnv_int(h, p.y)
		h = ColonySim.fnv_int(h, int(dv["phase"]))
		h = ColonySim.fnv_int(h, int(dv["carried"]))
	return h
