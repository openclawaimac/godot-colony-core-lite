extends RefCounted
## Automated headless tests for M2: items, stockpiles and filters, hauling with
## atomic item/tile reservations, partial stacks, failed haul jobs, manual
## prioritise, data validation and versioned JSON save/load.

var current_test: String = ""
var assert_count: int = 0
var failures: Array[String] = []


func _ok(cond: bool, msg: String) -> void:
	assert_count += 1
	if not cond:
		failures.append("%s: %s" % [current_test, msg])


func _eq(actual: Variant, expected: Variant, msg: String) -> void:
	assert_count += 1
	if actual != expected:
		failures.append("%s: %s (expected=%s, actual=%s)" % [current_test, msg, str(expected), str(actual)])


func _ne(actual: Variant, unexpected: Variant, msg: String) -> void:
	assert_count += 1
	if actual == unexpected:
		failures.append("%s: %s (both=%s)" % [current_test, msg, str(actual)])


# ------------------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------------------

func _sim(w: int = 32, h: int = 32, seed_val: int = 1) -> ColonySim:
	var sim := ColonySim.new(w, h, seed_val)
	sim.db.define_item("wood", 20)
	sim.db.define_item("stone", 10)
	sim.db.define_item("food", 15)
	return sim


func _hauler(sim: ColonySim, pos: Vector2i, capacity: int = 10) -> int:
	var id: int = sim.add_agent(pos)
	sim.set_work_priority(id, "haul", 3)
	sim.get_agent(id).carry_capacity = capacity
	return id


func _zone(sim: ColonySim, cells: Array, priority: int = 0) -> int:
	var z: int = sim.create_stockpile(priority)
	for c: Vector2i in cells:
		sim.add_stockpile_cell(z, c)
	return z


## Units of an item lying in stockpile cells that accept it.
func _stored_units(sim: ColonySim, item: String) -> int:
	var total: int = 0
	for id: int in sim.items.stack_ids():
		var s: Dictionary = sim.items.get_stack(id)
		if String(s["item"]) == item and sim.logistics.is_stored(id):
			total += int(s["count"])
	return total


## Cross-checks haul claims: each held haul job owns its source and destination
## claims, no two held hauls share a source or a destination, and carried stacks
## belong to their carrier.
func _haul_invariants(sim: ColonySim) -> String:
	var err: String = sim.validate()
	if err != "":
		return err
	var sources: Dictionary = {}
	var dests: Dictionary = {}
	for job_id: int in sim.logistics.haul_ids():
		var job: ColonyJob = sim.jobs.get_job(job_id)
		var h: Dictionary = sim.logistics.hauls[job_id]
		if job == null or not job.is_held():
			continue
		var holder: int = job.reserved_by
		var src: int = int(h["source"])
		if sources.has(src):
			return "source %d claimed by two haul jobs" % src
		sources[src] = job_id
		if int(h["phase"]) == ColonyLogistics.PHASE_TO_SOURCE:
			if sim.reservations.owner_of(ColonyReservationRegistry.KIND_ITEM, src) != holder:
				return "held haul %d does not own its source claim" % job_id
		if bool(h["has_dest"]):
			var d: Vector2i = h["dest"]
			var idx: int = sim.stockpiles.tile_index(d)
			if dests.has(idx):
				return "destination %s claimed by two haul jobs" % str(d)
			dests[idx] = job_id
			if sim.reservations.owner_of(ColonyReservationRegistry.KIND_TILE, idx) != holder:
				return "held haul %d does not own its destination claim" % job_id
	for aid: int in sim.agent_ids():
		var a: ColonyAgent = sim.get_agent(aid)
		if a.carried_stack != 0:
			if not sim.items.has_stack(a.carried_stack):
				return "agent %d carries missing stack" % aid
			if int(sim.items.get_stack(a.carried_stack)["carried_by"]) != aid:
				return "carried stack owner mismatch for agent %d" % aid
	for sid: int in sim.items.stack_ids():
		var s: Dictionary = sim.items.get_stack(sid)
		var by: int = int(s["carried_by"])
		if by != ColonyItemStore.NOT_CARRIED and (not sim.has_agent(by) or sim.get_agent(by).carried_stack != sid):
			return "stack %d carried by agent %d that does not hold it" % [sid, by]
		if int(s["count"]) <= 0:
			return "stack %d has non-positive count" % sid
	return ""


# ------------------------------------------------------------------------------
# Items & definitions
# ------------------------------------------------------------------------------

func test_01_item_stacks_spawn_and_merge() -> void:
	var sim := _sim()
	var a: int = sim.spawn_item("wood", 5, Vector2i(3, 3))
	_ok(a > 0, "stack created")
	var b: int = sim.spawn_item("wood", 7, Vector2i(3, 3))
	_eq(b, a, "same item on same tile merges")
	_eq(int(sim.items.get_stack(a)["count"]), 12, "merged count")
	var c: int = sim.spawn_item("stone", 2, Vector2i(3, 3))
	_ne(c, a, "different item keeps its own stack")
	_eq(sim.items.stacks_at(Vector2i(3, 3)).size(), 2, "two stacks on tile")
	var d: int = sim.spawn_item("wood", 15, Vector2i(3, 3))
	_ne(d, a, "overflow above stack limit becomes a new stack")
	_eq(int(sim.items.get_stack(a)["count"]), 20, "first stack filled to limit")
	_eq(int(sim.items.get_stack(d)["count"]), 7, "overflow count")
	_eq(sim.items.total_of("wood"), 27, "total wood conserved")
	_eq(sim.spawn_item("wood", 0, Vector2i(1, 1)), 0, "zero count rejected")
	_eq(sim.spawn_item("wood", 3, Vector2i(-1, 1)), 0, "out of bounds rejected")


func test_02_db_validation_errors() -> void:
	var db := ColonyDB.new()
	var errs: Array[String] = db.load_json('{"items": [{"id": "wood", "stack_limit": 50}, {"id": "stone"}], "work_types": [{"id": "haul"}], "job_types": [{"id": "haul_item", "work_type": "haul"}]}')
	_eq(errs.size(), 0, "valid definitions produce no errors")
	_eq(db.stack_limit("wood"), 50, "stack limit loaded")
	_eq(db.stack_limit("stone"), ColonyDB.DEFAULT_STACK_LIMIT, "default stack limit")
	errs = db.load_json('{"items": [{"id": "wood"}, {"id": "wood"}, {"id": ""}, {"stack_limit": 3}, {"id": "bad", "stack_limit": 0}, {"id": "txt", "stack_limit": "x"}], "work_types": [{"id": "haul"}], "job_types": [{"id": "a", "work_type": "missing"}, {"id": "b"}]}')
	_ok(errs.has("items: duplicate id 'wood'"), "duplicate item reported")
	_ok(errs.has("items[2]: missing id"), "empty id reported")
	_ok(errs.has("items[3]: missing id"), "missing id reported")
	_ok(errs.has("items.bad: stack_limit must be > 0"), "non-positive stack limit reported")
	_ok(errs.has("items.txt: stack_limit must be a number"), "non-numeric stack limit reported")
	_ok(errs.has("job_types.a: unknown work_type 'missing'"), "unknown work type reported")
	_ok(errs.has("job_types.b: missing work_type"), "missing work type reported")
	errs = db.load_json("[1, 2]")
	_eq(errs, ["definitions: root must be a JSON object"] as Array[String], "non-object root rejected")
	errs = db.load_json('{"items": {}}')
	_eq(errs, ["items: must be an array"] as Array[String], "wrong container type rejected")
	errs = db.load_json_file("res://does_not_exist.json")
	_eq(errs.size(), 1, "missing file reported")


# ------------------------------------------------------------------------------
# Stockpiles & filters
# ------------------------------------------------------------------------------

func test_03_stockpile_filters() -> void:
	var sp := ColonyStockpileManager.new(16)
	var z: int = sp.create_zone()
	_ok(sp.add_cell(z, Vector2i(1, 1)), "cell added")
	_ok(sp.accepts(z, "wood"), "default accepts everything")
	sp.set_denied(z, "wood", true)
	_ok(not sp.accepts(z, "wood"), "denied item rejected")
	_ok(sp.accepts(z, "stone"), "other items still accepted")
	sp.set_denied(z, "wood", false)
	_ok(sp.accepts(z, "wood"), "deny removed")
	sp.set_allow_all(z, false)
	_ok(not sp.accepts(z, "stone"), "allow-list mode rejects unlisted items")
	sp.set_allowed(z, "stone", true)
	_ok(sp.accepts(z, "stone"), "allowed item accepted")
	sp.set_denied(z, "stone", true)
	_ok(not sp.accepts(z, "stone"), "deny wins over allow")
	_eq(sp.zone_at(Vector2i(1, 1)), z, "zone lookup by tile")
	var z2: int = sp.create_zone()
	_ok(not sp.add_cell(z2, Vector2i(1, 1)), "tile cannot belong to two zones")
	_ok(sp.remove_cell(Vector2i(1, 1)), "cell removed")
	_eq(sp.zone_at(Vector2i(1, 1)), ColonyStockpileManager.NO_ZONE, "tile no longer in a zone")
	_ok(sp.add_cell(z2, Vector2i(1, 1)), "freed tile can join another zone")
	sp.set_zone_priority(z, 5)
	_eq(sp.zone_ids_by_priority()[0], z, "higher priority zone first")
	_ok(sp.remove_zone(z2), "zone removed")
	_eq(sp.zone_at(Vector2i(1, 1)), ColonyStockpileManager.NO_ZONE, "removed zone frees its cells")


func test_04_filter_routes_items_to_accepting_zones() -> void:
	var sim := _sim()
	var wood_zone: int = _zone(sim, [Vector2i(20, 2), Vector2i(21, 2)])
	var stone_zone: int = _zone(sim, [Vector2i(20, 8), Vector2i(21, 8)])
	sim.stockpiles.set_allow_all(wood_zone, false)
	sim.stockpiles.set_allowed(wood_zone, "wood", true)
	sim.stockpiles.set_allow_all(stone_zone, false)
	sim.stockpiles.set_allowed(stone_zone, "stone", true)
	sim.spawn_item("wood", 8, Vector2i(2, 2))
	sim.spawn_item("stone", 6, Vector2i(2, 8))
	sim.spawn_item("food", 5, Vector2i(2, 14))
	for i: int in range(3):
		_hauler(sim, Vector2i(0, 4 + i))
	sim.step_n(300)
	_eq(_stored_units(sim, "wood"), 8, "wood stored")
	_eq(_stored_units(sim, "stone"), 6, "stone stored")
	for id: int in sim.items.stack_ids():
		var s: Dictionary = sim.items.get_stack(id)
		var zone: int = sim.stockpiles.zone_at(s["pos"])
		if String(s["item"]) == "wood":
			_eq(zone, wood_zone, "wood stored in wood zone")
		elif String(s["item"]) == "stone":
			_eq(zone, stone_zone, "stone stored in stone zone")
		else:
			_eq(s["pos"], Vector2i(2, 14), "food has no accepting zone and stays put")
	var food_jobs: int = 0
	for jid: int in sim.logistics.haul_ids():
		var src: int = int((sim.logistics.hauls[jid] as Dictionary)["source"])
		if String(sim.items.get_stack(src)["item"]) == "food":
			food_jobs += 1
	_eq(food_jobs, 0, "no haul job for an item no zone accepts")
	_eq(_haul_invariants(sim), "", "invariants hold")


func test_05_filter_change_stops_new_deliveries() -> void:
	var sim := _sim()
	var z: int = _zone(sim, [Vector2i(25, 25), Vector2i(26, 25)])
	sim.spawn_item("wood", 5, Vector2i(1, 1))
	_hauler(sim, Vector2i(0, 0))
	sim.step()
	sim.stockpiles.set_denied(z, "wood", true)
	sim.step_n(200)
	_eq(_stored_units(sim, "wood"), 0, "denied item is not delivered")
	_eq(sim.items.total_of("wood"), 5, "wood conserved")
	_eq(_haul_invariants(sim), "", "invariants hold after filter change")
	sim.stockpiles.set_denied(z, "wood", false)
	sim.step_n(300)
	_eq(_stored_units(sim, "wood"), 5, "item delivered after filter allows it again")


# ------------------------------------------------------------------------------
# Hauling
# ------------------------------------------------------------------------------

func test_06_basic_haul_and_merge() -> void:
	var sim := _sim()
	_zone(sim, [Vector2i(10, 10)])
	sim.spawn_item("wood", 6, Vector2i(10, 10))
	sim.spawn_item("wood", 5, Vector2i(2, 2))
	var a: int = _hauler(sim, Vector2i(0, 0))
	var picked: int = 0
	var hauled: int = 0
	for _t: int in range(100):
		sim.step()
		for e: Dictionary in sim.get_events():
			if e["type"] == "item_picked_up":
				picked += 1
			elif e["type"] == "item_hauled":
				hauled += 1
	_eq(picked, 1, "one pickup")
	_eq(hauled, 1, "one delivery")
	_eq(sim.items.stacks_at(Vector2i(10, 10)).size(), 1, "delivery merged into existing stack")
	_eq(int(sim.items.get_stack(sim.items.ground_stack_of(Vector2i(10, 10), "wood"))["count"]), 11, "merged count")
	_eq(sim.get_agent(a).carried_stack, 0, "agent no longer carries")
	_eq(sim.reservations.live_count(), 0, "no claims left")
	_eq(sim.logistics.haul_deliveries_total, 1, "delivery counted")


func test_07_partial_stacks_and_carry_capacity() -> void:
	var sim := _sim(24, 24)
	_zone(sim, [Vector2i(20, 20), Vector2i(21, 20), Vector2i(22, 20)])
	var src: int = sim.spawn_item("wood", 20, Vector2i(1, 1))
	var a: int = _hauler(sim, Vector2i(0, 0), 7)
	var pickups: Array[int] = []
	for _t: int in range(400):
		sim.step()
		for e: Dictionary in sim.get_events():
			if e["type"] == "item_picked_up":
				pickups.append(int(e["count"]))
	_eq(pickups, [7, 7, 6], "stack hauled in capacity-sized parts")
	_ok(not sim.items.has_stack(src) or int(sim.items.get_stack(src)["count"]) == 0, "source emptied")
	_eq(_stored_units(sim, "wood"), 20, "all units stored")
	_eq(sim.items.total_of("wood"), 20, "units conserved")
	_eq(sim.get_agent(a).carried_stack, 0, "nothing carried at end")
	for id: int in sim.items.stack_ids():
		_ok(int(sim.items.get_stack(id)["count"]) <= 20, "stack within limit")


func test_08_destination_capacity_overflow_uses_next_cell() -> void:
	var sim := _sim(24, 24)
	_zone(sim, [Vector2i(20, 20), Vector2i(21, 20)])
	sim.spawn_item("stone", 8, Vector2i(20, 20))
	sim.spawn_item("stone", 9, Vector2i(1, 1))
	_hauler(sim, Vector2i(0, 0), 10)
	sim.step_n(300)
	_eq(_stored_units(sim, "stone"), 17, "all stone stored")
	var c1: int = sim.items.ground_stack_of(Vector2i(20, 20), "stone")
	_eq(int(sim.items.get_stack(c1)["count"]), 10, "existing stack filled to its limit")
	var total_cells: int = 0
	for id: int in sim.items.stack_ids():
		total_cells += 1
		_ok(int(sim.items.get_stack(id)["count"]) <= 10, "no stack exceeds stone limit")
	_eq(total_cells, 2, "overflow placed in the second cell")


func test_09_haul_contention_no_double_item_reservation() -> void:
	var sim := _sim(40, 40, 9)
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var cells: Array = []
	for y: int in range(28, 38):
		for x: int in range(28, 38):
			cells.append(Vector2i(x, y))
	_zone(sim, cells)
	var units: Dictionary = {"wood": 0, "stone": 0, "food": 0}
	var names: Array[String] = ["wood", "stone", "food"]
	for i: int in range(40):
		var item: String = names[i % 3]
		var n: int = rng.randi_range(3, 25)
		sim.spawn_item(item, n, Vector2i(rng.randi_range(0, 20), rng.randi_range(0, 39)))
	for item: String in names:
		units[item] = sim.items.total_of(item)
	for i: int in range(80):
		_hauler(sim, Vector2i(rng.randi_range(0, 39), rng.randi_range(0, 39)), rng.randi_range(4, 12))
	var violations: int = 0
	var first_violation: String = ""
	var ticks: int = 0
	var t0: int = Time.get_ticks_usec()
	for _t: int in range(3000):
		sim.step()
		ticks += 1
		var err: String = _haul_invariants(sim)
		if err != "":
			violations += 1
			if first_violation == "":
				first_violation = "tick %d: %s" % [sim.tick, err]
		var done: bool = true
		for item: String in names:
			if _stored_units(sim, item) != int(units[item]):
				done = false
		if done:
			break
	var elapsed: int = Time.get_ticks_usec() - t0
	_eq(violations, 0, "no haul invariant violations " + first_violation)
	for item: String in names:
		_eq(_stored_units(sim, item), int(units[item]), "%s fully stored" % item)
		_eq(sim.items.total_of(item), int(units[item]), "%s conserved (every unit hauled exactly once)" % item)
	var carried: int = 0
	for aid: int in sim.agent_ids():
		if sim.get_agent(aid).carried_stack != 0:
			carried += 1
	_eq(carried, 0, "nobody carries anything at the end")
	_eq(sim.reservations.live_count(), 0, "no leaked reservations")
	var live_hauls: int = 0
	for jid: int in sim.logistics.haul_ids():
		var j: ColonyJob = sim.jobs.get_job(jid)
		if j != null and not j.is_terminal():
			live_hauls += 1
	_eq(live_hauls, 0, "no live haul jobs left")
	var units_total: int = int(units["wood"]) + int(units["stone"]) + int(units["food"])
	_eq(sim.logistics.hauled_units_total, units_total, "hauled unit counter equals total units")
	print("    [metric] haul contention: 80 haulers, 40 stacks (%d units), 100 cells, done in %d ticks, %.1f us/tick" % [units_total, ticks, float(elapsed) / float(ticks)])


func test_10_scarce_stockpile_cells_contention() -> void:
	# Many haulers, few destination cells: destination claims must stay exclusive.
	var sim := _sim(32, 32, 4)
	var rng := RandomNumberGenerator.new()
	rng.seed = 8
	_zone(sim, [Vector2i(30, 30), Vector2i(31, 30)])
	for i: int in range(12):
		sim.spawn_item("wood", rng.randi_range(2, 6), Vector2i(rng.randi_range(0, 15), rng.randi_range(0, 31)))
	var total: int = sim.items.total_of("wood")
	for i: int in range(30):
		_hauler(sim, Vector2i(rng.randi_range(0, 31), rng.randi_range(0, 31)), 5)
	var violations: int = 0
	for _t: int in range(2000):
		sim.step()
		if _haul_invariants(sim) != "":
			violations += 1
	_eq(violations, 0, "destination claims exclusive on every tick")
	_eq(_stored_units(sim, "wood"), mini(total, 40), "cells filled up to capacity (2 cells x 20)")
	_eq(sim.items.total_of("wood"), total, "wood conserved")
	for cell: Vector2i in [Vector2i(30, 30), Vector2i(31, 30)]:
		var id: int = sim.items.ground_stack_of(cell, "wood")
		_ok(id == 0 or int(sim.items.get_stack(id)["count"]) <= 20, "cell not overfilled")


# ------------------------------------------------------------------------------
# Failures, interrupts, priorities
# ------------------------------------------------------------------------------

func test_11_unreachable_source_and_destination_backoff() -> void:
	var sim := _sim(20, 20)
	for y: int in range(20):
		sim.grid.set_passable(10, y, false)
	_zone(sim, [Vector2i(18, 18)])
	sim.spawn_item("wood", 5, Vector2i(2, 2))
	var a: int = _hauler(sim, Vector2i(15, 2))
	sim.step_n(3)
	var haul_id: int = sim.logistics.haul_ids()[0]
	var job: ColonyJob = sim.jobs.get_job(haul_id)
	_eq(job.state, ColonyJob.State.OPEN, "unreachable source leaves haul job open")
	_ok(job.path_failures >= 1, "path failure recorded")
	_eq(sim.reservations.live_count(), 0, "failed haul holds no item or tile claim")
	var fails: int = job.path_failures
	sim.step_n(30)
	_ok(job.path_failures - fails <= 1, "backoff prevents repeated failures every tick")
	sim.grid.set_passable(10, 7, true)
	sim.step_n(400)
	_eq(_stored_units(sim, "wood"), 5, "haul completes after the wall opens")
	_eq(sim.get_agent(a).carried_stack, 0, "agent finished")

	# Destination becomes unreachable while carrying: goods are dropped, job released.
	var sim2 := _sim(20, 20)
	_zone(sim2, [Vector2i(18, 18)])
	sim2.spawn_item("wood", 5, Vector2i(2, 2))
	var b: int = _hauler(sim2, Vector2i(1, 2))
	var picked: bool = false
	for _t: int in range(20):
		sim2.step()
		if sim2.get_agent(b).carried_stack != 0:
			picked = true
			break
	_ok(picked, "agent picked up stack")
	for y: int in range(20):
		sim2.grid.set_passable(10, y, false)
	sim2.step_n(60)
	_eq(sim2.get_agent(b).carried_stack, 0, "carried goods dropped when destination became unreachable")
	_eq(sim2.items.total_of("wood"), 5, "wood conserved after drop")
	_eq(_haul_invariants(sim2), "", "invariants hold after drop")
	var held_claims: int = 0
	for rec: Dictionary in sim2.reservations.list_claims():
		if int(rec["kind"]) != ColonyReservationRegistry.KIND_JOB:
			held_claims += 1
	_eq(held_claims, 0, "no item/tile claims leak after failure")


func test_12_interruptions_drop_goods_and_release_claims() -> void:
	for mode: String in ["remove", "cancel", "abandon"]:
		var sim := _sim(20, 20)
		_zone(sim, [Vector2i(18, 18)])
		sim.spawn_item("wood", 5, Vector2i(2, 2))
		var a: int = _hauler(sim, Vector2i(1, 2))
		var job_id: int = 0
		for _t: int in range(20):
			sim.step()
			if sim.get_agent(a).carried_stack != 0:
				job_id = sim.get_agent(a).job_id
				break
		_ok(job_id != 0, mode + ": agent is carrying")
		match mode:
			"remove":
				sim.remove_agent(a)
			"cancel":
				sim.cancel_job(job_id)
			"abandon":
				sim.abandon_job(a)
		var carried_left: int = 0
		for sid: int in sim.items.stack_ids():
			if sim.items.is_carried(sid):
				carried_left += 1
		_eq(carried_left, 0, mode + ": interrupted goods dropped immediately")
		sim.step()
		_eq(sim.items.total_of("wood"), 5, mode + ": wood conserved")
		for sid: int in sim.items.stack_ids():
			if sim.items.is_carried(sid):
				var by: int = int(sim.items.get_stack(sid)["carried_by"])
				_ok(sim.logistics.is_haul(sim.get_agent(by).job_id), mode + ": re-carried goods belong to a live haul")
		_eq(_haul_invariants(sim), "", mode + ": invariants hold")
		sim.step_n(300)
		if mode == "remove":
			_eq(_stored_units(sim, "wood"), 0, "remove: no hauler left")
		else:
			_eq(_stored_units(sim, "wood"), 5, mode + ": dropped goods are hauled later")
		_eq(_haul_invariants(sim), "", mode + ": invariants hold at end")


func test_13_manual_prioritise_and_work_priorities() -> void:
	var sim := _sim(20, 20)
	var low: int = sim.post_job("clean", "clean", Vector2i(1, 0), 0, 50)
	var high: int = sim.post_job("mine", "mine", Vector2i(10, 10), 0, 50)
	var a: int = sim.add_agent(Vector2i(0, 0))
	sim.set_work_priority(a, "clean", 1)
	sim.set_work_priority(a, "mine", 4)
	_ok(sim.set_prioritised(high), "prioritise mine job")
	sim.step()
	_eq(sim.get_agent(a).job_id, high, "prioritised job beats higher work priority")
	sim.abandon_job(a)
	_ok(sim.set_prioritised(high, false), "clear prioritise")
	sim.step()
	_eq(sim.get_agent(a).job_id, low, "without the flag, work priority decides")
	_ok(not sim.set_prioritised(999), "unknown job rejected")
	sim.cancel_job(low)
	_ok(not sim.set_prioritised(low), "terminal job rejected")


func test_14_skills_speed_up_work() -> void:
	var ticks: Array[int] = []
	for skill: int in [0, 8]:
		var sim := _sim(8, 8)
		var a: int = sim.add_agent(Vector2i(0, 0))
		sim.set_work_priority(a, "build", 3)
		sim.set_skill(a, "build", skill)
		var j: int = sim.post_job("build", "build", Vector2i(0, 0), 0, 12)
		var t: int = 0
		while sim.jobs.get_job(j).state != ColonyJob.State.DONE and t < 100:
			sim.step()
			t += 1
		ticks.append(t)
	_eq(ticks[0], 13, "unskilled agent: 1 tick to take the job + 12 ticks of work")
	_eq(ticks[1], 5, "skill 8 triples work speed (1 + 4 ticks)")


# ------------------------------------------------------------------------------
# Save / load
# ------------------------------------------------------------------------------

func _busy_sim(seed_val: int) -> ColonySim:
	var sim := _sim(36, 36, seed_val)
	sim.idle_wander_percent = 10
	var rng := RandomNumberGenerator.new()
	rng.seed = 55
	var cells: Array = []
	for y: int in range(30, 34):
		for x: int in range(28, 35):
			cells.append(Vector2i(x, y))
	var z: int = _zone(sim, cells)
	sim.stockpiles.set_denied(z, "food", true)
	var z2: int = _zone(sim, [Vector2i(2, 33), Vector2i(3, 33), Vector2i(4, 33)], 2)
	sim.stockpiles.set_allow_all(z2, false)
	sim.stockpiles.set_allowed(z2, "food", true)
	var names: Array[String] = ["wood", "stone", "food"]
	for i: int in range(24):
		sim.spawn_item(names[i % 3], rng.randi_range(3, 22), Vector2i(rng.randi_range(0, 25), rng.randi_range(0, 28)))
	for i: int in range(20):
		var a: int = _hauler(sim, Vector2i(rng.randi_range(0, 35), rng.randi_range(0, 35)), rng.randi_range(3, 10))
		sim.set_work_priority(a, "build", rng.randi_range(0, 4))
		sim.set_skill(a, "build", rng.randi_range(0, 6))
	for i: int in range(6):
		sim.post_job("build", "build", Vector2i(rng.randi_range(0, 35), rng.randi_range(0, 35)), i % 3, 30)
	return sim


func test_15_save_load_roundtrip_mid_haul_identical_hash() -> void:
	var sim := _busy_sim(21)
	sim.step_n(45)
	var carrying: int = 0
	for aid: int in sim.agent_ids():
		if sim.get_agent(aid).carried_stack != 0:
			carrying += 1
	_ok(carrying > 0, "snapshot taken while agents carry goods (%d)" % carrying)
	var text: String = sim.save_json()
	var h: int = sim.compute_hash()
	var loaded := ColonySim.new(4, 4, 999)
	_ok(loaded.load_json(text), "load succeeds: " + loaded.last_load_error)
	_eq(loaded.compute_hash(), h, "round-trip hash identical mid-haul")
	_eq(loaded.save_json(), text, "re-saved JSON identical")
	_eq(_haul_invariants(loaded), "", "loaded state consistent")


func test_16_continued_determinism_after_load() -> void:
	var sim := _busy_sim(33)
	sim.step_n(60)
	var loaded := ColonySim.new()
	_ok(loaded.load_json(sim.save_json()), "load ok")
	var mismatches: int = 0
	for t: int in range(10000):
		sim.step()
		loaded.step()
		if (t % 250 == 0 or t == 9999) and sim.compute_hash() != loaded.compute_hash():
			mismatches += 1
			break
	_eq(mismatches, 0, "loaded sim stays identical for 10,000 further ticks")
	_eq(loaded.compute_hash(), sim.compute_hash(), "post-load 10,000-tick hashes match")
	_ok(sim.logistics.hauled_units_total > 0, "scenario hauled goods")
	var again := ColonySim.new()
	_ok(again.load_json(sim.save_json()), "load late snapshot")
	sim.step_n(500)
	again.step_n(500)
	_eq(again.compute_hash(), sim.compute_hash(), "late snapshot continues identically")
	print("    [metric] save/load: mid-haul snapshot at tick 60, identical for 10,000 ticks; hash=%d" % sim.compute_hash())


func test_17_save_versions_migration_and_rejections() -> void:
	var sim := _sim(12, 12, 5)
	var a: int = _hauler(sim, Vector2i(1, 1))
	sim.post_job("build", "build", Vector2i(5, 5), 0, 20)
	sim.step_n(3)
	_ok(a > 0, "agent exists")
	var current: Dictionary = sim.save_dict()

	# Version 1 (M1) save: no logistics fields.
	var v1: Dictionary = current.duplicate(true)
	v1["save_version"] = 1
	for key: String in ["db", "items", "stockpiles", "logistics"]:
		v1.erase(key)
	var m := ColonySim.new()
	_ok(m.load_dict(v1), "version 1 save migrates: " + m.last_load_error)
	_eq(m.tick, sim.tick, "migrated tick")
	_eq(m.agent_count(), 1, "migrated agents")
	_eq(m.items.stack_count(), 0, "migrated save has no items")
	m.step_n(10)
	_eq(m.validate(), "", "migrated sim runs")

	var newer: Dictionary = current.duplicate(true)
	newer["save_version"] = ColonySim.SAVE_VERSION + 1
	var n := ColonySim.new(6, 6, 2)
	var before: int = n.compute_hash()
	_ok(not n.load_dict(newer), "newer version rejected")
	_ok(n.last_load_error.contains("newer"), "newer version error explains why")
	_eq(n.compute_hash(), before, "failed load leaves state unchanged")

	var missing: Dictionary = current.duplicate(true)
	missing.erase("jobs")
	_ok(not n.load_dict(missing), "missing field rejected")
	_ok(n.last_load_error.contains("jobs"), "missing field named")
	var noversion: Dictionary = current.duplicate(true)
	noversion.erase("save_version")
	_ok(not n.load_dict(noversion), "missing version rejected")
	_ok(not n.load_json("{not json"), "malformed JSON rejected")
	_ok(not n.load_json("[1]"), "non-object JSON rejected")
	var badgrid: Dictionary = current.duplicate(true)
	(badgrid["grid"] as Dictionary)["passable"] = "AAAA"
	_ok(not n.load_dict(badgrid), "malformed grid rejected")
	_eq(n.compute_hash(), before, "state unchanged after all failed loads")

	var old: Dictionary = current.duplicate(true)
	old["save_version"] = 0
	_ok(not n.load_dict(old), "unknown old version rejected without hook")
	n.migration_hook = func(data: Dictionary, _from: int) -> Dictionary:
		var out: Dictionary = data.duplicate(true)
		out["save_version"] = ColonySim.SAVE_VERSION
		return out
	_ok(n.load_dict(old), "migration hook upgrades unknown old version: " + n.last_load_error)
	_eq(n.tick, sim.tick, "hooked migration keeps tick")


func test_18_save_preserves_64bit_rng_state_and_seed() -> void:
	var sim := _sim(16, 16, -7000000000123456789)
	sim.idle_wander_percent = 80
	for i: int in range(5):
		sim.add_agent(Vector2i(i, i))
	sim.step_n(50)
	var loaded := ColonySim.new()
	_ok(loaded.load_json(sim.save_json()), "load ok")
	_eq(loaded.seed, sim.seed, "negative 64-bit seed preserved")
	_eq(loaded.compute_hash(), sim.compute_hash(), "hash identical including RNG state")
	sim.step_n(100)
	loaded.step_n(100)
	_eq(loaded.compute_hash(), sim.compute_hash(), "RNG-driven wandering continues identically")


func test_19_generic_reservations_for_items_tiles_workstations() -> void:
	var sim := _sim()
	var reg: ColonyReservationRegistry = sim.reservations
	var t1: int = reg.try_reserve(ColonyReservationRegistry.KIND_ITEM, 1, 10, 0)
	var t2: int = reg.try_reserve(ColonyReservationRegistry.KIND_TILE, 1, 11, 0)
	var t3: int = reg.try_reserve(ColonyReservationRegistry.KIND_WORKSTATION, 1, 12, 0)
	_ok(t1 > 0 and t2 > 0 and t3 > 0, "same key reserved independently per kind")
	_eq(reg.try_reserve(ColonyReservationRegistry.KIND_WORKSTATION, 1, 13, 0), 0, "workstation double claim rejected")
	var a: int = sim.add_agent(Vector2i(0, 0))
	reg.try_reserve(ColonyReservationRegistry.KIND_WORKSTATION, 2, a, 0)
	reg.try_reserve(ColonyReservationRegistry.KIND_ITEM, 5, a, 0)
	sim.remove_agent(a)
	_ok(not reg.is_reserved(ColonyReservationRegistry.KIND_WORKSTATION, 2), "workstation freed on agent removal")
	_ok(not reg.is_reserved(ColonyReservationRegistry.KIND_ITEM, 5), "item freed on agent removal")
	reg.try_reserve(ColonyReservationRegistry.KIND_TILE, 9, 50, sim.tick, 2)
	sim.step_n(3)
	_ok(not reg.is_reserved(ColonyReservationRegistry.KIND_TILE, 9), "tile lease expires in sim")
	_eq(reg.validate(), "", "registry consistent")
