extends Node2D
## Playable F5 Lite Demo for Colony Core (MIT Lite subset).
##
## Uses ONLY the Lite API (ColonySim core, job board, reservations, priorities,
## hauling with filters, pathfinding, skills, save/load) so it runs unchanged on
## both Colony Core Lite and Colony Core Pro.
##
## Controls:
##   Left drag on the map: apply the selected tool (stockpile paint / erase / filter)
##   1 Inspect, 2 Stockpile, 3 Erase zone, 4 Filter | Space pause | D overlay
##   Click a colonist to select it and edit its priorities in the grid.

const TILE_SIZE: int = 32
const MAP_W: int = 28
const MAP_H: int = 19
const ORIGIN := Vector2(12.0, 92.0)
const ATLAS_PATH: String = "res://demo/assets/sprites/colony_atlas.png"
const SUPPLY_INTERVAL_TICKS: int = 240
const ITEMS: Array[String] = ["wood", "stone", "food"]
const WORK_TYPES: Array[String] = ["haul", "mine"]

enum Tool { INSPECT, STOCKPILE, ERASE, FILTER }

var sim: ColonySim
var atlas: Texture2D
var speed_mult: int = 1
var paused: bool = false
var show_debug: bool = false
var tool: Tool = Tool.INSPECT
var selected_zone: int = 0
var selected_agent: int = 0
var paint_zone: int = 0

var _tick_accum: float = 0.0
var _saved_json: String = ""
var _sfx_cooldown: float = 0.0
var _screenshot_path: String = ""
var _screenshot_frames: int = 0
var _supply_rng := RandomNumberGenerator.new()
var _supply_waves: int = 0
var _next_supply_tick: int = SUPPLY_INTERVAL_TICKS
var _harvest_nodes: Dictionary = {} # Vector2i -> String ("tree" | "rock")
var _harvest_jobs: Dictionary = {} # Vector2i -> harvest job id
var _trees: Array[Vector2i] = []
var _rocks: Array[Vector2i] = []
var _walls: Dictionary = {}
var _agent_roles: Dictionary = {} # agent_id -> 0 hauler, 1 gatherer
var _role_prios: Array[Dictionary] = [
	{"name": "Haulers", "haul": 1, "mine": 3},
	{"name": "Gatherers", "haul": 3, "mine": 1},
]
var _zone_names: Dictionary = {}
var _dragging: bool = false
var _ui_signature: String = ""

var _sfx_pickup: AudioStreamPlayer
var _sfx_drop: AudioStreamPlayer
var _sfx_complete: AudioStreamPlayer
var _sfx_click: AudioStreamPlayer
var _ambience: AudioStreamPlayer

var _status_label: Label
var _stock_label: Label
var _hint_label: Label
var _tool_buttons: Dictionary = {}
var _prio_grid: GridContainer
var _filter_box: VBoxContainer
var _filter_title: Label
var _debug_btn: Button


func _ready() -> void:
	atlas = load(ATLAS_PATH) as Texture2D
	_supply_rng.seed = 4242
	_setup_audio()
	_build_lite_scenario()
	_build_ui()
	_parse_cmdline_flags()
	queue_redraw()


func _parse_cmdline_flags() -> void:
	var fast_ticks: int = 0
	for a: String in OS.get_cmdline_user_args():
		if a == "--debug-overlay":
			show_debug = true
			if _debug_btn != null:
				_debug_btn.button_pressed = true
		elif a.begins_with("--prestep="):
			fast_ticks = int(a.substr(10))
		elif a.begins_with("--screenshot="):
			_screenshot_path = a.substr(13)
		elif a == "--show-tools":
			tool = Tool.STOCKPILE
			selected_zone = sim.stockpiles.zone_ids()[0]
			selected_agent = 3
	if fast_ticks > 0:
		for _i: int in range(fast_ticks):
			sim.step()
			_handle_events(sim.get_events())
			_keep_work_flowing()
	_refresh_ui()
	queue_redraw()


# ------------------------------------------------------------------------------
# Audio
# ------------------------------------------------------------------------------

func _setup_audio() -> void:
	_sfx_pickup = _make_player("res://demo/assets/audio/sfx_pickup.wav", -10.0)
	_sfx_drop = _make_player("res://demo/assets/audio/sfx_drop.wav", -10.0)
	_sfx_complete = _make_player("res://demo/assets/audio/sfx_complete.wav", -8.0)
	_sfx_click = _make_player("res://demo/assets/audio/sfx_click.wav", -10.0)
	_ambience = _make_player("res://demo/assets/audio/ambience_colony.wav", -18.0)
	ColonyDemoAudio.make_seamless_loop(_ambience)
	if DisplayServer.get_name() != "headless":
		_ambience.play()


func _make_player(path: String, db_vol: float) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	var st: AudioStream = load(path) as AudioStream
	if st != null:
		p.stream = st
	p.volume_db = db_vol
	add_child(p)
	return p


func _play_sfx(player: AudioStreamPlayer) -> void:
	if DisplayServer.get_name() == "headless" or player == null or _sfx_cooldown > 0.0:
		return
	player.play()
	_sfx_cooldown = 0.06


func _handle_events(events: Array[Dictionary]) -> void:
	for e: Dictionary in events:
		var t: String = String(e.get("type", ""))
		if t == "item_picked_up":
			_play_sfx(_sfx_pickup)
		elif t == "item_hauled" or t == "item_dropped":
			_play_sfx(_sfx_drop)
		elif t == "job_completed":
			_play_sfx(_sfx_complete)
			var jid: int = int(e.get("job_id", 0))
			var job: ColonyJob = sim.jobs.get_job(jid)
			if job != null and _harvest_nodes.has(job.target) and job.work_type == "mine":
				var kind: String = String(_harvest_nodes[job.target])
				sim.spawn_item("wood" if kind == "tree" else "stone", 6 if kind == "tree" else 5, job.target)


# ------------------------------------------------------------------------------
# Scenario
# ------------------------------------------------------------------------------

func _build_lite_scenario() -> void:
	sim = ColonySim.new(MAP_W, MAP_H, 1024)
	sim.db.load_json_file("res://data/colony_definitions.json")
	for it: String in ITEMS:
		sim.db.define_item(it, 5000)

	# Stone divider walls with openings, plus a small storage hut outline.
	_walls.clear()
	for y: int in range(3, 16):
		if y != 8 and y != 9:
			_set_wall(Vector2i(9, y))
			_set_wall(Vector2i(19, y))

	var z_raw: int = sim.create_stockpile(0)
	sim.stockpiles.set_allow_all(z_raw, false)
	sim.stockpiles.set_allowed(z_raw, "wood", true)
	sim.stockpiles.set_allowed(z_raw, "stone", true)
	for y: int in range(5, 12):
		for x: int in range(2, 7):
			sim.add_stockpile_cell(z_raw, Vector2i(x, y))
	_zone_names[z_raw] = "Raw yard"

	var z_food: int = sim.create_stockpile(0)
	sim.stockpiles.set_allow_all(z_food, false)
	sim.stockpiles.set_allowed(z_food, "food", true)
	for y: int in range(5, 11):
		for x: int in range(21, 26):
			sim.add_stockpile_cell(z_food, Vector2i(x, y))
	_zone_names[z_food] = "Pantry"
	selected_zone = z_raw
	paint_zone = z_raw

	var rng := RandomNumberGenerator.new()
	rng.seed = 1024
	for _i: int in range(22):
		var it: String = ITEMS[rng.randi_range(0, 2)]
		var p := Vector2i(rng.randi_range(10, 18), rng.randi_range(2, 17))
		if sim.grid.is_passable_v(p):
			sim.spawn_item(it, rng.randi_range(4, 10), p)

	_trees.clear()
	_rocks.clear()
	_harvest_nodes.clear()
	for p: Vector2i in [Vector2i(11, 1), Vector2i(14, 1), Vector2i(17, 1), Vector2i(12, 17), Vector2i(16, 17), Vector2i(27, 2), Vector2i(27, 16), Vector2i(0, 9)]:
		_trees.append(p)
		_harvest_nodes[p] = "tree"
		_harvest_jobs[p] = sim.post_job("chop_tree", "mine", p, 1, 30)
	for p: Vector2i in [Vector2i(10, 16), Vector2i(18, 16), Vector2i(13, 9), Vector2i(27, 9), Vector2i(0, 3), Vector2i(0, 15)]:
		_rocks.append(p)
		_harvest_nodes[p] = "rock"
		_harvest_jobs[p] = sim.post_job("mine_rock", "mine", p, 1, 34)

	_agent_roles.clear()
	for i: int in range(20):
		var p := Vector2i(11 + (i % 7), 4 + (i / 7) * 4)
		var aid: int = sim.add_agent(p)
		var role: int = i % 2
		_agent_roles[aid] = role
		_apply_role(aid, role)
		sim.set_skill(aid, "mine", 1 + (i % 4))


func _set_wall(p: Vector2i) -> void:
	sim.grid.set_passable(p.x, p.y, false)
	_walls[p] = true


func _apply_role(aid: int, role: int) -> void:
	var rp: Dictionary = _role_prios[role]
	for wt: String in WORK_TYPES:
		sim.set_work_priority(aid, wt, int(rp[wt]))


## Keeps the colony busy: periodic supply drops and regrowing harvest nodes.
func _keep_work_flowing() -> void:
	if sim.tick >= _next_supply_tick:
		_next_supply_tick += SUPPLY_INTERVAL_TICKS
		_spawn_supply(false)
	# Regrow harvested nodes: if a node has no open/held job, post a new one.
	for p: Vector2i in _harvest_nodes:
		var jid: int = int(_harvest_jobs.get(p, 0))
		var j: ColonyJob = sim.jobs.get_job(jid) if jid != 0 else null
		var busy: bool = j != null and not j.is_terminal()
		if not busy:
			var kind: String = String(_harvest_nodes[p])
			_harvest_jobs[p] = sim.post_job("chop_tree" if kind == "tree" else "mine_rock", "mine", p, 1, 30 if kind == "tree" else 34)


func _spawn_supply(manual: bool) -> void:
	_supply_waves += 1
	for i: int in range(6):
		var it: String = ITEMS[(_supply_waves + i) % 3]
		for _tries: int in range(40):
			var p := Vector2i(_supply_rng.randi_range(10, 18), _supply_rng.randi_range(2, 17))
			if sim.grid.is_passable_v(p) and sim.stockpiles.zone_at(p) == ColonyStockpileManager.NO_ZONE:
				sim.spawn_item(it, _supply_rng.randi_range(3, 8), p)
				break
	if manual:
		_play_sfx(_sfx_click)


# ------------------------------------------------------------------------------
# Frame & input
# ------------------------------------------------------------------------------

func _process(delta: float) -> void:
	_sfx_cooldown = maxf(_sfx_cooldown - delta, 0.0)
	if not paused:
		_tick_accum += delta * float(ColonySim.TICKS_PER_SECOND) * float(speed_mult)
		var steps: int = mini(int(_tick_accum), 10)
		_tick_accum -= float(steps)
		for _i: int in range(steps):
			sim.step()
			_handle_events(sim.get_events())
			_keep_work_flowing()
	_refresh_ui()
	queue_redraw()
	if not _screenshot_path.is_empty():
		_screenshot_frames += 1
		if _screenshot_frames >= 4:
			var img: Image = get_viewport().get_texture().get_image()
			if img != null:
				img.save_png(_screenshot_path)
			get_tree().quit(0)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		var kc: Key = (event as InputEventKey).keycode
		match kc:
			KEY_SPACE:
				paused = not paused
			KEY_D:
				show_debug = not show_debug
				if _debug_btn != null:
					_debug_btn.button_pressed = show_debug
			KEY_1:
				_select_tool(Tool.INSPECT)
			KEY_2:
				_select_tool(Tool.STOCKPILE)
			KEY_3:
				_select_tool(Tool.ERASE)
			KEY_4:
				_select_tool(Tool.FILTER)
			KEY_F5:
				_saved_json = sim.save_json()
			KEY_F9:
				if not _saved_json.is_empty():
					sim.load_json(_saved_json)
		_play_sfx(_sfx_click)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_dragging = mb.pressed
			if mb.pressed:
				_apply_tool_at(_tile_at(mb.position), true)
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			_select_tool(Tool.INSPECT)
	elif event is InputEventMouseMotion and _dragging:
		_apply_tool_at(_tile_at((event as InputEventMouseMotion).position), false)


func _tile_at(screen: Vector2) -> Vector2i:
	var local: Vector2 = screen - ORIGIN
	return Vector2i(int(floor(local.x / float(TILE_SIZE))), int(floor(local.y / float(TILE_SIZE))))


func _apply_tool_at(p: Vector2i, click: bool) -> void:
	if p.x < 0 or p.y < 0 or p.x >= MAP_W or p.y >= MAP_H:
		return
	match tool:
		Tool.INSPECT:
			if not click:
				return
			var z: int = sim.stockpiles.zone_at(p)
			if z != ColonyStockpileManager.NO_ZONE:
				selected_zone = z
			for aid: int in sim.agent_ids():
				if sim.get_agent(aid).pos == p:
					selected_agent = aid
					break
		Tool.STOCKPILE:
			if sim.grid.is_passable_v(p) and sim.stockpiles.zone_at(p) == ColonyStockpileManager.NO_ZONE:
				sim.add_stockpile_cell(paint_zone, p)
		Tool.ERASE:
			sim.stockpiles.remove_cell(p)
		Tool.FILTER:
			if not click:
				return
			var zf: int = sim.stockpiles.zone_at(p)
			if zf != ColonyStockpileManager.NO_ZONE:
				selected_zone = zf
	_refresh_ui()


func _select_tool(t: Tool) -> void:
	tool = t
	for k: int in _tool_buttons:
		(_tool_buttons[k] as Button).button_pressed = (k == int(t))
	_play_sfx(_sfx_click)


# ------------------------------------------------------------------------------
# Drawing
# ------------------------------------------------------------------------------

func _draw() -> void:
	if atlas == null:
		return
	var ts: float = float(TILE_SIZE)
	for y: int in range(MAP_H):
		for x: int in range(MAP_W):
			var p := Vector2i(x, y)
			var dst := Rect2(ORIGIN + Vector2(float(x), float(y)) * ts, Vector2(ts, ts))
			var meadow: bool = (x < 9 or x > 19)
			_draw_atlas(dst, 2 if not meadow and (y == 8 or y == 9) else ((x + y) % 2), 0)
			if _walls.has(p):
				_draw_atlas(dst, 4, 0)
	var zone_tint: Array[Color] = [Color(0.95, 0.8, 0.35, 0.16), Color(0.45, 0.85, 0.55, 0.16), Color(0.5, 0.7, 1.0, 0.16)]
	var zi: int = 0
	for zid: int in sim.stockpiles.zone_ids():
		for cell: Vector2i in sim.stockpiles.zone_cells(zid):
			var dst := Rect2(ORIGIN + Vector2(cell) * ts, Vector2(ts, ts))
			_draw_atlas(dst, 7, 0)
			draw_rect(dst, zone_tint[zi % zone_tint.size()], true)
			if zid == selected_zone and tool != Tool.INSPECT:
				draw_rect(dst.grow(-1.0), Color(1.0, 0.95, 0.7, 0.55), false, 1.0)
		zi += 1
	for p: Vector2i in _trees:
		_draw_atlas(Rect2(ORIGIN + Vector2(p) * ts, Vector2(ts, ts)), 4, 2)
	for p: Vector2i in _rocks:
		_draw_atlas(Rect2(ORIGIN + Vector2(p) * ts, Vector2(ts, ts)), 5, 2)
	for sid: int in sim.items.stack_ids():
		var s: Dictionary = sim.items.get_stack(sid)
		if int(s["carried_by"]) != ColonyItemStore.NOT_CARRIED:
			continue
		var p: Vector2i = s["pos"]
		_draw_atlas(Rect2(ORIGIN + Vector2(p) * ts, Vector2(ts, ts)), _item_col(String(s["item"])), 1)
	if show_debug:
		for aid: int in sim.agent_ids():
			var a: ColonyAgent = sim.get_agent(aid)
			var ac: Vector2 = ORIGIN + (Vector2(a.pos) + Vector2(0.5, 0.5)) * ts
			if not a.path.is_empty():
				var pts := PackedVector2Array([ac])
				for sp: Vector2i in a.path:
					pts.append(ORIGIN + (Vector2(sp) + Vector2(0.5, 0.5)) * ts)
				draw_polyline(pts, Color(0.32, 0.88, 1.0, 0.6), 2.0)
			if a.job_id != 0:
				var j: ColonyJob = sim.jobs.get_job(a.job_id)
				if j != null:
					var tc: Vector2 = ORIGIN + (Vector2(j.target) + Vector2(0.5, 0.5)) * ts
					draw_line(ac, tc, Color(1.0, 0.85, 0.3, 0.75), 1.5)
					draw_circle(tc, 3.5, Color(1.0, 0.85, 0.3, 0.85))
	for aid: int in sim.agent_ids():
		var a: ColonyAgent = sim.get_agent(aid)
		var role: int = aid % 4
		var pose: int = 2 if a.state == ColonyAgent.State.WORKING else (1 if (a.state == ColonyAgent.State.MOVING and (sim.tick / 6 + aid) % 2 == 0) else 0)
		var dst := Rect2(ORIGIN + Vector2(a.pos) * ts, Vector2(ts, ts))
		var carrying: bool = a.carried_stack != 0 and sim.items.has_stack(a.carried_stack)
		if carrying:
			pose = 0
		_draw_atlas(dst, pose + (role % 2) * 4, 3 + (role / 2))
		if carrying:
			# Carry animation: the stack is held in front of the body and bobs with the walk cycle.
			var cs: Dictionary = sim.items.get_stack(a.carried_stack)
			var bob: float = -1.5 if (sim.tick / 6 + aid) % 2 == 0 else 0.5
			_draw_atlas(Rect2(dst.position + Vector2(7.0, 13.0 + bob), Vector2(18.0, 18.0)), _item_col(String(cs["item"])), 1)
		if aid == selected_agent:
			draw_rect(dst.grow(-1.0), Color(1.0, 1.0, 1.0, 0.8), false, 1.5)
	# Hover cursor for tools
	var mouse_tile: Vector2i = _tile_at(get_viewport().get_mouse_position())
	if tool != Tool.INSPECT and mouse_tile.x >= 0 and mouse_tile.y >= 0 and mouse_tile.x < MAP_W and mouse_tile.y < MAP_H:
		var col: Color = Color(0.5, 1.0, 0.6, 0.8) if tool == Tool.STOCKPILE else (Color(1.0, 0.45, 0.4, 0.8) if tool == Tool.ERASE else Color(0.6, 0.8, 1.0, 0.8))
		draw_rect(Rect2(ORIGIN + Vector2(mouse_tile) * ts, Vector2(ts, ts)), col, false, 2.0)


func _draw_atlas(dst: Rect2, cx: int, cy: int) -> void:
	draw_texture_rect_region(atlas, dst, Rect2(float(cx * TILE_SIZE), float(cy * TILE_SIZE), float(TILE_SIZE), float(TILE_SIZE)))


func _item_col(item: String) -> int:
	match item:
		"wood":
			return 0
		"stone":
			return 2
		"food":
			return 5
		_:
			return 0


# ------------------------------------------------------------------------------
# UI
# ------------------------------------------------------------------------------

func _panel_style(bg: Color, border: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(8)
	return sb


func _button(text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	return b


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)

	var top := PanelContainer.new()
	top.position = Vector2(8, 6)
	top.size = Vector2(1264, 40)
	top.add_theme_stylebox_override("panel", _panel_style(Color(0.11, 0.13, 0.16, 0.94), Color(0.84, 0.66, 0.34, 0.85)))
	layer.add_child(top)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	top.add_child(row)
	_status_label = Label.new()
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_label.add_theme_color_override("font_color", Color(0.92, 0.93, 0.95))
	_status_label.add_theme_font_size_override("font_size", 13)
	row.add_child(_status_label)
	for pair: Array in [["||", 0], ["1x", 1], ["2x", 2], ["4x", 4]]:
		var b := _button(String(pair[0]))
		b.pressed.connect(func() -> void:
			paused = (int(pair[1]) == 0)
			if int(pair[1]) > 0:
				speed_mult = int(pair[1])
			_play_sfx(_sfx_click)
		)
		row.add_child(b)
	_debug_btn = _button("Overlay [D]")
	_debug_btn.toggle_mode = true
	_debug_btn.toggled.connect(func(on: bool) -> void:
		show_debug = on
		_play_sfx(_sfx_click)
	)
	row.add_child(_debug_btn)
	var sup := _button("+Supply")
	sup.pressed.connect(func() -> void: _spawn_supply(true))
	row.add_child(sup)
	var sv := _button("Save")
	sv.pressed.connect(func() -> void:
		_saved_json = sim.save_json()
		_play_sfx(_sfx_click)
	)
	row.add_child(sv)
	var ld := _button("Load")
	ld.pressed.connect(func() -> void:
		if not _saved_json.is_empty():
			sim.load_json(_saved_json)
		_play_sfx(_sfx_click)
	)
	row.add_child(ld)

	# Tool bar
	var tools := PanelContainer.new()
	tools.position = Vector2(8, 50)
	tools.size = Vector2(900, 38)
	tools.add_theme_stylebox_override("panel", _panel_style(Color(0.11, 0.13, 0.16, 0.9), Color(0.45, 0.50, 0.58, 0.8)))
	layer.add_child(tools)
	var trow := HBoxContainer.new()
	trow.add_theme_constant_override("separation", 6)
	tools.add_child(trow)
	var tl := Label.new()
	tl.text = "Tools:"
	tl.add_theme_color_override("font_color", Color(0.95, 0.80, 0.45))
	trow.add_child(tl)
	var names: Array[String] = ["Inspect [1]", "Stockpile [2]", "Erase zone [3]", "Filter [4]"]
	for i: int in range(names.size()):
		var b := _button(names[i])
		b.toggle_mode = true
		b.button_pressed = (i == 0)
		b.pressed.connect(_select_tool.bind(i as Tool))
		trow.add_child(b)
		_tool_buttons[i] = b
	var nz := _button("New zone")
	nz.pressed.connect(_new_zone)
	trow.add_child(nz)
	_hint_label = Label.new()
	_hint_label.add_theme_color_override("font_color", Color(0.80, 0.84, 0.90))
	_hint_label.add_theme_font_size_override("font_size", 12)
	trow.add_child(_hint_label)

	# Side panel
	var side := PanelContainer.new()
	side.position = Vector2(916, 50)
	side.size = Vector2(356, 662)
	side.add_theme_stylebox_override("panel", _panel_style(Color(0.10, 0.12, 0.15, 0.93), Color(0.45, 0.50, 0.58, 0.8)))
	layer.add_child(side)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	side.add_child(col)

	col.add_child(_header("STOCKS"))
	_stock_label = Label.new()
	_stock_label.add_theme_font_size_override("font_size", 12)
	_stock_label.add_theme_color_override("font_color", Color(0.88, 0.91, 0.95))
	col.add_child(_stock_label)

	col.add_child(_header("WORK PRIORITIES (click to cycle 1-4 / off)"))
	_prio_grid = GridContainer.new()
	_prio_grid.columns = 3
	_prio_grid.add_theme_constant_override("h_separation", 6)
	_prio_grid.add_theme_constant_override("v_separation", 4)
	col.add_child(_prio_grid)

	_filter_title = _header("STOCKPILE FILTERS")
	col.add_child(_filter_title)
	_filter_box = VBoxContainer.new()
	_filter_box.add_theme_constant_override("separation", 4)
	col.add_child(_filter_box)

	var help := Label.new()
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.text = "Left-drag paints or erases stockpile cells. Filter: click a zone, then toggle items. Inspect: click a zone or colonist. Right-click returns to Inspect."
	help.add_theme_font_size_override("font_size", 11)
	help.add_theme_color_override("font_color", Color(0.70, 0.75, 0.82))
	col.add_child(help)


func _header(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 11)
	l.add_theme_color_override("font_color", Color(0.95, 0.80, 0.45))
	return l


func _new_zone() -> void:
	var z: int = sim.create_stockpile(0)
	_zone_names[z] = "Zone %d" % z
	paint_zone = z
	selected_zone = z
	_select_tool(Tool.STOCKPILE)


func _refresh_ui() -> void:
	if _status_label == null:
		return
	var state_s: String = "PAUSED" if paused else ("%dx" % speed_mult)
	_status_label.text = "  COLONY CORE LITE  |  Tick %d  |  %d colonists  |  Jobs done: %d  |  Open: %d  |  %s  |  Hash %08x" % [
		sim.tick, sim.agent_count(), sim.jobs_completed_total, sim.jobs.open_count(), state_s, sim.compute_hash() & 0xFFFFFFFF
	]
	var lines: Array[String] = []
	lines.append("Item     Total   Stored   Loose")
	for it: String in ITEMS:
		var total: int = sim.items.total_of(it)
		var stored: int = 0
		for sid: int in sim.items.stack_ids():
			var s: Dictionary = sim.items.get_stack(sid)
			if String(s["item"]) == it and sim.logistics.is_stored(sid):
				stored += int(s["count"])
		lines.append("%-8s %5d   %6d   %5d" % [it.capitalize(), total, stored, total - stored])
	lines.append("Hauled units: %d   Supply waves: %d" % [sim.logistics.hauled_units_total, _supply_waves])
	_stock_label.text = "\n".join(lines)

	# Rebuild interactive controls only when their state changes, so clicks are not lost.
	var sig: String = JSON.stringify([_role_prios, selected_agent, selected_zone, int(tool), paint_zone])
	if selected_agent != 0 and sim.has_agent(selected_agent):
		var sa: ColonyAgent = sim.get_agent(selected_agent)
		for wt: String in WORK_TYPES:
			sig += str(sa.get_work_priority(wt))
	if sim.stockpiles.has_zone(selected_zone):
		sig += str(sim.stockpiles.get_zone_priority(selected_zone))
		for it: String in ITEMS:
			sig += "1" if sim.stockpiles.accepts(selected_zone, it) else "0"
	if sig == _ui_signature:
		_update_hint()
		return
	_ui_signature = sig

	# Priority grid: two role rows + selected colonist row.
	for c: Node in _prio_grid.get_children():
		c.queue_free()
	for h: String in ["", "Haul", "Mine"]:
		var l := Label.new()
		l.text = h
		l.custom_minimum_size = Vector2(132 if h == "" else 60, 0)
		l.add_theme_font_size_override("font_size", 11)
		_prio_grid.add_child(l)
	for r: int in range(_role_prios.size()):
		var rl := Label.new()
		rl.text = String(_role_prios[r]["name"])
		rl.add_theme_font_size_override("font_size", 12)
		_prio_grid.add_child(rl)
		for wt: String in WORK_TYPES:
			var b := _button(_prio_text(int(_role_prios[r][wt])))
			b.custom_minimum_size = Vector2(60, 24)
			b.pressed.connect(_cycle_role.bind(r, wt))
			_prio_grid.add_child(b)
	if selected_agent != 0 and sim.has_agent(selected_agent):
		var a: ColonyAgent = sim.get_agent(selected_agent)
		var sl := Label.new()
		sl.text = "Selected colonist #%d" % selected_agent
		sl.custom_minimum_size = Vector2(132, 0)
		sl.add_theme_font_size_override("font_size", 12)
		_prio_grid.add_child(sl)
		for wt: String in WORK_TYPES:
			var b := _button(_prio_text(a.get_work_priority(wt)))
			b.custom_minimum_size = Vector2(60, 24)
			b.pressed.connect(_cycle_agent.bind(selected_agent, wt))
			_prio_grid.add_child(b)

	# Filters for the selected zone.
	for c: Node in _filter_box.get_children():
		c.queue_free()
	if sim.stockpiles.has_zone(selected_zone):
		_filter_title.text = "STOCKPILE FILTERS: %s (#%d, priority %d)" % [String(_zone_names.get(selected_zone, "Zone")), selected_zone, sim.stockpiles.get_zone_priority(selected_zone)]
		for it: String in ITEMS:
			var cb := CheckBox.new()
			cb.text = "Accept %s" % it
			cb.focus_mode = Control.FOCUS_NONE
			cb.button_pressed = sim.stockpiles.accepts(selected_zone, it)
			cb.toggled.connect(_toggle_filter.bind(selected_zone, it))
			_filter_box.add_child(cb)
		var pr := HBoxContainer.new()
		var pl := Label.new()
		pl.text = "Zone priority: %d  " % sim.stockpiles.get_zone_priority(selected_zone)
		pl.add_theme_font_size_override("font_size", 12)
		pr.add_child(pl)
		var pb := _button("+1")
		pb.pressed.connect(func() -> void:
			sim.stockpiles.set_zone_priority(selected_zone, sim.stockpiles.get_zone_priority(selected_zone) + 1)
			_play_sfx(_sfx_click)
		)
		pr.add_child(pb)
		_filter_box.add_child(pr)
	_update_hint()


func _update_hint() -> void:
	match tool:
		Tool.INSPECT:
			_hint_label.text = "  Inspect: click a zone or colonist"
		Tool.STOCKPILE:
			_hint_label.text = "  Painting into %s (#%d)" % [String(_zone_names.get(paint_zone, "Zone")), paint_zone]
		Tool.ERASE:
			_hint_label.text = "  Drag to erase stockpile cells"
		Tool.FILTER:
			_hint_label.text = "  Click a zone to edit its filters"


func _prio_text(v: int) -> String:
	return "-" if v <= 0 else str(v)


func _cycle_role(role: int, wt: String) -> void:
	var nxt: int = (int(_role_prios[role][wt]) + 1) % 5
	_role_prios[role][wt] = nxt
	for aid: int in sim.agent_ids():
		if int(_agent_roles.get(aid, -1)) == role:
			sim.set_work_priority(aid, wt, nxt)
	_play_sfx(_sfx_click)


func _cycle_agent(aid: int, wt: String) -> void:
	var a: ColonyAgent = sim.get_agent(aid)
	if a == null:
		return
	sim.set_work_priority(aid, wt, (a.get_work_priority(wt) + 1) % 5)
	_play_sfx(_sfx_click)


func _toggle_filter(on: bool, zone: int, item: String) -> void:
	sim.stockpiles.set_allow_all(zone, false)
	sim.stockpiles.set_allowed(zone, item, on)
	_play_sfx(_sfx_click)


class ColonyDemoAudio:
	## Configures a WAV stream to loop seamlessly for the whole session.
	static func make_seamless_loop(player: AudioStreamPlayer) -> void:
		var wav := player.stream as AudioStreamWAV
		if wav == null:
			return
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		wav.loop_begin = 0
		var bytes_per_frame: int = 2 * (2 if wav.stereo else 1)
		if wav.format == AudioStreamWAV.FORMAT_8_BITS:
			bytes_per_frame = 2 if wav.stereo else 1
		wav.loop_end = int(wav.data.size() / maxi(bytes_per_frame, 1))
		player.finished.connect(player.play)
