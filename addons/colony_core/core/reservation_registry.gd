class_name ColonyReservationRegistry
extends RefCounted
## Generic, race-free reservation registry for any claimable target.
##
## A target is identified by a (kind, key) pair. Built-in kinds cover jobs, items,
## tiles and workstations; games may register more kinds. Each live reservation
## carries a monotonically increasing token, the owner id and an expiry tick.
##
## Race freedom does not rely on locks: the simulation is single-writer. Every
## mutation happens synchronously inside one ColonySim.step() (or an explicit
## command applied between steps), so a check-then-claim can never interleave
## with another claim. try_reserve() is therefore atomic by construction.
##
## Tokens protect against stale releases: a holder that lost its claim (expiry,
## owner removal) and later calls release with its old token is rejected instead
## of freeing the new owner's claim.

const KIND_JOB: int = 1
const KIND_ITEM: int = 2
const KIND_TILE: int = 3
const KIND_WORKSTATION: int = 4

const NO_OWNER: int = -1
const NO_EXPIRY: int = -1

## Release / claim reasons (stable strings for logs, events and tests).
const REASON_CLAIMED: String = "claimed"
const REASON_RELEASED: String = "released"
const REASON_CANCELLED: String = "cancelled"
const REASON_OWNER_REMOVED: String = "owner_removed"
const REASON_PATH_FAILED: String = "path_failed"
const REASON_EXPIRED: String = "expired"
const REASON_COMPLETED: String = "completed"

## kind -> Dictionary[int key -> Dictionary record]
var _by_kind: Dictionary = {}
## owner id -> Dictionary[int packed target -> true]
var _by_owner: Dictionary = {}
var _next_token: int = 1
var _live_count: int = 0
var _expiring_non_job: int = 0

## Lifetime counters, useful for debug overlays and leak checks in tests.
var claims_total: int = 0
var releases_total: int = 0
var rejected_claims_total: int = 0
var stale_releases_total: int = 0


## Claims (kind, key) for owner_id. Returns the reservation token (> 0), or 0 if
## another owner holds it. Re-claiming one's own target returns the same token.
## ttl_ticks <= 0 means the claim never expires on its own.
func try_reserve(kind: int, key: int, owner_id: int, tick: int, ttl_ticks: int = 0) -> int:
	var bucket: Dictionary = _bucket(kind)
	if bucket.has(key):
		var held: Dictionary = bucket[key]
		if int(held["owner"]) == owner_id:
			return int(held["token"])
		rejected_claims_total += 1
		return 0
	var token: int = _next_token
	_next_token += 1
	bucket[key] = {
		"owner": owner_id,
		"token": token,
		"expires": tick + ttl_ticks if ttl_ticks > 0 else NO_EXPIRY,
		"claimed_tick": tick,
	}
	var owned: Dictionary = _by_owner.get(owner_id, {})
	owned[_pack(kind, key)] = true
	_by_owner[owner_id] = owned
	_live_count += 1
	if kind != KIND_JOB and ttl_ticks > 0:
		_expiring_non_job += 1
	claims_total += 1
	return token


## Releases (kind, key) if owner_id holds it and, when token > 0, the token matches.
## Returns true only when a live claim was actually removed by this call.
func release(kind: int, key: int, owner_id: int, token: int = 0) -> bool:
	var bucket: Dictionary = _bucket(kind)
	if not bucket.has(key):
		return false
	var held: Dictionary = bucket[key]
	if int(held["owner"]) != owner_id or (token > 0 and int(held["token"]) != token):
		stale_releases_total += 1
		return false
	_remove(kind, key, held)
	return true


## Removes whatever claim exists on (kind, key), regardless of owner. Used when the
## target itself disappears (job cancelled, item consumed). Returns the former owner or NO_OWNER.
func force_release(kind: int, key: int) -> int:
	var bucket: Dictionary = _bucket(kind)
	if not bucket.has(key):
		return NO_OWNER
	var held: Dictionary = bucket[key]
	var owner: int = int(held["owner"])
	_remove(kind, key, held)
	return owner


## Releases every claim held by owner_id. Returns the released targets as
## Array of Vector2i(kind, key), sorted by kind then key.
func release_all_owned_by(owner_id: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if not _by_owner.has(owner_id):
		return out
	var owned: Dictionary = _by_owner[owner_id]
	var packed: Array = owned.keys()
	packed.sort()
	for p: int in packed:
		var kind: int = p >> 32
		var key: int = p & 0xFFFFFFFF
		var bucket: Dictionary = _bucket(kind)
		if bucket.has(key):
			_remove(kind, key, bucket[key])
			out.append(Vector2i(kind, key))
	return out


## Releases claims whose expiry tick has been reached. Returns released records
## as Dictionaries {kind, key, owner, token}, sorted by kind then key.
func expire(tick: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var kinds: Array = _by_kind.keys()
	kinds.sort()
	for kind: int in kinds:
		var bucket: Dictionary = _by_kind[kind]
		var keys: Array = bucket.keys()
		keys.sort()
		for key: int in keys:
			var held: Dictionary = bucket[key]
			var expires: int = int(held["expires"])
			if expires != NO_EXPIRY and tick >= expires:
				out.append({"kind": kind, "key": key, "owner": int(held["owner"]), "token": int(held["token"])})
		for rec: Dictionary in out:
			if int(rec["kind"]) == kind:
				_remove(kind, int(rec["key"]), bucket[int(rec["key"])])
	return out


## Extends a live claim's expiry. Returns false if the owner/token does not match.
func renew(kind: int, key: int, owner_id: int, token: int, tick: int, ttl_ticks: int) -> bool:
	var bucket: Dictionary = _bucket(kind)
	if not bucket.has(key):
		return false
	var held: Dictionary = bucket[key]
	if int(held["owner"]) != owner_id or int(held["token"]) != token:
		return false
	held["expires"] = tick + ttl_ticks if ttl_ticks > 0 else NO_EXPIRY
	return true


func is_reserved(kind: int, key: int) -> bool:
	return _bucket(kind).has(key)


func owner_of(kind: int, key: int) -> int:
	var bucket: Dictionary = _bucket(kind)
	if not bucket.has(key):
		return NO_OWNER
	return int((bucket[key] as Dictionary)["owner"])


func token_of(kind: int, key: int) -> int:
	var bucket: Dictionary = _bucket(kind)
	if not bucket.has(key):
		return 0
	return int((bucket[key] as Dictionary)["token"])


func expiry_of(kind: int, key: int) -> int:
	var bucket: Dictionary = _bucket(kind)
	if not bucket.has(key):
		return NO_EXPIRY
	return int((bucket[key] as Dictionary)["expires"])


func is_available_for(kind: int, key: int, owner_id: int) -> bool:
	var owner: int = owner_of(kind, key)
	return owner == NO_OWNER or owner == owner_id


func live_count() -> int:
	return _live_count


func has_expiring_non_job() -> bool:
	return _expiring_non_job > 0


## Number of live claims held by owner_id.
func count_owned_by(owner_id: int) -> int:
	if not _by_owner.has(owner_id):
		return 0
	return (_by_owner[owner_id] as Dictionary).size()


## All live claims sorted by kind then key: Array of Dictionaries {kind, key, owner, token, expires}.
func list_claims() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var kinds: Array = _by_kind.keys()
	kinds.sort()
	for kind: int in kinds:
		var bucket: Dictionary = _by_kind[kind]
		var keys: Array = bucket.keys()
		keys.sort()
		for key: int in keys:
			var held: Dictionary = bucket[key]
			out.append({
				"kind": kind,
				"key": key,
				"owner": int(held["owner"]),
				"token": int(held["token"]),
				"expires": int(held["expires"]),
			})
	return out


## Checks internal indexes agree. Returns an empty string when consistent.
func validate() -> String:
	var counted: int = 0
	for kind: int in _by_kind:
		counted += (_by_kind[kind] as Dictionary).size()
	if counted != _live_count:
		return "live_count %d != stored %d" % [_live_count, counted]
	var owned_total: int = 0
	for owner: int in _by_owner:
		var owned: Dictionary = _by_owner[owner]
		owned_total += owned.size()
		for p: int in owned:
			var kind: int = p >> 32
			var key: int = p & 0xFFFFFFFF
			if owner_of(kind, key) != owner:
				return "owner index points at target %d/%d not owned by %d" % [kind, key, owner]
	if owned_total != _live_count:
		return "owner index size %d != live %d" % [owned_total, _live_count]
	return ""


func to_dict() -> Dictionary:
	var list: Array = []
	for rec: Dictionary in list_claims():
		list.append([int(rec["kind"]), int(rec["key"]), int(rec["owner"]), int(rec["token"]), int(rec["expires"])])
	return {
		"next_token": _next_token,
		"claims": list,
		"claims_total": claims_total,
		"releases_total": releases_total,
		"rejected": rejected_claims_total,
		"stale": stale_releases_total,
	}


func restore(data: Dictionary) -> void:
	_by_kind.clear()
	_by_owner.clear()
	_live_count = 0
	_expiring_non_job = 0
	_next_token = int(data["next_token"])
	claims_total = int(data["claims_total"])
	releases_total = int(data["releases_total"])
	rejected_claims_total = int(data["rejected"])
	stale_releases_total = int(data["stale"])
	for e: Array in data["claims"]:
		var kind: int = int(e[0])
		var key: int = int(e[1])
		var owner: int = int(e[2])
		_bucket(kind)[key] = {"owner": owner, "token": int(e[3]), "expires": int(e[4]), "claimed_tick": 0}
		var owned: Dictionary = _by_owner.get(owner, {})
		owned[_pack(kind, key)] = true
		_by_owner[owner] = owned
		_live_count += 1
		if kind != KIND_JOB and int(e[4]) != NO_EXPIRY:
			_expiring_non_job += 1


func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, _next_token)
	for rec: Dictionary in list_claims():
		h = ColonySim.fnv_int(h, int(rec["kind"]))
		h = ColonySim.fnv_int(h, int(rec["key"]))
		h = ColonySim.fnv_int(h, int(rec["owner"]))
		h = ColonySim.fnv_int(h, int(rec["token"]))
		h = ColonySim.fnv_int(h, int(rec["expires"]))
	return h


func _bucket(kind: int) -> Dictionary:
	if not _by_kind.has(kind):
		_by_kind[kind] = {}
	return _by_kind[kind]


func _remove(kind: int, key: int, held: Dictionary) -> void:
	var bucket: Dictionary = _bucket(kind)
	bucket.erase(key)
	var owner: int = int(held["owner"])
	if _by_owner.has(owner):
		var owned: Dictionary = _by_owner[owner]
		owned.erase(_pack(kind, key))
		if owned.is_empty():
			_by_owner.erase(owner)
	if kind != KIND_JOB and int(held["expires"]) != NO_EXPIRY:
		_expiring_non_job = maxi(_expiring_non_job - 1, 0)
	_live_count -= 1
	releases_total += 1


static func _pack(kind: int, key: int) -> int:
	return (kind << 32) | (key & 0xFFFFFFFF)
