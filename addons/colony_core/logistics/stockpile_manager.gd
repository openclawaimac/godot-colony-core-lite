class_name ColonyStockpileManager
extends RefCounted
## Stockpile zones: sets of tiles that accept item stacks, with per-zone filters.
##
## Filter model:
## - allow_all = true (default): every item is accepted unless it is denied.
## - allow_all = false: only items in the allow list are accepted, minus denied.
## A deny entry always wins over an allow entry.
##
## Zone priority: higher priority zones are filled first. Lite uses the default
## priority for every zone; Pro exposes per-zone priorities through the same API.
##
## Each stockpile cell holds at most one item type (stacks of that type up to the
## item's stack limit).

const NO_ZONE: int = 0

## zone id -> Dictionary {id, priority, allow_all, allowed: Dictionary, denied: Dictionary, cells: Dictionary[int tile -> true]}
var _zones: Dictionary = {}
## tile index -> zone id
var _cell_zone: Dictionary = {}
var _next_id: int = 1
var width: int = 1


func _init(p_width: int = 1) -> void:
	width = maxi(p_width, 1)


func tile_index(p: Vector2i) -> int:
	return p.y * width + p.x


func tile_of(idx: int) -> Vector2i:
	return Vector2i(idx % width, idx / width)


func create_zone(priority: int = 0) -> int:
	var id: int = _next_id
	_next_id += 1
	_zones[id] = {"id": id, "priority": priority, "allow_all": true, "allowed": {}, "denied": {}, "cells": {}}
	return id


func remove_zone(zone_id: int) -> bool:
	if not _zones.has(zone_id):
		return false
	for idx: int in (_zones[zone_id] as Dictionary)["cells"]:
		_cell_zone.erase(idx)
	_zones.erase(zone_id)
	return true


func has_zone(zone_id: int) -> bool:
	return _zones.has(zone_id)


func zone_count() -> int:
	return _zones.size()


func zone_ids() -> Array[int]:
	var ids: Array[int] = []
	for k: int in _zones:
		ids.append(k)
	ids.sort()
	return ids


## Zone ids ordered by priority descending, then id ascending.
func zone_ids_by_priority() -> Array[int]:
	var ids: Array[int] = zone_ids()
	var zones: Dictionary = _zones
	ids.sort_custom(func(a: int, b: int) -> bool:
		var pa: int = int((zones[a] as Dictionary)["priority"])
		var pb: int = int((zones[b] as Dictionary)["priority"])
		if pa != pb:
			return pa > pb
		return a < b)
	return ids


func set_zone_priority(zone_id: int, priority: int) -> bool:
	if not _zones.has(zone_id):
		return false
	(_zones[zone_id] as Dictionary)["priority"] = priority
	return true


func get_zone_priority(zone_id: int) -> int:
	if not _zones.has(zone_id):
		return 0
	return int((_zones[zone_id] as Dictionary)["priority"])


## Adds a cell. A tile can belong to only one zone. Returns false otherwise.
func add_cell(zone_id: int, pos: Vector2i) -> bool:
	if not _zones.has(zone_id):
		return false
	var idx: int = tile_index(pos)
	if _cell_zone.has(idx):
		return int(_cell_zone[idx]) == zone_id
	_cell_zone[idx] = zone_id
	((_zones[zone_id] as Dictionary)["cells"] as Dictionary)[idx] = true
	return true


func remove_cell(pos: Vector2i) -> bool:
	var idx: int = tile_index(pos)
	if not _cell_zone.has(idx):
		return false
	var z: int = int(_cell_zone[idx])
	_cell_zone.erase(idx)
	((_zones[z] as Dictionary)["cells"] as Dictionary).erase(idx)
	return true


func zone_at(pos: Vector2i) -> int:
	return int(_cell_zone.get(tile_index(pos), NO_ZONE))


func zone_cells(zone_id: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if not _zones.has(zone_id):
		return out
	var idx: Array = ((_zones[zone_id] as Dictionary)["cells"] as Dictionary).keys()
	idx.sort()
	for i: int in idx:
		out.append(tile_of(i))
	return out


func cell_count(zone_id: int) -> int:
	if not _zones.has(zone_id):
		return 0
	return ((_zones[zone_id] as Dictionary)["cells"] as Dictionary).size()


## Sets whether the zone starts from "accept everything" (true) or "accept nothing" (false).
func set_allow_all(zone_id: int, allow_all: bool) -> bool:
	if not _zones.has(zone_id):
		return false
	(_zones[zone_id] as Dictionary)["allow_all"] = allow_all
	return true


func set_allowed(zone_id: int, item: String, allowed: bool) -> bool:
	if not _zones.has(zone_id):
		return false
	var z: Dictionary = _zones[zone_id]
	if allowed:
		(z["allowed"] as Dictionary)[item] = true
	else:
		(z["allowed"] as Dictionary).erase(item)
	return true


func set_denied(zone_id: int, item: String, denied: bool) -> bool:
	if not _zones.has(zone_id):
		return false
	var z: Dictionary = _zones[zone_id]
	if denied:
		(z["denied"] as Dictionary)[item] = true
	else:
		(z["denied"] as Dictionary).erase(item)
	return true


func accepts(zone_id: int, item: String) -> bool:
	if not _zones.has(zone_id):
		return false
	var z: Dictionary = _zones[zone_id]
	if (z["denied"] as Dictionary).has(item):
		return false
	if bool(z["allow_all"]):
		return true
	return (z["allowed"] as Dictionary).has(item)


## True if the tile is a stockpile cell whose zone accepts the item.
func tile_accepts(pos: Vector2i, item: String) -> bool:
	var z: int = zone_at(pos)
	return z != NO_ZONE and accepts(z, item)


func to_dict() -> Dictionary:
	var zones: Array = []
	for id: int in zone_ids():
		var z: Dictionary = _zones[id]
		var cells: Array = (z["cells"] as Dictionary).keys()
		cells.sort()
		var allowed: Array = (z["allowed"] as Dictionary).keys()
		allowed.sort()
		var denied: Array = (z["denied"] as Dictionary).keys()
		denied.sort()
		zones.append([id, int(z["priority"]), bool(z["allow_all"]), allowed, denied, cells])
	return {"next": _next_id, "zones": zones}


func restore(data: Dictionary) -> void:
	_zones.clear()
	_cell_zone.clear()
	_next_id = int(data.get("next", 1))
	for e: Array in data.get("zones", []):
		var id: int = int(e[0])
		var z: Dictionary = {"id": id, "priority": int(e[1]), "allow_all": bool(e[2]), "allowed": {}, "denied": {}, "cells": {}}
		for a: Variant in e[3]:
			(z["allowed"] as Dictionary)[String(a)] = true
		for d: Variant in e[4]:
			(z["denied"] as Dictionary)[String(d)] = true
		for c: Variant in e[5]:
			(z["cells"] as Dictionary)[int(c)] = true
			_cell_zone[int(c)] = id
		_zones[id] = z


func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, _next_id)
	for id: int in zone_ids():
		var z: Dictionary = _zones[id]
		h = ColonySim.fnv_int(h, id)
		h = ColonySim.fnv_int(h, int(z["priority"]))
		h = ColonySim.fnv_int(h, 1 if bool(z["allow_all"]) else 0)
		for key: String in ["allowed", "denied"]:
			var names: Array = (z[key] as Dictionary).keys()
			names.sort()
			h = ColonySim.fnv_int(h, names.size())
			for n: String in names:
				h = ColonySim.fnv_string(h, n)
		var cells: Array = (z["cells"] as Dictionary).keys()
		cells.sort()
		h = ColonySim.fnv_int(h, cells.size())
		for c: int in cells:
			h = ColonySim.fnv_int(h, c)
	return h
