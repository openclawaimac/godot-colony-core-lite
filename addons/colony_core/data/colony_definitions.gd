class_name ColonyDefinitions
extends Resource
## Editable data definitions for Colony Core (.tres), mirroring the JSON format
## read by ColonyDB: items, work types and job types.
##
## Use to_definitions() to get the Dictionary that ColonyDB.load_dict() accepts:
##   var defs := load("res://data/colony_definitions.tres") as ColonyDefinitions
##   var errors: Array[String] = sim.db.load_dict(defs.to_definitions())

## Each entry: {"id": String, "stack_limit": int}
@export var items: Array[Dictionary] = []
## Each entry: {"id": String}
@export var work_types: Array[Dictionary] = []
## Each entry: {"id": String, "work_type": String}
@export var job_types: Array[Dictionary] = []


func to_definitions() -> Dictionary:
	return {
		"items": items.duplicate(true),
		"work_types": work_types.duplicate(true),
		"job_types": job_types.duplicate(true),
	}
