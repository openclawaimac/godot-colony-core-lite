class_name ColonyGridPath
extends RefCounted
## Deterministic grid A* over ColonyGrid.
##
## Supports 4-way (default) and 8-way movement. Costs are integers: orthogonal
## steps cost 10, diagonal steps cost 14 (fixed-point approximation of sqrt(2)).
## Diagonal steps never cut corners: both adjacent orthogonal tiles must be passable.
##
## Uses stamp-indexed reusable scratch buffers so pathfinding on 256x256 grids
## performs zero per-call array fills or allocations while remaining bit-for-bit
## deterministic.

const COST_ORTHOGONAL: int = 10
const COST_DIAGONAL: int = 14

const STATUS_FOUND: int = 0
const STATUS_UNREACHABLE: int = 1
const STATUS_INVALID: int = 2

## Search stats from the last call (expanded nodes), for benchmarks and overlays.
var last_expanded: int = 0

var _buf_size: int = 0
var _astar: AStarGrid2D = null
var _astar_w: int = 0
var _astar_h: int = 0
var _astar_ver: int = -1
var _astar_diag: bool = false
var _g_score: PackedInt32Array = PackedInt32Array()
var _came_from: PackedInt32Array = PackedInt32Array()
var _g_stamp: PackedInt32Array = PackedInt32Array()
var _closed_stamp: PackedInt32Array = PackedInt32Array()
var _stamp: int = 0

var _heap_f: Array[int] = []
var _heap_h: Array[int] = []
var _heap_seq: Array[int] = []
var _heap_node: Array[int] = []


func _ensure_buffers(n: int) -> void:
	if _buf_size != n:
		_buf_size = n
		_g_score.resize(n)
		_came_from.resize(n)
		_g_stamp.resize(n)
		_g_stamp.fill(0)
		_closed_stamp.resize(n)
		_closed_stamp.fill(0)
		_stamp = 0
	_stamp += 1
	if _stamp >= 0x7FFFFFF0:
		_g_stamp.fill(0)
		_closed_stamp.fill(0)
		_stamp = 1


func _sync_astar(grid: ColonyGrid, allow_diagonal: bool) -> void:
	var w: int = grid.width
	var h: int = grid.height
	if _astar == null or _astar_w != w or _astar_h != h:
		_astar = AStarGrid2D.new()
		_astar.region = Rect2i(0, 0, w, h)
		_astar.cell_size = Vector2(1.0, 1.0)
		_astar.jumping_enabled = false
		_astar_w = w
		_astar_h = h
		_astar_ver = -1
		_astar_diag = not allow_diagonal
		_astar.update()
	if _astar_diag != allow_diagonal:
		_astar_diag = allow_diagonal
		_astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES if allow_diagonal else AStarGrid2D.DIAGONAL_MODE_NEVER
		_astar.default_compute_heuristic = AStarGrid2D.HEURISTIC_OCTILE if allow_diagonal else AStarGrid2D.HEURISTIC_MANHATTAN
		_astar.default_estimate_heuristic = AStarGrid2D.HEURISTIC_OCTILE if allow_diagonal else AStarGrid2D.HEURISTIC_MANHATTAN
		_astar.update()
	if _astar_ver != grid.topology_version:
		_astar_ver = grid.topology_version
		for y: int in range(h):
			for x: int in range(w):
				var p := Vector2i(x, y)
				_astar.set_point_solid(p, not grid.is_passable(x, y))


## Returns {status: int, path: Array[Vector2i], cost: int}.
func find_path(grid: ColonyGrid, start: Vector2i, goal: Vector2i, allow_diagonal: bool = false, max_expanded: int = 0) -> Dictionary:
	last_expanded = 0
	var empty: Array[Vector2i] = []
	if not grid.is_passable_v(start) or not grid.is_passable_v(goal):
		return {"status": STATUS_INVALID, "path": empty, "cost": -1}
	if start == goal:
		return {"status": STATUS_FOUND, "path": empty, "cost": 0}
	if max_expanded == 0:
		_sync_astar(grid, allow_diagonal)
		var id_path: Array[Vector2i] = _astar.get_id_path(start, goal)
		if id_path.is_empty():
			return {"status": STATUS_UNREACHABLE, "path": empty, "cost": -1}
		var rn: int = id_path.size()
		var out: Array[Vector2i] = []
		out.resize(rn - 1)
		var total_cost: int = 0
		var prev: Vector2i = start
		for i: int in range(1, rn):
			var cur: Vector2i = id_path[i]
			out[i - 1] = cur
			total_cost += COST_DIAGONAL if (cur.x != prev.x and cur.y != prev.y) else COST_ORTHOGONAL
			prev = cur
		last_expanded = rn
		return {"status": STATUS_FOUND, "path": out, "cost": total_cost}

	var w: int = grid.width
	var n: int = w * grid.height
	_ensure_buffers(n)
	var st: int = _stamp
	var start_i: int = start.y * w + start.x
	var goal_i: int = goal.y * w + goal.x

	_heap_f.clear()
	_heap_h.clear()
	_heap_seq.clear()
	_heap_node.clear()
	var seq: int = 0

	_g_score[start_i] = 0
	_g_stamp[start_i] = st
	_came_from[start_i] = -1
	var h0: int = _heuristic(start, goal, allow_diagonal)
	_heap_push(_heap_f, _heap_h, _heap_seq, _heap_node, h0, h0, seq, start_i)
	seq += 1

	var dirs: Array[Vector2i] = [Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0)]
	if allow_diagonal:
		dirs.append_array([Vector2i(1, -1), Vector2i(1, 1), Vector2i(-1, 1), Vector2i(-1, -1)])

	while not _heap_node.is_empty():
		var current: int = _heap_pop(_heap_f, _heap_h, _heap_seq, _heap_node)
		if _closed_stamp[current] == st:
			continue
		_closed_stamp[current] = st
		last_expanded += 1
		if current == goal_i:
			return {"status": STATUS_FOUND, "path": _rebuild(_came_from, start_i, goal_i, w), "cost": _g_score[current]}
		if max_expanded > 0 and last_expanded >= max_expanded:
			break
		var cx: int = current % w
		var cy: int = current / w
		var base_g: int = _g_score[current]
		for d: Vector2i in dirs:
			var nx: int = cx + d.x
			var ny: int = cy + d.y
			if not grid.is_passable(nx, ny):
				continue
			var diagonal: bool = d.x != 0 and d.y != 0
			if diagonal and (not grid.is_passable(cx + d.x, cy) or not grid.is_passable(cx, cy + d.y)):
				continue
			var ni: int = ny * w + nx
			if _closed_stamp[ni] == st:
				continue
			var tentative: int = base_g + (COST_DIAGONAL if diagonal else COST_ORTHOGONAL)
			if _g_stamp[ni] != st or tentative < _g_score[ni]:
				_g_stamp[ni] = st
				_g_score[ni] = tentative
				_came_from[ni] = current
				var hv: int = _heuristic(Vector2i(nx, ny), goal, allow_diagonal)
				_heap_push(_heap_f, _heap_h, _heap_seq, _heap_node, tentative + hv, hv, seq, ni)
				seq += 1

	return {"status": STATUS_UNREACHABLE, "path": empty, "cost": -1}


func is_reachable(grid: ColonyGrid, start: Vector2i, goal: Vector2i, allow_diagonal: bool = false) -> bool:
	return int(find_path(grid, start, goal, allow_diagonal)["status"]) == STATUS_FOUND


static func _heuristic(a: Vector2i, b: Vector2i, diagonal: bool) -> int:
	var dx: int = absi(a.x - b.x)
	var dy: int = absi(a.y - b.y)
	if not diagonal:
		return COST_ORTHOGONAL * (dx + dy)
	return COST_ORTHOGONAL * (dx + dy) + (COST_DIAGONAL - 2 * COST_ORTHOGONAL) * mini(dx, dy)


static func _rebuild(came_from: PackedInt32Array, start_i: int, goal_i: int, w: int) -> Array[Vector2i]:
	var rev: Array[Vector2i] = []
	var cur: int = goal_i
	while cur != start_i and cur != -1:
		rev.append(Vector2i(cur % w, cur / w))
		cur = came_from[cur]
	rev.reverse()
	return rev


static func _before(f1: int, h1: int, s1: int, f2: int, h2: int, s2: int) -> bool:
	if f1 != f2:
		return f1 < f2
	if h1 != h2:
		return h1 < h2
	return s1 < s2


static func _heap_push(hf: Array[int], hh: Array[int], hs: Array[int], hn: Array[int], f: int, h: int, s: int, node: int) -> void:
	hf.append(f)
	hh.append(h)
	hs.append(s)
	hn.append(node)
	var i: int = hn.size() - 1
	while i > 0:
		var p: int = (i - 1) >> 1
		if _before(hf[i], hh[i], hs[i], hf[p], hh[p], hs[p]):
			_heap_swap(hf, hh, hs, hn, i, p)
			i = p
		else:
			break


static func _heap_pop(hf: Array[int], hh: Array[int], hs: Array[int], hn: Array[int]) -> int:
	var top: int = hn[0]
	var lf: int = hf.pop_back()
	var lh: int = hh.pop_back()
	var ls: int = hs.pop_back()
	var ln: int = hn.pop_back()
	if not hn.is_empty():
		hf[0] = lf
		hh[0] = lh
		hs[0] = ls
		hn[0] = ln
		var i: int = 0
		var n: int = hn.size()
		while true:
			var l: int = 2 * i + 1
			var r: int = l + 1
			var best: int = i
			if l < n and _before(hf[l], hh[l], hs[l], hf[best], hh[best], hs[best]):
				best = l
			if r < n and _before(hf[r], hh[r], hs[r], hf[best], hh[best], hs[best]):
				best = r
			if best == i:
				break
			_heap_swap(hf, hh, hs, hn, i, best)
			i = best
	return top


static func _heap_swap(hf: Array[int], hh: Array[int], hs: Array[int], hn: Array[int], i: int, j: int) -> void:
	var tf: int = hf[i]
	hf[i] = hf[j]
	hf[j] = tf
	var th: int = hh[i]
	hh[i] = hh[j]
	hh[j] = th
	var ts: int = hs[i]
	hs[i] = hs[j]
	hs[j] = ts
	var tn: int = hn[i]
	hn[i] = hn[j]
	hn[j] = tn
