class_name ColonyJobBoard
extends RefCounted
## Priority job board with atomic reservation.
##
## Open jobs are indexed per work type in a binary max-heap ordered by
## (priority descending, job id ascending). Heap entries are lazy: a job that is
## reserved, cancelled or finished leaves a stale entry that is skipped and
## dropped when it reaches the top, and a job returning to OPEN is pushed again.
##
## Reservation itself is delegated to a ColonyReservationRegistry under
## KIND_JOB, so jobs, items, tiles and workstations share one claim mechanism.
## The board mirrors owner/token on the job for fast reads.
##
## Best-job selection for an agent ranks candidates by:
##   0. manual "prioritise this" flag (prioritised first),
##   1. the agent's work priority for the job's work type (1 = highest, 4 = lowest),
##   2. job priority (higher first),
##   3. Manhattan distance from the agent to the target (nearer first),
##   4. job id (lower first, stable tie-break).
## Only the top of each work type's heap is not enough for rule 3, so the query
## scans the open jobs of the agent's enabled work types. M3 replaces this scan
## with spatial buckets to meet the 2,000-open-job budget.

const PRIORITY_DISABLED: int = 0
const PRIORITY_HIGHEST: int = 1
const PRIORITY_LOWEST: int = 4

var reservations: ColonyReservationRegistry

## job id -> ColonyJob (all jobs ever posted, including terminal ones).
var _jobs: Dictionary = {}
## work type -> _Heap
var _heaps: Dictionary = {}
var _next_job_id: int = 1
var _open_count: int = 0
var spatial: ColonySpatialIndex = ColonySpatialIndex.new()
var _held_job_ids: Dictionary = {}
var _prioritised_jobs: Dictionary = {}
## job id -> priority at the time of its latest heap push; older entries are stale.
var _entry_priority: Dictionary = {}

## Default reservation lease in ticks; 0 = no expiry.
var default_reservation_ttl: int = 0
## Backoff in ticks applied to a job after a path failure.
var path_failure_backoff: int = 30

var completed_total: int = 0
var cancelled_total: int = 0


func _init(p_reservations: ColonyReservationRegistry = null, p_default_ttl: int = 0) -> void:
	reservations = p_reservations if p_reservations != null else ColonyReservationRegistry.new()
	default_reservation_ttl = p_default_ttl


## Posts a new job and returns its id (> 0), or 0 if the arguments are invalid.
func post_job(type: String, work_type: String, target: Vector2i, priority: int = 0, work_amount: int = 1, tick: int = 0) -> int:
	if work_type.is_empty() or work_amount <= 0:
		return 0
	var job := ColonyJob.new()
	job.id = _next_job_id
	_next_job_id += 1
	job.type = type
	job.work_type = work_type
	job.target = target
	job.priority = priority
	job.work_amount = work_amount
	job.work_remaining = work_amount
	job.posted_tick = tick
	_jobs[job.id] = job
	_push_open(job)
	spatial.insert(job.id, job.work_type, job.target)
	_open_count += 1
	return job.id


func get_job(job_id: int) -> ColonyJob:
	return _jobs.get(job_id, null)


func has_job(job_id: int) -> bool:
	return _jobs.has(job_id)


func job_count() -> int:
	return _jobs.size()


func open_count() -> int:
	return _open_count


## All job ids in ascending order.
func job_ids() -> Array[int]:
	var ids: Array[int] = []
	for k: int in _jobs:
		ids.append(k)
	ids.sort()
	return ids


## Cancels a job in any non-terminal state. Any reservation on it is released.
## Returns true if this call cancelled the job.
func cancel_job(job_id: int) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or job.is_terminal():
		return false
	if job.state == ColonyJob.State.OPEN:
		_open_count -= 1
		spatial.remove(job_id)
	if job.is_held():
		reservations.force_release(ColonyReservationRegistry.KIND_JOB, job_id)
		_held_job_ids.erase(job_id)
		job.release_count += 1
	_prioritised_jobs.erase(job_id)
	job.state = ColonyJob.State.CANCELLED
	job.reserved_by = -1
	job.reservation_token = 0
	job.reservation_expires = -1
	job.last_release_reason = ColonyReservationRegistry.REASON_CANCELLED
	cancelled_total += 1
	return true


## Atomically reserves an OPEN job for agent_id. Returns true on success.
func try_reserve(agent_id: int, job_id: int, tick: int = 0, ttl_ticks: int = -1) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or job.state != ColonyJob.State.OPEN:
		return false
	var ttl: int = default_reservation_ttl if ttl_ticks < 0 else ttl_ticks
	var token: int = reservations.try_reserve(ColonyReservationRegistry.KIND_JOB, job_id, agent_id, tick, ttl)
	if token == 0:
		return false
	job.state = ColonyJob.State.RESERVED
	job.reserved_by = agent_id
	job.reservation_token = token
	job.reservation_expires = reservations.expiry_of(ColonyReservationRegistry.KIND_JOB, job_id)
	_open_count -= 1
	spatial.remove(job_id)
	_held_job_ids[job_id] = true
	return true


## Marks a RESERVED job as IN_PROGRESS for its owner. Returns false otherwise.
func start_work(agent_id: int, job_id: int) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or job.state != ColonyJob.State.RESERVED or job.reserved_by != agent_id:
		return false
	job.state = ColonyJob.State.IN_PROGRESS
	return true


## Returns a held job to OPEN. Only the current holder may release it; a stale
## holder (job already released, expired or re-reserved) gets false and changes nothing.
## Returns true only when this call moved the job back to OPEN.
func release(job_id: int, agent_id: int, reason: String = ColonyReservationRegistry.REASON_RELEASED) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or not job.is_held() or job.reserved_by != agent_id:
		return false
	if not reservations.release(ColonyReservationRegistry.KIND_JOB, job_id, agent_id, job.reservation_token):
		return false
	_reopen(job, reason)
	return true


## Releases a held job regardless of holder, e.g. when its holder was removed.
## Returns the former holder, or -1 if the job was not held.
func force_release(job_id: int, reason: String) -> int:
	var job: ColonyJob = get_job(job_id)
	if job == null or not job.is_held():
		return -1
	var former: int = job.reserved_by
	reservations.force_release(ColonyReservationRegistry.KIND_JOB, job_id)
	_reopen(job, reason)
	return former


## Releases every job held by agent_id (agent removed / died). Returns released job ids ascending.
func release_all_for_agent(agent_id: int, reason: String = ColonyReservationRegistry.REASON_OWNER_REMOVED) -> Array[int]:
	var out: Array[int] = []
	for id: int in job_ids():
		var job: ColonyJob = _jobs[id]
		if job.is_held() and job.reserved_by == agent_id:
			force_release(id, reason)
			out.append(id)
	return out


## Applies registry expiries that concern jobs. Call after reservations.expire(tick)
## is not used; the board expires its own job claims so job state stays in sync.
func expire_reservations(tick: int) -> Array[int]:
	var expired: Array[int] = []
	if _held_job_ids.is_empty():
		return expired
	var held: Array = _held_job_ids.keys()
	held.sort()
	for id: int in held:
		var job: ColonyJob = _jobs[id]
		if job.is_held() and job.reservation_expires >= 0 and tick >= job.reservation_expires:
			force_release(id, ColonyReservationRegistry.REASON_EXPIRED)
			expired.append(id)
	return expired


## Renews the lease of a held job. Returns false if agent_id is not the holder.
func renew(job_id: int, agent_id: int, tick: int, ttl_ticks: int) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or not job.is_held() or job.reserved_by != agent_id:
		return false
	if not reservations.renew(ColonyReservationRegistry.KIND_JOB, job_id, agent_id, job.reservation_token, tick, ttl_ticks):
		return false
	job.reservation_expires = reservations.expiry_of(ColonyReservationRegistry.KIND_JOB, job_id)
	return true


## Records a path failure: releases the job back to OPEN and applies retry backoff.
func fail_path(job_id: int, agent_id: int, tick: int) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or not job.is_held() or job.reserved_by != agent_id:
		return false
	if not release(job_id, agent_id, ColonyReservationRegistry.REASON_PATH_FAILED):
		return false
	job.path_failures += 1
	job.retry_after_tick = tick + path_failure_backoff
	return true


## Applies work to an IN_PROGRESS job. Returns remaining work, or -1 if rejected.
## When remaining reaches 0 the job becomes DONE and its reservation is released.
func apply_work(job_id: int, agent_id: int, amount: int, tick: int) -> int:
	var job: ColonyJob = get_job(job_id)
	if job == null or job.state != ColonyJob.State.IN_PROGRESS or job.reserved_by != agent_id or amount <= 0:
		return -1
	job.work_remaining = maxi(job.work_remaining - amount, 0)
	if job.work_remaining == 0:
		complete(job_id, agent_id, tick)
	return job.work_remaining


## Completes a held job owned by agent_id. Returns true only on the first completion.
func complete(job_id: int, agent_id: int, tick: int) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or not job.is_held() or job.reserved_by != agent_id:
		return false
	reservations.release(ColonyReservationRegistry.KIND_JOB, job_id, agent_id, job.reservation_token)
	job.state = ColonyJob.State.DONE
	job.work_remaining = 0
	job.completed_by = agent_id
	job.completed_tick = tick
	job.reserved_by = -1
	job.reservation_token = 0
	job.reservation_expires = -1
	_held_job_ids.erase(job_id)
	_prioritised_jobs.erase(job_id)
	completed_total += 1
	return true


## Sets or clears the manual "prioritise this" flag on a non-terminal job.
func set_prioritised(job_id: int, prioritised: bool) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or job.is_terminal():
		return false
	job.prioritised = prioritised
	if prioritised:
		_prioritised_jobs[job_id] = true
	else:
		_prioritised_jobs.erase(job_id)
	return true


## Changes the priority of an OPEN job. Returns false for held or terminal jobs.
func set_priority(job_id: int, priority: int) -> bool:
	var job: ColonyJob = get_job(job_id)
	if job == null or job.state != ColonyJob.State.OPEN:
		return false
	if job.priority != priority:
		job.priority = priority
		_push_open(job)
	return true


## Open job ids of one work type in heap order (priority desc, id asc).
func open_jobs_in_priority_order(work_type: String) -> Array[int]:
	var out: Array[int] = []
	if not _heaps.has(work_type):
		return out
	var heap: _Heap = _heaps[work_type]
	var copy: Array[int] = heap.ids.duplicate()
	var scratch := _Heap.new()
	scratch.priority_of = _jobs
	scratch.ids = copy
	while not scratch.ids.is_empty():
		var id: int = scratch.pop()
		var job: ColonyJob = _jobs[id]
		if job.state == ColonyJob.State.OPEN and _entry_priority.get(id, job.priority) == job.priority and not out.has(id):
			out.append(id)
	return out


## Picks the best OPEN job for an agent, or 0 if none.
## work_priorities: work type -> 1..4 (0 or missing = disabled).
## skip: job id -> tick until which the agent personally avoids the job.
## Updates an open job's target tile in the spatial index.
func update_target(job_id: int, new_target: Vector2i) -> void:
	var job: ColonyJob = get_job(job_id)
	if job == null:
		return
	if job.target != new_target:
		job.target = new_target
		if job.state == ColonyJob.State.OPEN:
			spatial.insert(job_id, job.work_type, new_target)


## Peeks the highest priority among OPEN jobs in a work type's heap (lazily drops stale tops).
func _top_priority(work_type: String) -> int:
	if not _heaps.has(work_type):
		return -2147483648
	var heap: _Heap = _heaps[work_type]
	while not heap.ids.is_empty():
		var top_id: int = heap.ids[0]
		var job: ColonyJob = _jobs[top_id]
		if job.state == ColonyJob.State.OPEN and int(_entry_priority.get(top_id, job.priority)) == job.priority:
			return job.priority
		heap.pop()
	return -2147483648


func find_best_job(agent_pos: Vector2i, work_priorities: Dictionary, tick: int, skip: Dictionary = {}, job_type_priorities: Dictionary = {}, job_overrides: Dictionary = {}, reachability: Callable = Callable(), preferred_job_id: int = 0) -> int:
	if _open_count == 0:
		return 0
	var has_overrides: bool = not job_type_priorities.is_empty() or not job_overrides.is_empty()
	# Fast spatial-ring path when there are many open jobs and no per-job overrides.
	if not has_overrides and _open_count >= 64:
		return _find_best_job_spatial(agent_pos, work_priorities, tick, skip, reachability, preferred_job_id)
	var best_id: int = 0
	var best_manual: bool = false
	var best_pref: bool = false
	var best_wp: int = 0
	var best_priority: int = 0
	var best_dist: int = 0
	var seen: Dictionary = {}
	var wt_list: Array = _heaps.keys() if has_overrides else work_priorities.keys()
	wt_list.sort()
	for wt: String in wt_list:
		if not _heaps.has(wt):
			continue
		var base_wp: int = int(work_priorities.get(wt, PRIORITY_DISABLED))
		if not has_overrides and base_wp <= PRIORITY_DISABLED:
			continue
		var heap: _Heap = _heaps[wt]
		for id: int in heap.ids:
			var job: ColonyJob = _jobs[id]
			if job.state != ColonyJob.State.OPEN or int(_entry_priority.get(id, job.priority)) != job.priority:
				continue
			if seen.has(id):
				continue
			seen[id] = true
			var wp: int = base_wp
			if job_overrides.has(id):
				wp = int(job_overrides[id])
			elif job_type_priorities.has(job.type):
				wp = int(job_type_priorities[job.type])
			if wp <= PRIORITY_DISABLED:
				continue
			if job.retry_after_tick > tick:
				continue
			if skip.has(id) and int(skip[id]) > tick:
				continue
			if reachability.is_valid() and not bool(reachability.call(job.target)):
				continue
			var is_pref: bool = preferred_job_id != 0 and id == preferred_job_id
			var dist: int = ColonyGrid.manhattan(agent_pos, job.target)
			var better: bool = false
			if best_id == 0:
				better = true
			elif job.prioritised != best_manual:
				better = job.prioritised
			elif is_pref != best_pref:
				better = is_pref
			elif wp != best_wp:
				better = wp < best_wp
			elif job.priority != best_priority:
				better = job.priority > best_priority
			elif dist != best_dist:
				better = dist < best_dist
			elif id < best_id:
				better = true
			if better:
				best_id = id
				best_manual = job.prioritised
				best_pref = is_pref
				best_wp = wp
				best_priority = job.priority
				best_dist = dist
	return best_id


## Concentric spatial-ring query: exact same ranking as find_best_job(), O(local) on large maps.
func _find_best_job_spatial(agent_pos: Vector2i, work_priorities: Dictionary, tick: int, skip: Dictionary, reachability: Callable, preferred_job_id: int) -> int:
	# 1. Check manually prioritised jobs first (usually empty or tiny).
	if not _prioritised_jobs.is_empty():
		var pbest: int = 0
		var pwp: int = 0
		var pprio: int = 0
		var pdist: int = 0
		for id: int in _prioritised_jobs:
			var job: ColonyJob = _jobs[id]
			if job.state != ColonyJob.State.OPEN or job.retry_after_tick > tick:
				continue
			var wp: int = int(work_priorities.get(job.work_type, PRIORITY_DISABLED))
			if wp <= PRIORITY_DISABLED:
				continue
			if skip.has(id) and int(skip[id]) > tick:
				continue
			if reachability.is_valid() and not bool(reachability.call(job.target)):
				continue
			var dist: int = ColonyGrid.manhattan(agent_pos, job.target)
			if pbest == 0 or wp < pwp or (wp == pwp and (job.priority > pprio or (job.priority == pprio and (dist < pdist or (dist == pdist and id < pbest))))):
				pbest = id
				pwp = wp
				pprio = job.priority
				pdist = dist
		if pbest != 0:
			return pbest

	# 2. Check preferred (resumed) job directly.
	if preferred_job_id != 0 and _jobs.has(preferred_job_id):
		var pj: ColonyJob = _jobs[preferred_job_id]
		if pj.state == ColonyJob.State.OPEN and pj.retry_after_tick <= tick and int(work_priorities.get(pj.work_type, 0)) > 0:
			if not (skip.has(preferred_job_id) and int(skip[preferred_job_id]) > tick):
				if not reachability.is_valid() or bool(reachability.call(pj.target)):
					return preferred_job_id

	# 3. Group enabled work types by priority tier 1..4 and search highest tier first.
	var origin_chunk: Vector2i = spatial.chunk_of(agent_pos)
	var cs: int = spatial.chunk_size
	var ring_ids: Array[int] = []
	for tier: int in range(PRIORITY_HIGHEST, PRIORITY_LOWEST + 1):
		var wts: Array[String] = []
		var tier_max_prio: int = -2147483648
		for wt: String in work_priorities:
			if int(work_priorities[wt]) == tier and spatial.count_for(wt) > 0:
				wts.append(wt)
				tier_max_prio = maxi(tier_max_prio, _top_priority(wt))
		if wts.is_empty():
			continue
		wts.sort()
		var best_id: int = 0
		var best_prio: int = -2147483648
		var best_dist: int = 0
		var max_radius: int = 24
		for r: int in range(max_radius + 1):
			# Lower bound on Manhattan distance for any tile in ring r is (r - 1) * cs + 1 when r >= 2.
			if best_id != 0 and best_prio == tier_max_prio and r >= 2 and (r - 1) * cs > best_dist:
				break
			ring_ids.clear()
			for wt: String in wts:
				spatial.collect_ring(wt, origin_chunk.x, origin_chunk.y, r, ring_ids)
			for id: int in ring_ids:
				var job: ColonyJob = _jobs[id]
				if job.state != ColonyJob.State.OPEN or job.retry_after_tick > tick:
					continue
				if skip.has(id) and int(skip[id]) > tick:
					continue
				if best_id != 0 and job.priority < best_prio:
					continue
				var dist: int = ColonyGrid.manhattan(agent_pos, job.target)
				if best_id != 0 and job.priority == best_prio and (dist > best_dist or (dist == best_dist and id > best_id)):
					continue
				if reachability.is_valid() and not bool(reachability.call(job.target)):
					continue
				best_id = id
				best_prio = job.priority
				best_dist = dist
		if best_id != 0:
			return best_id
	return 0


## Checks board state agrees with the reservation registry. Empty string = ok.
func validate() -> String:
	var open: int = 0
	for id: int in _jobs:
		var job: ColonyJob = _jobs[id]
		var claimed: bool = reservations.is_reserved(ColonyReservationRegistry.KIND_JOB, id)
		if job.state == ColonyJob.State.OPEN:
			open += 1
			if claimed:
				return "open job %d is claimed" % id
		elif job.is_held():
			if not claimed:
				return "held job %d has no claim" % id
			if reservations.owner_of(ColonyReservationRegistry.KIND_JOB, id) != job.reserved_by:
				return "held job %d owner mismatch" % id
			if reservations.token_of(ColonyReservationRegistry.KIND_JOB, id) != job.reservation_token:
				return "held job %d token mismatch" % id
		elif claimed:
			return "terminal job %d still claimed" % id
	if open != _open_count:
		return "open_count %d != actual %d" % [_open_count, open]
	return ""


## Serialises every job in id order. Heap contents are derived and rebuilt on load.
func to_dict() -> Dictionary:
	var list: Array = []
	for id: int in job_ids():
		var j: ColonyJob = _jobs[id]
		list.append([j.id, j.type, j.work_type, j.target.x, j.target.y, j.priority, j.work_amount, j.work_remaining,
			int(j.state), j.reserved_by, j.reservation_token, j.reservation_expires, j.posted_tick, j.release_count,
			j.last_release_reason, j.path_failures, j.retry_after_tick, j.completed_by, j.completed_tick, j.prioritised])
	return {
		"next": _next_job_id,
		"open": _open_count,
		"completed": completed_total,
		"cancelled": cancelled_total,
		"ttl": default_reservation_ttl,
		"backoff": path_failure_backoff,
		"jobs": list,
	}


func restore(data: Dictionary) -> void:
	_jobs.clear()
	_heaps.clear()
	_entry_priority.clear()
	spatial.clear()
	_held_job_ids.clear()
	_prioritised_jobs.clear()
	_next_job_id = int(data["next"])
	_open_count = int(data["open"])
	completed_total = int(data["completed"])
	cancelled_total = int(data["cancelled"])
	default_reservation_ttl = int(data["ttl"])
	path_failure_backoff = int(data["backoff"])
	for e: Array in data["jobs"]:
		var j := ColonyJob.new()
		j.id = int(e[0])
		j.type = String(e[1])
		j.work_type = String(e[2])
		j.target = Vector2i(int(e[3]), int(e[4]))
		j.priority = int(e[5])
		j.work_amount = int(e[6])
		j.work_remaining = int(e[7])
		j.state = int(e[8]) as ColonyJob.State
		j.reserved_by = int(e[9])
		j.reservation_token = int(e[10])
		j.reservation_expires = int(e[11])
		j.posted_tick = int(e[12])
		j.release_count = int(e[13])
		j.last_release_reason = String(e[14])
		j.path_failures = int(e[15])
		j.retry_after_tick = int(e[16])
		j.completed_by = int(e[17])
		j.completed_tick = int(e[18])
		j.prioritised = bool(e[19])
		_jobs[j.id] = j
	for id: int in job_ids():
		var j: ColonyJob = _jobs[id]
		if j.state == ColonyJob.State.OPEN:
			_push_open(j)
			spatial.insert(j.id, j.work_type, j.target)
		elif j.is_held():
			_held_job_ids[j.id] = true
		if j.prioritised and not j.is_terminal():
			_prioritised_jobs[j.id] = true


func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, _next_job_id)
	h = ColonySim.fnv_int(h, default_reservation_ttl)
	h = ColonySim.fnv_int(h, path_failure_backoff)
	for id: int in job_ids():
		h = (_jobs[id] as ColonyJob).hash_into(h)
	return h


func _reopen(job: ColonyJob, reason: String) -> void:
	job.state = ColonyJob.State.OPEN
	job.reserved_by = -1
	job.reservation_token = 0
	job.reservation_expires = -1
	job.release_count += 1
	job.last_release_reason = reason
	_held_job_ids.erase(job.id)
	_open_count += 1
	_push_open(job)
	spatial.insert(job.id, job.work_type, job.target)


func _push_open(job: ColonyJob) -> void:
	if not _heaps.has(job.work_type):
		_heaps[job.work_type] = _Heap.new()
	var heap: _Heap = _heaps[job.work_type]
	heap.priority_of = _jobs
	heap.entry_priority = _entry_priority
	_entry_priority[job.id] = job.priority
	heap.push(job.id)
	heap.compactions_pending += 1
	if heap.ids.size() > 16 and heap.ids.size() > 2 * _open_count + 8:
		_compact(job.work_type)


## Rebuilds one work type's heap from its live OPEN jobs, dropping stale entries.
func _compact(work_type: String) -> void:
	var heap: _Heap = _heaps[work_type]
	var fresh: Array[int] = []
	var added: Dictionary = {}
	for id: int in heap.ids:
		var job: ColonyJob = _jobs[id]
		if job.state == ColonyJob.State.OPEN and int(_entry_priority.get(id, job.priority)) == job.priority and not added.has(id):
			added[id] = true
			fresh.append(id)
	fresh.sort()
	heap.ids = fresh
	heap.heapify()


## Binary max-heap of job ids ordered by (priority desc, id asc).
class _Heap:
	extends RefCounted
	var ids: Array[int] = []
	var entry_priority: Dictionary = {}
	var compactions_pending: int = 0
	## job id -> ColonyJob, shared with the board.
	var priority_of: Dictionary = {}

	func push(id: int) -> void:
		ids.append(id)
		var i: int = ids.size() - 1
		while i > 0:
			var parent: int = (i - 1) >> 1
			if _before(ids[i], ids[parent]):
				_swap(i, parent)
				i = parent
			else:
				break

	func pop() -> int:
		var top: int = ids[0]
		var last: int = ids.pop_back()
		if not ids.is_empty():
			ids[0] = last
			var i: int = 0
			var n: int = ids.size()
			while true:
				var l: int = 2 * i + 1
				var r: int = l + 1
				var best: int = i
				if l < n and _before(ids[l], ids[best]):
					best = l
				if r < n and _before(ids[r], ids[best]):
					best = r
				if best == i:
					break
				_swap(i, best)
				i = best
		return top

	func heapify() -> void:
		var i: int = (ids.size() >> 1) - 1
		while i >= 0:
			_sift_down(i)
			i -= 1

	func _sift_down(start: int) -> void:
		var i: int = start
		var n: int = ids.size()
		while true:
			var l: int = 2 * i + 1
			var r: int = l + 1
			var best: int = i
			if l < n and _before(ids[l], ids[best]):
				best = l
			if r < n and _before(ids[r], ids[best]):
				best = r
			if best == i:
				break
			_swap(i, best)
			i = best

	## True if job a ranks strictly before job b.
	func _before(a: int, b: int) -> bool:
		var pa: int = int(entry_priority.get(a, (priority_of[a] as ColonyJob).priority))
		var pb: int = int(entry_priority.get(b, (priority_of[b] as ColonyJob).priority))
		if pa != pb:
			return pa > pb
		return a < b

	func _swap(i: int, j: int) -> void:
		var t: int = ids[i]
		ids[i] = ids[j]
		ids[j] = t
