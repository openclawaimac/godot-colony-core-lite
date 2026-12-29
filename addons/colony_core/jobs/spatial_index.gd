class_name ColonySpatialIndex
extends RefCounted
## Uniform-grid spatial index for open jobs, bucketed by work type and chunk.
##
## Allows ColonyJobBoard.find_best_job() to expand concentric chunk rings around
## an agent instead of scanning thousands of open jobs on large maps, while
## preserving exact deterministic ranking and tie-breaking.

const DEFAULT_CHUNK_SIZE: int = 16

var chunk_size: int = DEFAULT_CHUNK_SIZE

## work_type -> Dictionary[int packed_chunk -> Dictionary[int job_id -> true]]
var _buckets: Dictionary = {}
## job_id -> Array [work_type: String, packed_chunk: int]
var _loc: Dictionary = {}
## work_type -> int count of indexed jobs
var _counts: Dictionary = {}


func _init(p_chunk_size: int = DEFAULT_CHUNK_SIZE) -> void:
	chunk_size = maxi(p_chunk_size, 1)


func clear() -> void:
	_buckets.clear()
	_loc.clear()
	_counts.clear()


func insert(job_id: int, work_type: String, pos: Vector2i) -> void:
	if _loc.has(job_id):
		remove(job_id)
	var cx: int = floori(float(pos.x) / float(chunk_size))
	var cy: int = floori(float(pos.y) / float(chunk_size))
	var ck: int = _pack(cx, cy)
	if not _buckets.has(work_type):
		_buckets[work_type] = {}
	var wt_map: Dictionary = _buckets[work_type]
	if not wt_map.has(ck):
		wt_map[ck] = {}
	(wt_map[ck] as Dictionary)[job_id] = true
	_loc[job_id] = [work_type, ck]
	_counts[work_type] = int(_counts.get(work_type, 0)) + 1


func remove(job_id: int) -> void:
	if not _loc.has(job_id):
		return
	var info: Array = _loc[job_id]
	var wt: String = String(info[0])
	var ck: int = int(info[1])
	_loc.erase(job_id)
	if _buckets.has(wt):
		var wt_map: Dictionary = _buckets[wt]
		if wt_map.has(ck):
			var cell: Dictionary = wt_map[ck]
			cell.erase(job_id)
			if cell.is_empty():
				wt_map.erase(ck)
	_counts[wt] = maxi(int(_counts.get(wt, 0)) - 1, 0)


func count_for(work_type: String) -> int:
	return int(_counts.get(work_type, 0))


func total_count() -> int:
	return _loc.size()


## Returns job ids in the chunk ring at Chebyshev radius r around (cx, cy).
func collect_ring(work_type: String, cx: int, cy: int, r: int, out: Array[int]) -> void:
	if not _buckets.has(work_type):
		return
	var wt_map: Dictionary = _buckets[work_type]
	if r == 0:
		var ck0: int = _pack(cx, cy)
		if wt_map.has(ck0):
			for id: int in wt_map[ck0]:
				out.append(id)
		return
	for dx: int in range(-r, r + 1):
		var ck_top: int = _pack(cx + dx, cy - r)
		if wt_map.has(ck_top):
			for id: int in wt_map[ck_top]:
				out.append(id)
		var ck_bot: int = _pack(cx + dx, cy + r)
		if wt_map.has(ck_bot):
			for id: int in wt_map[ck_bot]:
				out.append(id)
	for dy: int in range(-r + 1, r):
		var ck_l: int = _pack(cx - r, cy + dy)
		if wt_map.has(ck_l):
			for id: int in wt_map[ck_l]:
				out.append(id)
		var ck_r: int = _pack(cx + r, cy + dy)
		if wt_map.has(ck_r):
			for id: int in wt_map[ck_r]:
				out.append(id)


func chunk_of(pos: Vector2i) -> Vector2i:
	return Vector2i(floori(float(pos.x) / float(chunk_size)), floori(float(pos.y) / float(chunk_size)))


static func _pack(cx: int, cy: int) -> int:
	return ((cx + 32768) << 16) | ((cy + 32768) & 0xFFFF)
