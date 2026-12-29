class_name ColonyJob
extends RefCounted
## A unit of work posted on the ColonyJobBoard. Plain data; the board owns transitions.

enum State {
	OPEN,        ## Waiting for an agent.
	RESERVED,    ## Claimed by an agent that is travelling to the target.
	IN_PROGRESS, ## The reserving agent is working at the target.
	DONE,        ## Work finished (terminal).
	CANCELLED,   ## Cancelled by the game or the board (terminal).
}

var id: int = 0
## Game-defined job type (e.g. "gather", "repair"). Informational for the view and filters.
var type: String = ""
## Work type an agent must have enabled to take this job (e.g. "mining").
var work_type: String = ""
var target: Vector2i = Vector2i.ZERO
## Higher value wins. Job priority is compared before distance.
var priority: int = 0
## Total work units required.
var work_amount: int = 1
## Work units still to do.
var work_remaining: int = 1
var state: State = State.OPEN

## Agent currently holding the job, or -1.
var reserved_by: int = -1
## Reservation token issued by the registry for this claim, or 0.
var reservation_token: int = 0
## Tick at which the current reservation expires, or -1 when it does not expire.
var reservation_expires: int = -1

## Manual "prioritise this" flag: prioritised jobs beat all others for agents
## that can do them, regardless of work priority or job priority.
var prioritised: bool = false

## Tick the job was posted.
var posted_tick: int = 0
## Number of times the job returned from RESERVED/IN_PROGRESS to OPEN.
var release_count: int = 0
## Last release reason (see ColonyReservationRegistry.REASON_*).
var last_release_reason: String = ""
## Number of path failures recorded against this job.
var path_failures: int = 0
## Agents may not pick this job again before this tick (retry backoff after failures).
var retry_after_tick: int = 0
## Agent that completed the job, or -1.
var completed_by: int = -1
## Tick the job reached DONE, or -1.
var completed_tick: int = -1


func is_terminal() -> bool:
	return state == State.DONE or state == State.CANCELLED


func is_held() -> bool:
	return state == State.RESERVED or state == State.IN_PROGRESS


static func state_name(s: State) -> String:
	match s:
		State.OPEN:
			return "OPEN"
		State.RESERVED:
			return "RESERVED"
		State.IN_PROGRESS:
			return "IN_PROGRESS"
		State.DONE:
			return "DONE"
		State.CANCELLED:
			return "CANCELLED"
	return "UNKNOWN"


func hash_into(h: int) -> int:
	h = ColonySim.fnv_int(h, id)
	h = ColonySim.fnv_string(h, type)
	h = ColonySim.fnv_string(h, work_type)
	h = ColonySim.fnv_int(h, target.x)
	h = ColonySim.fnv_int(h, target.y)
	h = ColonySim.fnv_int(h, priority)
	h = ColonySim.fnv_int(h, work_amount)
	h = ColonySim.fnv_int(h, work_remaining)
	h = ColonySim.fnv_int(h, int(state))
	h = ColonySim.fnv_int(h, reserved_by)
	h = ColonySim.fnv_int(h, reservation_token)
	h = ColonySim.fnv_int(h, reservation_expires)
	h = ColonySim.fnv_int(h, 1 if prioritised else 0)
	h = ColonySim.fnv_int(h, posted_tick)
	h = ColonySim.fnv_int(h, release_count)
	h = ColonySim.fnv_string(h, last_release_reason)
	h = ColonySim.fnv_int(h, path_failures)
	h = ColonySim.fnv_int(h, retry_after_tick)
	h = ColonySim.fnv_int(h, completed_by)
	h = ColonySim.fnv_int(h, completed_tick)
	return h
