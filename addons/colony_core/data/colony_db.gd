class_name ColonyDB
extends RefCounted
## Data-driven definitions for Colony Core: items, work types and job types.
##
## Definitions are plain Dictionaries loaded from JSON text, a JSON file or code.
## validate() returns a list of human-readable errors (empty when valid).
##
## JSON shape:
## {
##   "items": [{"id": "wood", "stack_limit": 75}],
##   "work_types": [{"id": "haul"}],
##   "job_types": [{"id": "haul_item", "work_type": "haul"}]
## }

const DEFAULT_STACK_LIMIT: int = 75

## item id -> {id, stack_limit}
var items: Dictionary = {}
## work type id -> {id}
var work_types: Dictionary = {}
## job type id -> {id, work_type}
var job_types: Dictionary = {}

var _load_errors: Array[String] = []


## Replaces all definitions with the contents of a Dictionary. Returns validate().
func load_dict(data: Dictionary) -> Array[String]:
	items.clear()
	work_types.clear()
	job_types.clear()
	_load_errors.clear()
	_load_list(data, "items", items)
	_load_list(data, "work_types", work_types)
	_load_list(data, "job_types", job_types)
	return validate()


func load_json(text: String) -> Array[String]:
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		_load_errors = ["definitions: root must be a JSON object"]
		return _load_errors.duplicate()
	return load_dict(json.data)


func load_json_file(path: String) -> Array[String]:
	if not FileAccess.file_exists(path):
		return ["definitions: file not found: %s" % path]
	return load_json(FileAccess.get_file_as_string(path))


func define_item(id: String, stack_limit: int = DEFAULT_STACK_LIMIT) -> void:
	items[id] = {"id": id, "stack_limit": stack_limit}


func define_work_type(id: String) -> void:
	work_types[id] = {"id": id}


func define_job_type(id: String, work_type: String) -> void:
	job_types[id] = {"id": id, "work_type": work_type}


func has_item(id: String) -> bool:
	return items.has(id)


func stack_limit(id: String) -> int:
	if not items.has(id):
		return DEFAULT_STACK_LIMIT
	return int((items[id] as Dictionary)["stack_limit"])


func item_ids() -> Array[String]:
	var ids: Array[String] = []
	for k: String in items:
		ids.append(k)
	ids.sort()
	return ids


## Returns all definition errors, sorted for stable output.
func validate() -> Array[String]:
	var errors: Array[String] = _load_errors.duplicate()
	for id: String in item_ids():
		var d: Dictionary = items[id]
		if id.strip_edges().is_empty():
			errors.append("items: empty id")
		if int(d.get("stack_limit", 0)) <= 0:
			errors.append("items.%s: stack_limit must be > 0" % id)
	for k: String in work_types:
		if k.strip_edges().is_empty():
			errors.append("work_types: empty id")
	var jt: Array = job_types.keys()
	jt.sort()
	for k: String in jt:
		var d: Dictionary = job_types[k]
		var wt: String = String(d.get("work_type", ""))
		if wt.is_empty():
			errors.append("job_types.%s: missing work_type" % k)
		elif not work_types.is_empty() and not work_types.has(wt):
			errors.append("job_types.%s: unknown work_type '%s'" % [k, wt])
	return errors


func to_dict() -> Dictionary:
	var out: Dictionary = {"items": [], "work_types": [], "job_types": []}
	for id: String in item_ids():
		(out["items"] as Array).append({"id": id, "stack_limit": stack_limit(id)})
	var wt: Array = work_types.keys()
	wt.sort()
	for k: String in wt:
		(out["work_types"] as Array).append({"id": k})
	var jobs: Array = job_types.keys()
	jobs.sort()
	for k: String in jobs:
		(out["job_types"] as Array).append({"id": k, "work_type": String((job_types[k] as Dictionary).get("work_type", ""))})
	return out


func hash_into(h: int) -> int:
	for id: String in item_ids():
		h = ColonySim.fnv_string(h, id)
		h = ColonySim.fnv_int(h, stack_limit(id))
	var wt: Array = work_types.keys()
	wt.sort()
	for k: String in wt:
		h = ColonySim.fnv_string(h, k)
	var jobs: Array = job_types.keys()
	jobs.sort()
	for k: String in jobs:
		h = ColonySim.fnv_string(h, k)
		h = ColonySim.fnv_string(h, String((job_types[k] as Dictionary).get("work_type", "")))
	return h


func _load_list(data: Dictionary, key: String, into: Dictionary) -> void:
	if not data.has(key):
		return
	if not (data[key] is Array):
		_load_errors.append("%s: must be an array" % key)
		return
	var list: Array = data[key]
	for i: int in range(list.size()):
		var entry: Variant = list[i]
		if not (entry is Dictionary):
			_load_errors.append("%s[%d]: must be an object" % [key, i])
			continue
		var d: Dictionary = entry
		var id: String = String(d.get("id", ""))
		if id.is_empty():
			_load_errors.append("%s[%d]: missing id" % [key, i])
			continue
		if into.has(id):
			_load_errors.append("%s: duplicate id '%s'" % [key, id])
			continue
		var copy: Dictionary = d.duplicate()
		if key == "items":
			var raw: Variant = d.get("stack_limit", DEFAULT_STACK_LIMIT)
			if not (raw is float or raw is int):
				_load_errors.append("items.%s: stack_limit must be a number" % id)
				copy["stack_limit"] = 0
			else:
				copy["stack_limit"] = int(raw)
		into[id] = copy
