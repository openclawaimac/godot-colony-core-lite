class_name ColonyItemStore
extends RefCounted
## Item stacks on the grid or carried by agents. Plain data, deterministic ids.
##
## A stack is one item type with a count, located either on a tile or in an
## agent's hands (carried_by >= 0). Ground stacks of the same type on the same
## tile are merged by the logistics manager.

const NOT_CARRIED: int = -1

## stack id -> Dictionary {id, item, count, pos: Vector2i, carried_by}
var _stacks: Dictionary = {}
## tile index -> Dictionary[int stack id -> true]
var _by_tile: Dictionary = {}
var _next_id: int = 1
var _sorted_ids: Array[int] = []
var _ids_dirty: bool = true
var _totals_by_item: Dictionary = {}
var width: int = 1


func _init(p_width: int = 1) -> void:
	width = maxi(p_width, 1)


func tile_index(p: Vector2i) -> int:
	return p.y * width + p.x


## Creates a ground stack and returns its id.
func add_stack(item: String, count: int, pos: Vector2i) -> int:
	var id: int = _next_id
	_next_id += 1
	_stacks[id] = {"id": id, "item": item, "count": count, "pos": pos, "carried_by": NOT_CARRIED}
	_totals_by_item[item] = int(_totals_by_item.get(item, 0)) + count
	_index_add(id, pos)
	_ids_dirty = true
	return id


func has_stack(id: int) -> bool:
	return _stacks.has(id)


func get_stack(id: int) -> Dictionary:
	return _stacks.get(id, {})


func remove_stack(id: int) -> bool:
	if not _stacks.has(id):
		return false
	var s: Dictionary = _stacks[id]
	if int(s["carried_by"]) == NOT_CARRIED:
		_index_remove(id, s["pos"])
	var it: String = String(s["item"])
	var rem: int = int(_totals_by_item.get(it, 0)) - int(s["count"])
	if rem <= 0:
		_totals_by_item.erase(it)
	else:
		_totals_by_item[it] = rem
	_stacks.erase(id)
	_ids_dirty = true
	return true


func stack_ids() -> Array[int]:
	if _ids_dirty:
		_sorted_ids.clear()
		for k: int in _stacks:
			_sorted_ids.append(k)
		_sorted_ids.sort()
		_ids_dirty = false
	return _sorted_ids


func stack_count() -> int:
	return _stacks.size()


## Ground stack ids on a tile, ascending.
func stacks_at(pos: Vector2i) -> Array[int]:
	var out: Array[int] = []
	var idx: int = tile_index(pos)
	if _by_tile.has(idx):
		for k: int in _by_tile[idx]:
			out.append(k)
		out.sort()
	return out


## Ground stack of item type on tile, or 0.
func ground_stack_of(pos: Vector2i, item: String) -> int:
	for id: int in stacks_at(pos):
		if String((_stacks[id] as Dictionary)["item"]) == item:
			return id
	return 0


func is_carried(id: int) -> bool:
	return _stacks.has(id) and int((_stacks[id] as Dictionary)["carried_by"]) != NOT_CARRIED


func set_count(id: int, count: int) -> void:
	var s: Dictionary = _stacks[id]
	var delta: int = count - int(s["count"])
	s["count"] = count
	var it: String = String(s["item"])
	var nv: int = int(_totals_by_item.get(it, 0)) + delta
	if nv <= 0:
		_totals_by_item.erase(it)
	else:
		_totals_by_item[it] = nv


## Moves a ground stack to another tile.
func move_stack(id: int, pos: Vector2i) -> void:
	var s: Dictionary = _stacks[id]
	if int(s["carried_by"]) == NOT_CARRIED:
		_index_remove(id, s["pos"])
	s["pos"] = pos
	s["carried_by"] = NOT_CARRIED
	_index_add(id, pos)


## Marks a ground stack as carried by an agent.
func pick_up(id: int, agent_id: int, agent_pos: Vector2i) -> void:
	var s: Dictionary = _stacks[id]
	if int(s["carried_by"]) == NOT_CARRIED:
		_index_remove(id, s["pos"])
	s["carried_by"] = agent_id
	s["pos"] = agent_pos


## Places a carried stack on the ground at pos.
func drop(id: int, pos: Vector2i) -> void:
	var s: Dictionary = _stacks[id]
	s["carried_by"] = NOT_CARRIED
	s["pos"] = pos
	_index_add(id, pos)


func set_carried_pos(id: int, pos: Vector2i) -> void:
	var s: Dictionary = _stacks[id]
	if int(s["carried_by"]) != NOT_CARRIED:
		s["pos"] = pos


## Total units of an item type anywhere (ground + carried).
func total_of(item: String) -> int:
	return int(_totals_by_item.get(item, 0))


func item_totals() -> Dictionary:
	return _totals_by_item.duplicate()


func next_id() -> int:
	return _next_id


func to_array() -> Array:
	var out: Array = []
	for id: int in stack_ids():
		var s: Dictionary = _stacks[id]
		var p: Vector2i = s["pos"]
		out.append([id, String(s["item"]), int(s["count"]), p.x, p.y, int(s["carried_by"])])
	return out


func restore(stacks: Array, next: int) -> void:
	_stacks.clear()
	_by_tile.clear()
	_totals_by_item.clear()
	for e: Array in stacks:
		var id: int = int(e[0])
		var pos := Vector2i(int(e[3]), int(e[4]))
		_stacks[id] = {"id": id, "item": String(e[1]), "count": int(e[2]), "pos": pos, "carried_by": int(e[5])}
		if int(e[5]) == NOT_CARRIED:
			_index_add(id, pos)
	_next_id = next


func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, _next_id)
	for id: int in stack_ids():
		var s: Dictionary = _stacks[id]
		var p: Vector2i = s["pos"]
		h = ColonySim.fnv_int(h, id)
		h = ColonySim.fnv_string(h, String(s["item"]))
		h = ColonySim.fnv_int(h, int(s["count"]))
		h = ColonySim.fnv_int(h, p.x)
		h = ColonySim.fnv_int(h, p.y)
		h = ColonySim.fnv_int(h, int(s["carried_by"]))
	return h


func _index_add(id: int, pos: Vector2i) -> void:
	var idx: int = tile_index(pos)
	if not _by_tile.has(idx):
		_by_tile[idx] = {}
	(_by_tile[idx] as Dictionary)[id] = true


func _index_remove(id: int, pos: Vector2i) -> void:
	var idx: int = tile_index(pos)
	if _by_tile.has(idx):
		(_by_tile[idx] as Dictionary).erase(id)
		if (_by_tile[idx] as Dictionary).is_empty():
			_by_tile.erase(idx)
