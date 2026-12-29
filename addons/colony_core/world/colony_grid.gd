class_name ColonyGrid
extends RefCounted
## Integer tile grid for the colony simulation.
##
## Stores three independent layers per tile:
## - passability (can an agent stand on / walk through the tile),
## - a 32-bit tag bitmask (game-defined meaning: floor type, zone, hazard, ...),
## - occupancy (id of the agent or structure standing on the tile, or NO_OCCUPANT).
##
## Occupancy is informational in M1: pathing only consults passability, so agents
## may walk through each other. Pro logistics can layer blocking rules on top.
##
## All storage is flat Packed arrays indexed by y * width + x, which keeps
## iteration order, hashing and (later) save/load trivially deterministic.

const NO_OCCUPANT: int = -1

var width: int = 0
var height: int = 0

var _passable: PackedByteArray = PackedByteArray()
var _tags: PackedInt32Array = PackedInt32Array()
var _occupants: PackedInt32Array = PackedInt32Array()
## Number of impassable tiles; lets callers cheaply detect "nothing blocked".
var blocked_count: int = 0
## Incremented whenever passability changes or the grid is resized.
var topology_version: int = 0
## Optional hook: func(pos: Vector2i) -> void, called when passability or tags change.
var on_tile_changed: Callable = Callable()


func _init(p_width: int = 1, p_height: int = 1) -> void:
	resize(p_width, p_height)


## Resets the grid to the given size. Every tile becomes passable, untagged and unoccupied.
func resize(p_width: int, p_height: int) -> void:
	assert(p_width > 0 and p_height > 0, "ColonyGrid size must be positive")
	width = maxi(p_width, 1)
	height = maxi(p_height, 1)
	var n: int = width * height
	_passable.resize(n)
	_passable.fill(1)
	_tags.resize(n)
	_tags.fill(0)
	_occupants.resize(n)
	_occupants.fill(NO_OCCUPANT)
	blocked_count = 0
	topology_version += 1


func in_bounds(x: int, y: int) -> bool:
	return x >= 0 and y >= 0 and x < width and y < height


func in_bounds_v(p: Vector2i) -> bool:
	return in_bounds(p.x, p.y)


func index_of(x: int, y: int) -> int:
	return y * width + x


func is_passable(x: int, y: int) -> bool:
	if not in_bounds(x, y):
		return false
	return _passable[y * width + x] != 0


func is_passable_v(p: Vector2i) -> bool:
	return is_passable(p.x, p.y)


## Sets passability. Out-of-bounds writes are ignored and return false.
func set_passable(x: int, y: int, passable: bool) -> bool:
	if not in_bounds(x, y):
		return false
	var i: int = y * width + x
	var was: bool = _passable[i] != 0
	if was != passable:
		_passable[i] = 1 if passable else 0
		blocked_count += -1 if passable else 1
		topology_version += 1
		if on_tile_changed.is_valid():
			on_tile_changed.call(Vector2i(x, y))
	return true


func get_tags(x: int, y: int) -> int:
	if not in_bounds(x, y):
		return 0
	return _tags[y * width + x]


func set_tags(x: int, y: int, tags: int) -> bool:
	if not in_bounds(x, y):
		return false
	if _tags[y * width + x] != tags:
		_tags[y * width + x] = tags
		if on_tile_changed.is_valid():
			on_tile_changed.call(Vector2i(x, y))
	return true


func add_tags(x: int, y: int, mask: int) -> bool:
	if not in_bounds(x, y):
		return false
	var nv: int = _tags[y * width + x] | mask
	if nv != _tags[y * width + x]:
		_tags[y * width + x] = nv
		if on_tile_changed.is_valid():
			on_tile_changed.call(Vector2i(x, y))
	return true


func remove_tags(x: int, y: int, mask: int) -> bool:
	if not in_bounds(x, y):
		return false
	var nv: int = _tags[y * width + x] & ~mask
	if nv != _tags[y * width + x]:
		_tags[y * width + x] = nv
		if on_tile_changed.is_valid():
			on_tile_changed.call(Vector2i(x, y))
	return true


func has_any_tag(x: int, y: int, mask: int) -> bool:
	return (get_tags(x, y) & mask) != 0


func has_all_tags(x: int, y: int, mask: int) -> bool:
	return mask != 0 and (get_tags(x, y) & mask) == mask


func get_occupant(x: int, y: int) -> int:
	if not in_bounds(x, y):
		return NO_OCCUPANT
	return _occupants[y * width + x]


func set_occupant(x: int, y: int, occupant_id: int) -> bool:
	if not in_bounds(x, y):
		return false
	_occupants[y * width + x] = occupant_id
	return true


func clear_occupant(x: int, y: int) -> bool:
	return set_occupant(x, y, NO_OCCUPANT)


## 4-connected neighbours in fixed order: north, east, south, west. Out-of-bounds tiles are omitted.
func neighbors4(p: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var candidates: Array[Vector2i] = [
		Vector2i(p.x, p.y - 1), Vector2i(p.x + 1, p.y), Vector2i(p.x, p.y + 1), Vector2i(p.x - 1, p.y)
	]
	for c: Vector2i in candidates:
		if in_bounds_v(c):
			out.append(c)
	return out


static func manhattan(a: Vector2i, b: Vector2i) -> int:
	return absi(a.x - b.x) + absi(a.y - b.y)


## Serialises the three layers. Byte layers are base64 so JSON stays compact.
func to_dict() -> Dictionary:
	var pass_bytes := PackedByteArray(_passable)
	var tag_bytes: PackedByteArray = _tags.to_byte_array()
	var occ_bytes: PackedByteArray = _occupants.to_byte_array()
	return {
		"width": width,
		"height": height,
		"passable": Marshalls.raw_to_base64(pass_bytes),
		"tags": Marshalls.raw_to_base64(tag_bytes),
		"occupants": Marshalls.raw_to_base64(occ_bytes),
	}


## Restores layers from to_dict(). Returns false if the data is malformed.
func restore(data: Dictionary) -> bool:
	var w: int = int(data.get("width", 0))
	var h: int = int(data.get("height", 0))
	if w <= 0 or h <= 0:
		return false
	var p: PackedByteArray = Marshalls.base64_to_raw(String(data.get("passable", "")))
	var t: PackedByteArray = Marshalls.base64_to_raw(String(data.get("tags", "")))
	var o: PackedByteArray = Marshalls.base64_to_raw(String(data.get("occupants", "")))
	if p.size() != w * h or t.size() != w * h * 4 or o.size() != w * h * 4:
		return false
	width = w
	height = h
	_passable = p
	_tags = t.to_int32_array()
	_occupants = o.to_int32_array()
	blocked_count = 0
	for i: int in range(w * h):
		if _passable[i] == 0:
			blocked_count += 1
	topology_version += 1
	return true


## Feeds the grid layers into a running FNV-1a 64-bit hash (see ColonySim.fnv1a_64).
func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, width)
	h = ColonySim.fnv_int(h, height)
	for i: int in range(width * height):
		h = ColonySim.fnv_byte(h, _passable[i])
		h = ColonySim.fnv_int(h, _tags[i])
		h = ColonySim.fnv_int(h, _occupants[i])
	return h
