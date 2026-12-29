extends RefCounted
## Automated headless tests for M1: grid, deterministic sim core, job board,
## priority queue, reservation registry, agent behaviour and grid A*.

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

func _make_sim(w: int = 24, h: int = 24, seed_val: int = 1) -> ColonySim:
	return ColonySim.new(w, h, seed_val)


func _worker(sim: ColonySim, pos: Vector2i, work_types: Array, priority: int = 3) -> int:
	var id: int = sim.add_agent(pos)
	for wt: String in work_types:
		sim.set_work_priority(id, wt, priority)
	return id


## Checks that no job is held by more than one agent and board/agent links agree.
func _check_invariants(sim: ColonySim, label: String) -> String:
	var err: String = sim.validate()
	if err != "":
		return label + ": " + err
	var held_by_agent: Dictionary = {}
	for aid: int in sim.agent_ids():
		var a: ColonyAgent = sim.get_agent(aid)
		if a.job_id != 0:
			if held_by_agent.has(a.job_id):
				return "%s: job %d held by agents %d and %d" % [label, a.job_id, held_by_agent[a.job_id], aid]
			held_by_agent[a.job_id] = aid
	return ""


# ------------------------------------------------------------------------------
# Grid
# ------------------------------------------------------------------------------

func test_01_grid_passability_tags_and_occupancy() -> void:
	var g := ColonyGrid.new(5, 4)
	_eq(g.width, 5, "width")
	_eq(g.height, 4, "height")
	_ok(g.is_passable(0, 0), "fresh tiles are passable")
	_ok(not g.is_passable(-1, 0) and not g.is_passable(5, 0) and not g.is_passable(0, 4), "out of bounds is impassable")
	_ok(g.set_passable(2, 2, false), "block tile")
	_ok(not g.is_passable(2, 2), "tile blocked")
	_eq(g.blocked_count, 1, "blocked count")
	g.set_passable(2, 2, false)
	_eq(g.blocked_count, 1, "blocking twice counts once")
	g.set_passable(2, 2, true)
	_eq(g.blocked_count, 0, "unblock decrements")
	_ok(not g.set_passable(9, 9, false), "out-of-bounds write rejected")

	g.add_tags(1, 1, 0b0101)
	_eq(g.get_tags(1, 1), 0b0101, "tags added")
	_ok(g.has_any_tag(1, 1, 0b0100), "has any tag")
	_ok(g.has_all_tags(1, 1, 0b0101), "has all tags")
	_ok(not g.has_all_tags(1, 1, 0b0111), "missing tag fails all-tags")
	g.remove_tags(1, 1, 0b0001)
	_eq(g.get_tags(1, 1), 0b0100, "tag removed")
	g.set_tags(1, 1, 7)
	_eq(g.get_tags(1, 1), 7, "tags set")

	_eq(g.get_occupant(3, 3), ColonyGrid.NO_OCCUPANT, "no occupant initially")
	g.set_occupant(3, 3, 42)
	_eq(g.get_occupant(3, 3), 42, "occupant stored")
	g.clear_occupant(3, 3)
	_eq(g.get_occupant(3, 3), ColonyGrid.NO_OCCUPANT, "occupant cleared")
	_eq(g.neighbors4(Vector2i(0, 0)), [Vector2i(1, 0), Vector2i(0, 1)] as Array[Vector2i], "corner neighbours in fixed order")
	_eq(ColonyGrid.manhattan(Vector2i(1, 1), Vector2i(4, 5)), 7, "manhattan distance")


# ------------------------------------------------------------------------------
# Priority queue
# ------------------------------------------------------------------------------

func test_02_priority_queue_ordering_and_stable_tie_break() -> void:
	var board := ColonyJobBoard.new()
	var a: int = board.post_job("t", "haul", Vector2i(0, 0), 1)
	var b: int = board.post_job("t", "haul", Vector2i(0, 0), 5)
	var c: int = board.post_job("t", "haul", Vector2i(0, 0), 3)
	var d: int = board.post_job("t", "haul", Vector2i(0, 0), 5)
	var e: int = board.post_job("t", "haul", Vector2i(0, 0), 1)
	var f: int = board.post_job("t", "mine", Vector2i(0, 0), 9)
	_eq(board.open_jobs_in_priority_order("haul"), [b, d, c, a, e], "priority desc, equal priority by ascending id")
	_eq(board.open_jobs_in_priority_order("mine"), [f], "work types have separate queues")
	_eq(board.open_count(), 6, "open count")

	_ok(board.try_reserve(10, b), "reserve top job")
	_eq(board.open_jobs_in_priority_order("haul"), [d, c, a, e], "reserved job leaves the open queue")
	_ok(board.release(b, 10), "release top job")
	_eq(board.open_jobs_in_priority_order("haul"), [b, d, c, a, e], "released job returns to its priority position")

	_ok(board.set_priority(a, 8), "raise priority of open job")
	_eq(board.open_jobs_in_priority_order("haul"), [a, b, d, c, e], "re-prioritised job moves to the top")
	_ok(board.try_reserve(11, c), "reserve job c")
	_ok(not board.set_priority(c, 9), "set_priority refused on a held job")
	_ok(board.release(c, 11), "release job c")
	_ok(board.cancel_job(d), "cancel job")
	_eq(board.open_jobs_in_priority_order("haul"), [a, b, c, e], "cancelled job leaves the queue")
	_ok(not board.cancel_job(d), "second cancel is a no-op")

	# Many jobs with random priorities: heap order equals a reference sort.
	var board2 := ColonyJobBoard.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var ids: Array[int] = []
	for i: int in range(300):
		ids.append(board2.post_job("t", "haul", Vector2i.ZERO, rng.randi_range(-3, 6)))
	var expected: Array[int] = ids.duplicate()
	expected.sort_custom(func(x: int, y: int) -> bool:
		var px: int = board2.get_job(x).priority
		var py: int = board2.get_job(y).priority
		if px != py:
			return px > py
		return x < y)
	_eq(board2.open_jobs_in_priority_order("haul"), expected, "300-job heap matches reference sort")
	_eq(board2.validate(), "", "board valid")


func test_03_best_job_query_priority_distance_id() -> void:
	var board := ColonyJobBoard.new()
	var near_low: int = board.post_job("t", "haul", Vector2i(1, 0), 1)
	var far_high: int = board.post_job("t", "haul", Vector2i(9, 9), 5)
	var near_high_b: int = board.post_job("t", "haul", Vector2i(0, 2), 5)
	var near_high_a: int = board.post_job("t", "mine", Vector2i(2, 0), 5)
	var disabled: int = board.post_job("t", "cook", Vector2i(0, 0), 50)
	var all: Dictionary = {"haul": 3, "mine": 3}
	_eq(board.find_best_job(Vector2i(0, 0), all, 0), near_high_b, "same work priority: job priority, then distance, then lower id")
	board.cancel_job(near_high_a)
	_eq(board.find_best_job(Vector2i(0, 0), all, 0), near_high_b, "equal priority and distance falls back to lower id")
	_ne(near_low, disabled, "distinct jobs")
	_eq(board.find_best_job(Vector2i(0, 0), {"haul": 3}, 0), near_high_b, "disabled work types are ignored")
	_eq(board.find_best_job(Vector2i(0, 0), {"cook": 0}, 0), 0, "priority 0 means disabled")
	_eq(board.find_best_job(Vector2i(0, 0), {"haul": 4, "mine": 1}, 0), near_high_b, "mine has no open jobs, haul chosen")
	var mine2: int = board.post_job("t", "mine", Vector2i(20, 20), 0)
	_eq(board.find_best_job(Vector2i(0, 0), {"haul": 4, "mine": 1}, 0), mine2, "agent work priority beats job priority")
	_eq(board.find_best_job(Vector2i(0, 0), {"haul": 2, "mine": 2}, 0), near_high_b, "equal work priority falls back to job priority")
	_eq(board.find_best_job(Vector2i(0, 0), all, 0, {near_high_b: 10}), far_high, "personally avoided job skipped until its tick")
	_eq(board.find_best_job(Vector2i(0, 0), all, 10, {near_high_b: 10}), near_high_b, "avoidance expires at its tick")


# ------------------------------------------------------------------------------
# Reservations
# ------------------------------------------------------------------------------

func test_04_reservation_registry_generic_kinds_and_owner_checks() -> void:
	var reg := ColonyReservationRegistry.new()
	var t_item: int = reg.try_reserve(ColonyReservationRegistry.KIND_ITEM, 7, 1, 0)
	_ok(t_item > 0, "item claimed")
	_eq(reg.try_reserve(ColonyReservationRegistry.KIND_ITEM, 7, 2, 0), 0, "second owner rejected")
	_eq(reg.try_reserve(ColonyReservationRegistry.KIND_ITEM, 7, 1, 0), t_item, "same owner re-claim returns same token")
	var t_tile: int = reg.try_reserve(ColonyReservationRegistry.KIND_TILE, 7, 2, 0)
	_ok(t_tile > 0 and t_tile != t_item, "same key under another kind is independent")
	var t_ws: int = reg.try_reserve(ColonyReservationRegistry.KIND_WORKSTATION, 3, 2, 0)
	_ok(t_ws > t_tile, "tokens increase monotonically")
	_eq(reg.owner_of(ColonyReservationRegistry.KIND_ITEM, 7), 1, "owner recorded")
	_ok(not reg.release(ColonyReservationRegistry.KIND_ITEM, 7, 2), "non-owner cannot release")
	_ok(not reg.release(ColonyReservationRegistry.KIND_ITEM, 7, 1, t_item + 100), "wrong token cannot release")
	_ok(reg.is_reserved(ColonyReservationRegistry.KIND_ITEM, 7), "claim survives rejected releases")
	_ok(reg.release(ColonyReservationRegistry.KIND_ITEM, 7, 1, t_item), "owner releases with token")
	_ok(not reg.release(ColonyReservationRegistry.KIND_ITEM, 7, 1, t_item), "double release returns false")
	var t_new: int = reg.try_reserve(ColonyReservationRegistry.KIND_ITEM, 7, 3, 0)
	_ok(not reg.release(ColonyReservationRegistry.KIND_ITEM, 7, 1, t_item), "stale token from former owner rejected")
	_eq(reg.owner_of(ColonyReservationRegistry.KIND_ITEM, 7), 3, "new owner keeps claim")
	_ok(t_new > t_ws, "new claim gets fresh token")

	reg.try_reserve(ColonyReservationRegistry.KIND_TILE, 8, 2, 0)
	var freed: Array[Vector2i] = reg.release_all_owned_by(2)
	_eq(freed.size(), 3, "owner removal frees tile, tile and workstation claims")
	_eq(reg.count_owned_by(2), 0, "owner has no claims left")
	_eq(reg.live_count(), 1, "other owner's claim untouched")
	_eq(reg.validate(), "", "registry indexes consistent")
	_ok(reg.stale_releases_total >= 3, "stale releases counted")


func test_05_reservation_expiry_tokens() -> void:
	var reg := ColonyReservationRegistry.new()
	var tok: int = reg.try_reserve(ColonyReservationRegistry.KIND_WORKSTATION, 1, 5, 10, 5)
	_eq(reg.expiry_of(ColonyReservationRegistry.KIND_WORKSTATION, 1), 15, "expiry = tick + ttl")
	_eq(reg.expire(14).size(), 0, "not expired before expiry tick")
	_ok(reg.renew(ColonyReservationRegistry.KIND_WORKSTATION, 1, 5, tok, 14, 5), "owner renews")
	_eq(reg.expire(18).size(), 0, "renewed lease survives")
	var ex: Array[Dictionary] = reg.expire(19)
	_eq(ex.size(), 1, "expired at renewed expiry tick")
	_eq(int(ex[0]["owner"]), 5, "expired record names owner")
	var tok2: int = reg.try_reserve(ColonyReservationRegistry.KIND_WORKSTATION, 1, 6, 19)
	_ok(not reg.release(ColonyReservationRegistry.KIND_WORKSTATION, 1, 5, tok), "expired owner cannot release new claim")
	_ok(tok2 != tok, "fresh token after expiry")
	reg.try_reserve(ColonyReservationRegistry.KIND_ITEM, 2, 6, 0, 0)
	_eq(reg.expire(100000).size(), 0, "ttl 0 never expires")


func test_06_board_reservation_is_exclusive() -> void:
	var board := ColonyJobBoard.new()
	var j: int = board.post_job("t", "haul", Vector2i(1, 1))
	_ok(board.try_reserve(1, j), "first agent reserves")
	_ok(not board.try_reserve(2, j), "second agent refused")
	_ok(not board.try_reserve(1, j), "holder cannot reserve twice")
	_eq(board.get_job(j).reserved_by, 1, "owner unchanged")
	_eq(board.get_job(j).state, ColonyJob.State.RESERVED, "state reserved")
	_ok(not board.release(j, 2), "non-holder cannot release")
	_ok(board.start_work(1, j), "holder starts work")
	_ok(not board.start_work(2, j), "non-holder cannot start work")
	_eq(board.apply_work(j, 2, 1, 0), -1, "non-holder cannot apply work")
	_ok(not board.complete(j, 2, 0), "non-holder cannot complete")
	_eq(board.apply_work(j, 1, 1, 3), 0, "work finishes")
	_eq(board.get_job(j).state, ColonyJob.State.DONE, "job done")
	_eq(board.get_job(j).completed_by, 1, "completed by holder")
	_ok(not board.complete(j, 1, 4), "completion happens once")
	_ok(not board.try_reserve(2, j), "done job cannot be reserved")
	_ok(not board.reservations.is_reserved(ColonyReservationRegistry.KIND_JOB, j), "claim freed on completion")
	_eq(board.completed_total, 1, "completed counter")
	_eq(board.validate(), "", "board valid")
	_eq(board.post_job("t", "", Vector2i.ZERO), 0, "empty work type rejected")
	_eq(board.post_job("t", "haul", Vector2i.ZERO, 0, 0), 0, "zero work rejected")


func test_07_release_paths_return_job_to_open_exactly_once() -> void:
	# Cancel by holder (abandon), agent removal, path failure, expiry.
	var sim := _make_sim(16, 16)
	var a: int = _worker(sim, Vector2i(0, 0), ["haul"])
	var j: int = sim.post_job("haul", "haul", Vector2i(10, 10), 0, 50)
	sim.step()
	_eq(sim.jobs.get_job(j).reserved_by, a, "agent reserved job")

	_ok(sim.abandon_job(a), "holder abandons job")
	var job: ColonyJob = sim.jobs.get_job(j)
	_eq(job.state, ColonyJob.State.OPEN, "abandon returns job to OPEN")
	_eq(job.release_count, 1, "abandon releases once")
	_eq(job.last_release_reason, ColonyReservationRegistry.REASON_CANCELLED, "abandon reason")
	_ok(not sim.jobs.release(j, a), "releasing an open job again is refused")
	_eq(job.release_count, 1, "still released once")

	sim.step()
	_eq(job.reserved_by, a, "agent re-reserved job")
	_ok(sim.remove_agent(a), "remove holder")
	_eq(job.state, ColonyJob.State.OPEN, "agent removal returns job to OPEN")
	_eq(job.release_count, 2, "removal releases once")
	_eq(job.last_release_reason, ColonyReservationRegistry.REASON_OWNER_REMOVED, "removal reason")
	_ok(not sim.remove_agent(a), "removing twice is refused")
	_eq(sim.jobs.release_all_for_agent(a).size(), 0, "no further releases for removed agent")
	_eq(job.release_count, 2, "removal did not double release")

	# Path failure: wall off the target.
	var b: int = _worker(sim, Vector2i(0, 0), ["haul"])
	for y: int in range(16):
		sim.grid.set_passable(12, y, false)
	var k: int = sim.post_job("haul", "haul", Vector2i(14, 3), 5, 5)
	sim.jobs.cancel_job(j)
	sim.step()
	var kj: ColonyJob = sim.jobs.get_job(k)
	_eq(kj.state, ColonyJob.State.OPEN, "path failure returns job to OPEN")
	_eq(kj.release_count, 1, "path failure releases once")
	_eq(kj.last_release_reason, ColonyReservationRegistry.REASON_PATH_FAILED, "path failure reason")
	_eq(kj.path_failures, 1, "path failure counted")
	_eq(sim.get_agent(b).job_id, 0, "agent dropped failed job")
	_eq(sim.get_agent(b).path_failures, 1, "agent counted failure")
	for _i: int in range(20):
		sim.step()
	_eq(kj.release_count, 1, "agent avoids unreachable job during backoff (no hot loop)")
	_eq(sim.validate(), "", "sim valid after path failure")

	# Expiry on the board.
	var board := ColonyJobBoard.new(null, 5)
	var e: int = board.post_job("t", "haul", Vector2i.ZERO)
	_ok(board.try_reserve(1, e, 0), "reserve with default ttl")
	_eq(board.get_job(e).reservation_expires, 5, "lease expiry set")
	_eq(board.expire_reservations(4).size(), 0, "lease alive before expiry")
	_eq(board.expire_reservations(5), [e], "lease expires at expiry tick")
	_eq(board.get_job(e).state, ColonyJob.State.OPEN, "expiry returns job to OPEN")
	_eq(board.get_job(e).release_count, 1, "expiry releases once")
	_eq(board.expire_reservations(6).size(), 0, "expiry does not repeat")
	_ok(board.try_reserve(2, e, 6), "other agent reserves expired job")
	_ok(not board.release(e, 1), "expired holder cannot release new holder's job")
	_eq(board.get_job(e).reserved_by, 2, "new holder keeps job")
	_eq(board.validate(), "", "board valid after expiry")


func test_08_sim_lease_renewal_and_expiry_of_abandoned_lease() -> void:
	var sim := _make_sim(32, 32)
	sim.reservation_ttl = 3
	var a: int = _worker(sim, Vector2i(0, 0), ["build"])
	var j: int = sim.post_job("build", "build", Vector2i(30, 30), 0, 100)
	for _i: int in range(40):
		sim.step()
	_eq(sim.jobs.get_job(j).reserved_by, a, "active holder keeps renewed lease past ttl")
	_eq(sim.jobs.get_job(j).release_count, 0, "no expiry while holder works")

	# A lease taken directly on the board is not renewed by any agent and expires.
	var k: int = sim.post_job("build", "build", Vector2i(1, 1), 9, 100)
	_ok(sim.jobs.try_reserve(999, k, sim.tick, 2), "external reservation")
	sim.step()
	sim.step()
	_eq(sim.jobs.get_job(k).state, ColonyJob.State.OPEN, "unrenewed lease expired by sim")
	_eq(sim.jobs.get_job(k).last_release_reason, ColonyReservationRegistry.REASON_EXPIRED, "expiry reason")
	var released_events: int = 0
	for _i: int in range(3):
		sim.step()
		for ev: Dictionary in sim.get_events():
			if ev["type"] == "job_released" and int(ev["job_id"]) == k:
				released_events += 1
	_eq(released_events, 0, "no repeated expiry events")


func test_09_cancel_job_releases_holder() -> void:
	var sim := _make_sim(16, 16)
	var a: int = _worker(sim, Vector2i(0, 0), ["haul"])
	var j: int = sim.post_job("haul", "haul", Vector2i(8, 0), 0, 20)
	sim.step()
	sim.step()
	_eq(sim.get_agent(a).job_id, j, "agent holds job")
	_ok(sim.cancel_job(j), "cancel held job")
	_eq(sim.jobs.get_job(j).state, ColonyJob.State.CANCELLED, "job cancelled (terminal)")
	_ok(not sim.reservations.is_reserved(ColonyReservationRegistry.KIND_JOB, j), "cancel frees claim")
	sim.step()
	var agent: ColonyAgent = sim.get_agent(a)
	_eq(agent.job_id, 0, "holder dropped cancelled job")
	_ok(agent.state == ColonyAgent.State.IDLE or agent.state == ColonyAgent.State.SEEKING_JOB, "holder back to seeking")
	_ok(not sim.cancel_job(j), "cancel twice refused")
	_eq(sim.validate(), "", "sim valid")


# ------------------------------------------------------------------------------
# Contention & agents
# ------------------------------------------------------------------------------

func test_10_contention_200_agents_50_jobs_no_double_reservation() -> void:
	var sim := _make_sim(48, 48, 2026)
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	for _i: int in range(200):
		var p := Vector2i(rng.randi_range(0, 47), rng.randi_range(0, 47))
		_worker(sim, p, ["haul", "mine"])
	var job_ids: Array[int] = []
	for i: int in range(50):
		var wt: String = "haul" if i % 2 == 0 else "mine"
		job_ids.append(sim.post_job(wt, wt, Vector2i(rng.randi_range(0, 47), rng.randi_range(0, 47)), rng.randi_range(0, 3), rng.randi_range(3, 12)))

	var completions: Dictionary = {}
	var violations: int = 0
	var max_concurrent_held: int = 0
	var ticks: int = 0
	var t0: int = Time.get_ticks_usec()
	for t: int in range(600):
		sim.step()
		ticks += 1
		if _check_invariants(sim, "tick %d" % sim.tick) != "":
			violations += 1
		var held: int = 0
		for jid: int in job_ids:
			if sim.jobs.get_job(jid).is_held():
				held += 1
		max_concurrent_held = maxi(max_concurrent_held, held)
		for ev: Dictionary in sim.get_events():
			if ev["type"] == "job_completed":
				var jid: int = int(ev["job_id"])
				completions[jid] = int(completions.get(jid, 0)) + 1
		if sim.jobs.completed_total == 50:
			break
	var elapsed_us: int = Time.get_ticks_usec() - t0
	_eq(violations, 0, "no invariant violation on any tick")
	_eq(sim.jobs.completed_total, 50, "all 50 jobs completed")
	_eq(completions.size(), 50, "every job reported completion")
	var multi: int = 0
	for jid: int in completions:
		if int(completions[jid]) != 1:
			multi += 1
		_eq(sim.jobs.get_job(jid).state, ColonyJob.State.DONE, "job %d done" % jid)
	_eq(multi, 0, "every job completed exactly once")
	_eq(sim.reservations.live_count(), 0, "no leaked reservations at end")
	_ok(max_concurrent_held >= 40, "contention was real: %d jobs held at once" % max_concurrent_held)
	var total_done: int = 0
	for aid: int in sim.agent_ids():
		total_done += sim.get_agent(aid).jobs_completed
	_eq(total_done, 50, "agent completion counters sum to job count")
	print("    [metric] contention: 200 agents / 50 jobs, finished in %d ticks, %d us total, %.1f us/tick" % [ticks, elapsed_us, float(elapsed_us) / float(ticks)])


func test_11_reservation_stress_scarce_targets_5000_ticks() -> void:
	# Jobs are re-posted as they finish so targets stay scarce for 5,000 ticks.
	var sim := _make_sim(32, 32, 5)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	for _i: int in range(60):
		_worker(sim, Vector2i(rng.randi_range(0, 31), rng.randi_range(0, 31)), ["haul"])
	for _i: int in range(5):
		sim.post_job("haul", "haul", Vector2i(rng.randi_range(0, 31), rng.randi_range(0, 31)), 0, 4)
	var violations: int = 0
	var completed: int = 0
	var reserved_events: int = 0
	for _t: int in range(5000):
		sim.step()
		if _check_invariants(sim, "tick") != "":
			violations += 1
		for ev: Dictionary in sim.get_events():
			if ev["type"] == "job_completed":
				completed += 1
				sim.post_job("haul", "haul", Vector2i(rng.randi_range(0, 31), rng.randi_range(0, 31)), 0, 4)
			elif ev["type"] == "job_reserved":
				reserved_events += 1
	_eq(violations, 0, "zero double-reservations or invariant breaks across 5,000 ticks")
	_ok(completed > 500, "stress produced many completions (%d)" % completed)
	_ok(reserved_events >= completed, "every completion was preceded by a reservation")
	var held: int = 0
	for jid: int in sim.jobs.job_ids():
		if sim.jobs.get_job(jid).is_held():
			held += 1
	_eq(sim.reservations.live_count(), held, "live claims equal held jobs (no leaks)")
	print("    [metric] stress: 60 agents, 5 scarce jobs, 5000 ticks, %d completions" % completed)


func test_12_agents_only_take_enabled_work_types() -> void:
	var sim := _make_sim(16, 16)
	var miner: int = _worker(sim, Vector2i(0, 0), ["mine"])
	var cook: int = _worker(sim, Vector2i(15, 15), ["cook"])
	var idle: int = sim.add_agent(Vector2i(8, 8))
	var cook_job: int = sim.post_job("cook", "cook", Vector2i(14, 15), 10, 3)
	var mine_job: int = sim.post_job("mine", "mine", Vector2i(1, 0), 0, 3)
	sim.step()
	_eq(sim.jobs.get_job(cook_job).reserved_by, cook, "cook takes cook job despite lower distance of miner")
	_eq(sim.jobs.get_job(mine_job).reserved_by, miner, "miner takes mine job")
	_eq(sim.get_agent(idle).job_id, 0, "agent with no enabled work takes nothing")
	sim.step_n(40)
	_eq(sim.jobs.get_job(cook_job).completed_by, cook, "cook job completed by cook")
	_eq(sim.jobs.get_job(mine_job).completed_by, miner, "mine job completed by miner")

	# Disabling a work type stops new claims of that type.
	sim.set_work_priority(miner, "mine", 0)
	var mine2: int = sim.post_job("mine", "mine", Vector2i(2, 2), 0, 3)
	sim.step_n(10)
	_eq(sim.jobs.get_job(mine2).state, ColonyJob.State.OPEN, "disabled work type is not taken")
	sim.set_work_priority(miner, "mine", 2)
	sim.step()
	_eq(sim.jobs.get_job(mine2).reserved_by, miner, "re-enabled work type is taken")


func test_13_agent_work_priority_and_skill_speed() -> void:
	var sim := _make_sim(16, 16)
	var a: int = _worker(sim, Vector2i(0, 0), ["haul"], 4)
	sim.set_work_priority(a, "mine", 1)
	var haul: int = sim.post_job("haul", "haul", Vector2i(0, 0), 9, 1)
	var mine: int = sim.post_job("mine", "mine", Vector2i(5, 5), 0, 1)
	sim.step()
	_eq(sim.get_agent(a).job_id, mine, "agent prefers its higher work priority over job priority")
	_eq(sim.jobs.get_job(haul).state, ColonyJob.State.OPEN, "lower work priority job waits")

	var fast := ColonyAgent.new()
	fast.set_skill("mine", 8)
	_eq(fast.work_per_tick("mine"), 3, "skill 8 gives 3 work per tick")
	_eq(fast.work_per_tick("haul"), 1, "unskilled work is 1 per tick")
	fast.set_work_priority("mine", 99)
	_eq(fast.get_work_priority("mine"), 4, "priority clamped to 4")


func test_14_unreachable_target_and_recovery_when_opened() -> void:
	var sim := _make_sim(12, 12)
	for y: int in range(12):
		sim.grid.set_passable(6, y, false)
	var a: int = _worker(sim, Vector2i(1, 1), ["haul"])
	var j: int = sim.post_job("haul", "haul", Vector2i(9, 9), 0, 2)
	sim.step_n(5)
	_eq(sim.jobs.get_job(j).state, ColonyJob.State.OPEN, "unreachable job stays open")
	_ok(sim.path_failures_total >= 1, "path failure recorded")
	var failures_before: int = sim.path_failures_total
	sim.step_n(10)
	_ok(sim.path_failures_total - failures_before <= 1, "backoff limits repeated failures")
	sim.grid.set_passable(6, 5, true)
	sim.step_n(200)
	_eq(sim.jobs.get_job(j).state, ColonyJob.State.DONE, "job completes after wall opens and backoff ends")
	_eq(sim.jobs.get_job(j).completed_by, a, "completed by the agent")

	# Target on an impassable tile is invalid for the pathfinder.
	var pf := ColonyGridPath.new()
	var res: Dictionary = pf.find_path(sim.grid, Vector2i(1, 1), Vector2i(6, 0))
	_eq(int(res["status"]), ColonyGridPath.STATUS_INVALID, "impassable goal is invalid")


func test_15_world_change_during_move_replans_or_fails() -> void:
	var sim := _make_sim(10, 10)
	var a: int = _worker(sim, Vector2i(0, 0), ["haul"])
	var j: int = sim.post_job("haul", "haul", Vector2i(9, 0), 0, 3)
	sim.step_n(3)
	_eq(sim.get_agent(a).state, ColonyAgent.State.MOVING, "agent moving")
	for y: int in range(10):
		sim.grid.set_passable(5, y, false)
	sim.step_n(3)
	_eq(sim.jobs.get_job(j).state, ColonyJob.State.OPEN, "blocked route releases job")
	_eq(sim.jobs.get_job(j).last_release_reason, ColonyReservationRegistry.REASON_PATH_FAILED, "released as path failure")
	_eq(sim.validate(), "", "sim valid")


# ------------------------------------------------------------------------------
# Determinism
# ------------------------------------------------------------------------------

func _determinism_scenario(seed_val: int, ticks: int, wander: int) -> Array[int]:
	var sim := _make_sim(40, 40, seed_val)
	sim.idle_wander_percent = wander
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	for x: int in range(40):
		if x != 20:
			sim.grid.set_passable(x, 20, false)
	for _i: int in range(80):
		var p := Vector2i(rng.randi_range(0, 39), rng.randi_range(0, 19))
		var id: int = sim.add_agent(p)
		sim.set_work_priority(id, "haul", rng.randi_range(1, 4))
		sim.set_work_priority(id, "mine", rng.randi_range(0, 4))
		sim.set_skill(id, "mine", rng.randi_range(0, 8))
	var hashes: Array[int] = []
	for t: int in range(ticks):
		if t % 7 == 0:
			var wt: String = "haul" if (t / 7) % 2 == 0 else "mine"
			var y: int = rng.randi_range(21, 39) if (t / 7) % 3 == 0 else rng.randi_range(0, 19)
			sim.post_job(wt, wt, Vector2i(rng.randi_range(0, 39), y), rng.randi_range(0, 4), rng.randi_range(2, 9))
		if t == 300:
			sim.remove_agent(5)
		if t == 450:
			sim.cancel_job(12)
		sim.step()
		if t == ticks - 1 or t == ticks / 2:
			hashes.append(sim.compute_hash())
	hashes.append(sim.jobs_completed_total)
	return hashes


func test_16_determinism_same_seed_same_hash_different_seed_differs() -> void:
	var a: Array[int] = _determinism_scenario(123, 600, 0)
	var b: Array[int] = _determinism_scenario(123, 600, 0)
	_eq(a, b, "same seed gives identical hashes at tick 300 and 600")
	_ok(a[2] > 0, "scenario completed jobs (%d)" % a[2])
	var c: Array[int] = _determinism_scenario(124, 600, 0)
	_ne(c[1], a[1], "different seed changes hash when seed is part of state")

	var w1: Array[int] = _determinism_scenario(1, 400, 50)
	var w2: Array[int] = _determinism_scenario(1, 400, 50)
	var w3: Array[int] = _determinism_scenario(2, 400, 50)
	_eq(w1, w2, "wandering scenario reproducible from seed")
	_ne(w1[1], w3[1], "different seed changes wandering behaviour and hash")


func test_17_determinism_10000_ticks() -> void:
	var a: Array[int] = _determinism_scenario(77, 10000, 20)
	var b: Array[int] = _determinism_scenario(77, 10000, 20)
	_eq(a[0], b[0], "hash at tick 5,000 identical")
	_eq(a[1], b[1], "hash at tick 10,000 identical")
	_eq(a[2], b[2], "completed count identical")
	print("    [metric] determinism: 10,000 ticks, hash=%d, completed=%d" % [a[1], a[2]])


func test_18_hash_detects_single_field_changes_and_ignores_dictionary_order() -> void:
	var s1 := _make_sim(8, 8, 3)
	var s2 := _make_sim(8, 8, 3)
	var a1: int = s1.add_agent(Vector2i(1, 1))
	s1.set_work_priority(a1, "haul", 2)
	s1.set_work_priority(a1, "mine", 1)
	s1.set_skill(a1, "haul", 3)
	s1.set_skill(a1, "mine", 2)
	var a2: int = s2.add_agent(Vector2i(1, 1))
	s2.set_skill(a2, "mine", 2)
	s2.set_skill(a2, "haul", 3)
	s2.set_work_priority(a2, "mine", 1)
	s2.set_work_priority(a2, "haul", 2)
	_eq(s1.compute_hash(), s2.compute_hash(), "dictionary insertion order does not affect hash")
	var before: int = s1.compute_hash()
	s1.grid.add_tags(4, 4, 1)
	_ne(s1.compute_hash(), before, "tag change alters hash")
	s1.grid.remove_tags(4, 4, 1)
	_eq(s1.compute_hash(), before, "reverting change restores hash")
	s1.get_agent(a1).pos = Vector2i(1, 2)
	_ne(s1.compute_hash(), before, "agent position change alters hash")
	var known: int = ColonySim.fnv1a_64("a".to_utf8_buffer())
	_eq(known, -5808556873153909620, "FNV-1a 64 of 'a' matches reference value 0xaf63dc4c8601ec8c")


# ------------------------------------------------------------------------------
# Pathfinding
# ------------------------------------------------------------------------------

func _maze() -> ColonyGrid:
	# 7x7 maze; S = start (0,0), G = goal (6,6). '#' walls.
	var rows: Array[String] = [
		"S.#....",
		"..#..#.",
		".#..#..",
		".#.##..",
		"...#...",
		".#.#.#.",
		"...#..G",
	]
	var g := ColonyGrid.new(7, 7)
	for y: int in range(7):
		for x: int in range(7):
			if rows[y][x] == "#":
				g.set_passable(x, y, false)
	return g


func _path_is_valid(g: ColonyGrid, start: Vector2i, goal: Vector2i, path: Array, diagonal: bool) -> bool:
	var prev: Vector2i = start
	for p: Vector2i in path:
		if not g.is_passable_v(p):
			return false
		var dx: int = absi(p.x - prev.x)
		var dy: int = absi(p.y - prev.y)
		if diagonal:
			if dx > 1 or dy > 1 or dx + dy == 0:
				return false
		elif dx + dy != 1:
			return false
		prev = p
	return prev == goal


func test_19_astar_maze_4_and_8_way() -> void:
	var g: ColonyGrid = _maze()
	var pf := ColonyGridPath.new()
	var r4: Dictionary = pf.find_path(g, Vector2i(0, 0), Vector2i(6, 6), false)
	_eq(int(r4["status"]), ColonyGridPath.STATUS_FOUND, "4-way path found")
	var p4: Array = r4["path"]
	_ok(_path_is_valid(g, Vector2i(0, 0), Vector2i(6, 6), p4, false), "4-way path is contiguous and walkable")
	# Shortest 4-way route through the maze: verified by breadth-first search below.
	_eq(p4.size(), _bfs_len(g, Vector2i(0, 0), Vector2i(6, 6)), "4-way path has BFS-optimal length")
	_eq(int(r4["cost"]), p4.size() * 10, "4-way cost = 10 per step")

	var r8: Dictionary = pf.find_path(g, Vector2i(0, 0), Vector2i(6, 6), true)
	_eq(int(r8["status"]), ColonyGridPath.STATUS_FOUND, "8-way path found")
	var p8: Array = r8["path"]
	_ok(_path_is_valid(g, Vector2i(0, 0), Vector2i(6, 6), p8, true), "8-way path is contiguous and walkable")
	_ok(int(r8["cost"]) <= int(r4["cost"]), "8-way cost not worse than 4-way")

	var again: Dictionary = pf.find_path(g, Vector2i(0, 0), Vector2i(6, 6), false)
	_eq(again["path"], p4, "same query returns identical path")

	var same: Dictionary = pf.find_path(g, Vector2i(0, 0), Vector2i(0, 0))
	_eq(int(same["status"]), ColonyGridPath.STATUS_FOUND, "start == goal is found")
	_eq((same["path"] as Array).size(), 0, "start == goal has empty path")
	var oob: Dictionary = pf.find_path(g, Vector2i(0, 0), Vector2i(7, 0))
	_eq(int(oob["status"]), ColonyGridPath.STATUS_INVALID, "goal out of bounds invalid")


func _bfs_len(g: ColonyGrid, start: Vector2i, goal: Vector2i) -> int:
	var dist: Dictionary = {start: 0}
	var queue: Array[Vector2i] = [start]
	while not queue.is_empty():
		var cur: Vector2i = queue.pop_front()
		if cur == goal:
			return int(dist[cur])
		for n: Vector2i in g.neighbors4(cur):
			if g.is_passable_v(n) and not dist.has(n):
				dist[n] = int(dist[cur]) + 1
				queue.append(n)
	return -1


func test_20_astar_unreachable_and_no_corner_cutting() -> void:
	var g := ColonyGrid.new(6, 6)
	for y: int in range(6):
		g.set_passable(3, y, false)
	var pf := ColonyGridPath.new()
	var r: Dictionary = pf.find_path(g, Vector2i(0, 0), Vector2i(5, 5))
	_eq(int(r["status"]), ColonyGridPath.STATUS_UNREACHABLE, "walled-off goal unreachable (4-way)")
	_eq((r["path"] as Array).size(), 0, "unreachable path empty")
	var r8: Dictionary = pf.find_path(g, Vector2i(0, 0), Vector2i(5, 5), true)
	_eq(int(r8["status"]), ColonyGridPath.STATUS_UNREACHABLE, "walled-off goal unreachable (8-way)")
	var capped: Dictionary = pf.find_path(ColonyGrid.new(50, 50), Vector2i(0, 0), Vector2i(49, 49), false, 5)
	_eq(int(capped["status"]), ColonyGridPath.STATUS_UNREACHABLE, "expansion cap aborts search")

	# Diagonal squeeze: (1,0) and (0,1) blocked, so (0,0) -> (1,1) may not cut the corner.
	# A diagonal step needs both adjacent orthogonal tiles passable.
	var c := ColonyGrid.new(3, 3)
	c.set_passable(1, 0, false)
	c.set_passable(0, 1, false)
	var rc: Dictionary = pf.find_path(c, Vector2i(0, 0), Vector2i(1, 1), true)
	_eq(int(rc["status"]), ColonyGridPath.STATUS_UNREACHABLE, "diagonal cannot cut between two blocked corners")
	c.set_passable(1, 0, true)
	var rc2: Dictionary = pf.find_path(c, Vector2i(0, 0), Vector2i(1, 1), true)
	_eq(int(rc2["status"]), ColonyGridPath.STATUS_FOUND, "diagonal allowed when one side is open")
	_eq(int(rc2["cost"]), 20, "with one side blocked the route takes two orthogonal steps")
	c.set_passable(0, 1, true)
	var rc3: Dictionary = pf.find_path(c, Vector2i(0, 0), Vector2i(1, 1), true)
	_eq(int(rc3["cost"]), 14, "diagonal step costs 14 when both sides are open")


func test_21_events_report_job_lifecycle() -> void:
	var sim := _make_sim(8, 8)
	var a: int = _worker(sim, Vector2i(0, 0), ["haul"])
	var j: int = sim.post_job("haul", "haul", Vector2i(2, 0), 0, 2)
	var seen: Array[String] = []
	for _i: int in range(10):
		sim.step()
		for ev: Dictionary in sim.get_events():
			seen.append(String(ev["type"]))
			_eq(int(ev["tick"]), sim.tick, "event carries its tick")
	_eq(seen, ["job_reserved", "job_started", "job_completed"], "lifecycle events in order")
	_eq(sim.jobs.get_job(j).completed_by, a, "completed by agent")
	_eq(sim.tick, 10, "step_n and step advance tick")
