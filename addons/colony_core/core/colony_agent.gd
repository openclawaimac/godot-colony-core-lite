class_name ColonyAgent
extends RefCounted
## Plain-data colonist state. No Node per agent: the sim stores agents in arrays
## indexed by id, which keeps stepping and hashing deterministic and cheap.

enum State {
	IDLE,         ## No job and nothing to do this tick.
	SEEKING_JOB,  ## Looking for a job on the board.
	MOVING,       ## Travelling to a reserved job's target.
	WORKING,      ## Working on the job at its target.
}

## Work priority values: 0 = disabled, 1 = highest, 4 = lowest.
const PRIORITY_DISABLED: int = 0

var id: int = 0
var pos: Vector2i = Vector2i.ZERO
var state: State = State.IDLE

## work type -> priority 0..4. Missing entries count as disabled.
var work_priorities: Dictionary = {}
## job type -> priority 0..4 (overrides work_priorities for that job type; Pro).
var job_type_priorities: Dictionary = {}
## job id -> priority 0..4 (overrides priority for a specific job instance; Pro).
var job_overrides: Dictionary = {}
## work type -> skill level >= 0. Work per tick = 1 + skill / 4 (integer division).
var skills: Dictionary = {}

## Job currently reserved by this agent, or 0.
var job_id: int = 0
## Reservation token for job_id, or 0.
var reservation_token: int = 0
## Remaining path steps (next step first).
var path: Array[Vector2i] = []

## Units this agent can carry per haul trip.
var carry_capacity: int = 10
## Stack id the agent is carrying, or 0.
var carried_stack: int = 0

## job id -> tick until which this agent avoids that job (after its own path failure).
var avoid_until: Dictionary = {}

var jobs_completed: int = 0
var path_failures: int = 0
## Tick the agent last changed state.
var state_tick: int = 0


func set_work_priority(work_type: String, priority: int) -> void:
	work_priorities[work_type] = clampi(priority, 0, 4)


func get_work_priority(work_type: String) -> int:
	return int(work_priorities.get(work_type, PRIORITY_DISABLED))


func set_job_type_priority(job_type: String, priority: int) -> void:
	job_type_priorities[job_type] = clampi(priority, 0, 4)


func clear_job_type_priority(job_type: String) -> void:
	job_type_priorities.erase(job_type)


func set_job_override(p_job_id: int, priority: int) -> void:
	job_overrides[p_job_id] = clampi(priority, 0, 4)


func clear_job_override(p_job_id: int) -> void:
	job_overrides.erase(p_job_id)


func effective_priority(p_job_id: int, job_type: String, work_type: String) -> int:
	if job_overrides.has(p_job_id):
		return int(job_overrides[p_job_id])
	if job_type_priorities.has(job_type):
		return int(job_type_priorities[job_type])
	return get_work_priority(work_type)


func is_work_enabled(work_type: String) -> bool:
	return get_work_priority(work_type) > PRIORITY_DISABLED


func set_skill(work_type: String, level: int) -> void:
	skills[work_type] = maxi(level, 0)


func get_skill(work_type: String) -> int:
	return int(skills.get(work_type, 0))


func work_per_tick(work_type: String) -> int:
	return 1 + get_skill(work_type) / 4


static func state_name(s: State) -> String:
	match s:
		State.IDLE:
			return "IDLE"
		State.SEEKING_JOB:
			return "SEEKING_JOB"
		State.MOVING:
			return "MOVING"
		State.WORKING:
			return "WORKING"
	return "UNKNOWN"


func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, id)
	h = ColonySim.fnv_int(h, pos.x)
	h = ColonySim.fnv_int(h, pos.y)
	h = ColonySim.fnv_int(h, int(state))
	h = ColonySim.fnv_int(h, job_id)
	h = ColonySim.fnv_int(h, reservation_token)
	h = ColonySim.fnv_int(h, carry_capacity)
	h = ColonySim.fnv_int(h, carried_stack)
	var wts: Array = work_priorities.keys()
	wts.sort()
	for wt: String in wts:
		h = ColonySim.fnv_string(h, wt)
		h = ColonySim.fnv_int(h, int(work_priorities[wt]))
	var jts: Array = job_type_priorities.keys()
	jts.sort()
	for jt: String in jts:
		h = ColonySim.fnv_string(h, jt)
		h = ColonySim.fnv_int(h, int(job_type_priorities[jt]))
	var jos: Array = job_overrides.keys()
	jos.sort()
	for jid: int in jos:
		h = ColonySim.fnv_int(h, jid)
		h = ColonySim.fnv_int(h, int(job_overrides[jid]))
	var sk: Array = skills.keys()
	sk.sort()
	for wt: String in sk:
		h = ColonySim.fnv_string(h, wt)
		h = ColonySim.fnv_int(h, int(skills[wt]))
	h = ColonySim.fnv_int(h, path.size())
	for p: Vector2i in path:
		h = ColonySim.fnv_int(h, p.x)
		h = ColonySim.fnv_int(h, p.y)
	var av: Array = avoid_until.keys()
	av.sort()
	for j: int in av:
		h = ColonySim.fnv_int(h, j)
		h = ColonySim.fnv_int(h, int(avoid_until[j]))
	h = ColonySim.fnv_int(h, jobs_completed)
	h = ColonySim.fnv_int(h, path_failures)
	h = ColonySim.fnv_int(h, state_tick)
	return h


func to_array() -> Array:
	var wp: Array = []
	var wts: Array = work_priorities.keys()
	wts.sort()
	for wt: String in wts:
		wp.append([wt, int(work_priorities[wt])])
	var sk: Array = []
	var sks: Array = skills.keys()
	sks.sort()
	for wt: String in sks:
		sk.append([wt, int(skills[wt])])
	var pts: Array = []
	for p: Vector2i in path:
		pts.append([p.x, p.y])
	var av: Array = []
	var avk: Array = avoid_until.keys()
	avk.sort()
	for j: int in avk:
		av.append([j, int(avoid_until[j])])
	var jtp: Array = []
	var jts: Array = job_type_priorities.keys()
	jts.sort()
	for jt: String in jts:
		jtp.append([jt, int(job_type_priorities[jt])])
	var jov: Array = []
	var jos: Array = job_overrides.keys()
	jos.sort()
	for jid: int in jos:
		jov.append([jid, int(job_overrides[jid])])
	return [id, pos.x, pos.y, int(state), job_id, reservation_token, carry_capacity, carried_stack, wp, sk, pts, av, jobs_completed, path_failures, state_tick, jtp, jov]


static func from_array(e: Array) -> ColonyAgent:
	var a := ColonyAgent.new()
	a.id = int(e[0])
	a.pos = Vector2i(int(e[1]), int(e[2]))
	a.state = int(e[3]) as State
	a.job_id = int(e[4])
	a.reservation_token = int(e[5])
	a.carry_capacity = int(e[6])
	a.carried_stack = int(e[7])
	for pair: Array in e[8]:
		a.work_priorities[String(pair[0])] = int(pair[1])
	for pair: Array in e[9]:
		a.skills[String(pair[0])] = int(pair[1])
	for p: Array in e[10]:
		a.path.append(Vector2i(int(p[0]), int(p[1])))
	for pair: Array in e[11]:
		a.avoid_until[int(pair[0])] = int(pair[1])
	a.jobs_completed = int(e[12])
	a.path_failures = int(e[13])
	a.state_tick = int(e[14])
	if e.size() > 15:
		for pair: Array in e[15]:
			a.job_type_priorities[String(pair[0])] = int(pair[1])
	if e.size() > 16:
		for pair: Array in e[16]:
			a.job_overrides[int(pair[0])] = int(pair[1])
	return a
