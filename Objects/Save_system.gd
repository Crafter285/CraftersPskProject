extends Node

signal game_saved(slot: String)
signal game_loaded(slot: String)

const SAVE_DIR := "user://saves/"
const SAVE_VERSION := 1
const AUTOSAVE := "autosave"
const SAVE_SLOT := "save_%d"
const CHECKPOINT_SLOT := "checkpoint_%d"
const PROGRESS_FILE := "progress"
const SETTINGS_FILE := "user://settings.cfg"
const FIRST_ID := 1000
const IGNORE_GROUP := "save_ignore"
const NO_REPLAY_GROUP := "save_no_replay"
const MAX_ELEMENTS := 5000
const MAX_ICON_PIXELS := 512 * 512
const MAX_EVENTS := 1000
const MAX_PER_SIGNAL := 200

const ENGINE_PROPS := {
	"Node": ["process_mode"],
	"Node3D": ["transform", "visible"],
	"CanvasItem": ["visible", "modulate"],
	"SpriteBase3D": ["modulate"],
	"GPUParticles3D": ["emitting"],
	"CPUParticles3D": ["emitting"],
	"AnimationTree": ["active"],
	"CollisionShape3D": ["disabled"],
	"CollisionObject3D": ["collision_layer", "collision_mask"],
	"Area3D": ["monitoring", "monitorable"],
	"RigidBody3D": ["freeze", "linear_velocity", "angular_velocity"],
	"CharacterBody3D": ["velocity"],
	"Light3D": ["light_energy", "light_color"],
	"Label3D": ["text", "modulate"],
	"Label": ["text"],
	"AnimationPlayer": ["speed_scale"],
	"PathFollow3D": ["progress"],
}

var ignored_autoloads: Array[String] = ["GameSettings", "SaveSystem"]
var ignored_variables: Array[String] = [
	"movable", "camera_movable", "look_dir", "move_dir", "walk_vel", "grav_vel",
	"jump_vel", "jumping", "special_jump", "swinging", "swinging_point",
	"swinging_time", "mouse_captured", "speed", "is_sprinting", "is_squeezing",
	"is_squeeze_hitbox", "curC", "crouched", "hand_travelling", "hand_attached",
	"wire_1_length", "wire_2_length", "is_walking", "hand_normal", "hand_grab_point",
	"glowby_disable_controls", "glowby_enable_controls",
]
var new_game_keep: Array[String] = ["interface", "checkpoint", "saves"]

var force_load_scene: String = ""
var auto_detect_game_checkpoints: bool = true

var replay_signals: bool = true
var record_engine_signals: Array[String] = ["body_entered", "body_exited", "area_entered", "area_exited", "pressed", "toggled"]
var replay_ignore_signals: Array[String] = []
var player_event_signals: Array[String] = ["grabbed", "pulled", "let_go"]
var skip_player_events: bool = true
var event_wait: float = 0.6

var hide_while_loading: bool = true
var mute_while_loading: bool = true
var fast_forward_speed: float = 4.0
var max_settle_time: float = 3.0

var restore_objective_popup: bool = true
var objective_guard_time: float = 120.0

var enemy_scripts: Array[String] = ["monsterAI.gd", "critter_ai.gd"]
var enemy_grace_time: float = 1.5

var wait_for_cutscenes: bool = true
var cutscene_wait_limit: float = 60.0

var wire_left_material := "res://Player/Grabpack/Wire/WireMaterialLeft.tres"
var wire_right_material := "res://Player/Grabpack/Wire/WireMaterialRight.tres"

var custom: Dictionary = {}
var playtime: float = 0.0

var _skip := RefCounted.new()
var _ready_done := false
var _autoloads: Array[String] = []
var _defaults: Dictionary = {}
var _scene: Node = null
var _baseline: Dictionary = {}
var _pending: Dictionary = {}
var _loading := false

var _history: Array = []
var _recording := false
var _replaying := false
var _after_replay := false
var _seen: Array = []
var _expect_self: int = 0
var _counts := {}
var _materials_changed := false
var _frozen: Dictionary = {}
var _freeze_token: int = 0
var _settings_dirty := false
var _setting_defaults: Array = []

var _last_checkpoint: int = 0
var _game_reports := false
var _next_id: int = FIRST_ID
var _saving_id: int = 0
var _fresh_run := false

var _objectives: Array = []
var _last_objective := ""
var _guard_objective := ""
var _guard_until: int = 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	DirAccess.make_dir_recursive_absolute(SAVE_DIR)
	get_tree().node_added.connect(_on_node_added)
	_load_settings()
	await get_tree().process_frame
	for child in get_tree().root.get_children():
		if child == self or child == get_tree().current_scene or child.get_script() == null: continue
		if ignored_autoloads.has(str(child.name)): continue
		_autoloads.append(str(child.name))
	_defaults = _capture_autoloads()
	var progress = _read(SAVE_DIR + PROGRESS_FILE)
	if progress is Dictionary:
		_next_id = maxi(FIRST_ID, int(progress.get("next_id", FIRST_ID)))
	_restore_progress()
	var game := _game()
	if game != null:
		_last_checkpoint = int(game.get("checkpoint"))
		_last_objective = str(game.get("current_objective"))
	_ready_done = true


func _process(delta: float) -> void:
	playtime += delta
	if _settings_dirty:
		_settings_dirty = false
		_save_settings()
	if _ready_done:
		_watch_game_checkpoint()
		_watch_objective()
	var s := get_tree().current_scene
	if s != _scene:
		_scene = s
		_on_scene_changed()


func checkpoint(number: int, title: String = "Checkpoint", icon: Texture2D = null, load_scene: String = "") -> void:
	var game := _game()
	if game != null:
		if number <= int(game.get("checkpoint")): return
		if game.has_method("save_game"):
			game.call("save_game", number, title, icon, load_scene)
			if _game_reports: return
		_last_checkpoint = int(game.get("checkpoint"))
	_save_checkpoint(number, title, icon, load_scene)


func game_checkpoint(number: int, title: String, icon: Texture2D, load_scene: String = "") -> void:
	_game_reports = true
	_last_checkpoint = number
	_save_checkpoint(number, title, icon, load_scene)


func save_game(slot: String = AUTOSAVE, title: String = "", icon: Texture2D = null, load_scene: String = "") -> bool:
	var scene := get_tree().current_scene
	if scene == null or _baseline.is_empty():
		push_warning("SaveSystem: not saved, the level is not ready yet.")
		return false
	if title == "": title = scene.name
	var game := _game()
	var data := {
		"version": SAVE_VERSION,
		"scene": scene.scene_file_path,
		"load_scene": _norm(load_scene),
		"custom": custom,
		"playtime": playtime,
		"autoloads": _capture_autoloads(),
		"world": _capture_world(scene),
		"hands": _capture_hands(),
		"gasmask": _capture_gasmask(),
		"flashlight": _capture_flashlight(),
		"glowby": _capture_glowby(),
		"magnet_cuffs": _capture_magnet_cuffs(),
		"health": _capture_health(),
		"held_hand": _capture_held_hand(),
		"grabpack_state": _capture_grabpack_state(),
		"signals": _history.duplicate(true),
		"objectives": _objectives.duplicate(),
	}
	var meta := {
		"slot": slot,
		"title": title,
		"icon": icon.resource_path if icon != null else "",
		"scene": scene.scene_file_path,
		"scene_name": str(scene.name),
		"time": Time.get_datetime_string_from_system(false, true),
		"unix": Time.get_unix_time_from_system(),
		"playtime": playtime,
		"checkpoint": int(game.get("checkpoint")) if game != null else 0,
		"id": _saving_id,
		"objective": str(game.get("current_objective")) if game != null else "",
	}
	if not _write(SAVE_DIR + slot + ".save", data): return false
	_write(SAVE_DIR + slot + ".meta", meta)
	_save_screenshot(slot)
	game_saved.emit(slot)
	return true


func load_game(slot: String = AUTOSAVE) -> bool:
	slot = _checkpoint_slot_for(slot)
	var data = _read(SAVE_DIR + slot + ".save") if slot != "" else null
	if not data is Dictionary or data.is_empty():
		if slot != "": push_warning("SaveSystem: no save found in slot '%s'." % slot)
		var g := _game()
		if g != null and int(g.get("checkpoint")) >= FIRST_ID: g.set("checkpoint", _last_checkpoint)
		return false
	var target: String = _norm(force_load_scene)
	if target == "": target = data.get("load_scene", "")
	if target == "": target = data.get("scene", "")
	if target == "" or not ResourceLoader.exists(target):
		push_error("SaveSystem: saved level '%s' does not exist anymore." % target)
		return false

	custom = data.get("custom", {})
	playtime = data.get("playtime", 0.0)
	_fresh_run = false
	_pending = data
	_pending["slot"] = slot
	_pending["target"] = target

	get_tree().paused = false
	var game := _game()
	if game != null and game.has_method("load_scene"):
		game.call("load_scene", target)
	else:
		get_tree().change_scene_to_file(target)
	return true


func load_latest() -> bool:
	var saves := list_saves()
	return load_game(saves[0]["slot"]) if not saves.is_empty() else false


func has_save(slot: String = AUTOSAVE) -> bool:
	return FileAccess.file_exists(SAVE_DIR + slot + ".save")


func delete_save(slot: String) -> void:
	for ext in [".save", ".meta", ".png"]:
		DirAccess.remove_absolute(SAVE_DIR + slot + ext)


func list_saves() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var dir := DirAccess.open(SAVE_DIR)
	if dir == null: return out
	for f in dir.get_files():
		if not f.ends_with(".meta"): continue
		var m = _read(SAVE_DIR + f)
		if m is Dictionary: out.append(m)
	out.sort_custom(func(a, b): return a.get("unix", 0.0) > b.get("unix", 0.0))
	return out


func get_icon(slot: String = AUTOSAVE) -> Texture2D:
	var meta = _read(SAVE_DIR + slot + ".meta")
	if meta is Dictionary:
		var p: String = meta.get("icon", "")
		if p != "" and ResourceLoader.exists(p): return load(p) as Texture2D
	return get_screenshot(slot)


func get_screenshot(slot: String = AUTOSAVE) -> Texture2D:
	var path := SAVE_DIR + slot + ".png"
	if not FileAccess.file_exists(path): return null
	var img := Image.load_from_file(path)
	return ImageTexture.create_from_image(img) if img != null else null


func new_game() -> void:
	var game := _game()
	if game != null and game.has_method("reset_checkpoint"): game.call("reset_checkpoint")
	_last_checkpoint = 0
	_reset_for_new_game()


func set_value(key: String, value: Variant) -> void:
	custom[key] = value


func get_value(key: String, default: Variant = null) -> Variant:
	return custom.get(key, default)


func _settings_node() -> Node:
	var s := get_node_or_null("/root/GameSettings")
	if s == null or not (s.get("setting_names") is Array) or not s.has_method("change_setting"): return null
	return s


func _load_settings() -> void:
	var s := _settings_node()
	if s == null: return
	if not s.is_connected("setting_changed", _on_setting_changed):
		s.connect("setting_changed", _on_setting_changed)
	if _setting_defaults.is_empty():
		_setting_defaults = (s.get("setting_values") as Array).duplicate()
		_split_defaults(s)
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_FILE) != OK: return
	var names: Array = s.get("setting_names")
	var values: Array = s.get("setting_values")
	for key in cfg.get_section_keys("settings") if cfg.has_section("settings") else []:
		var i := names.find(key)
		if i < 0: continue
		var value := float(cfg.get_value("settings", key, values[i]))
		if not is_equal_approx(value, float(values[i])): s.call("change_setting", key, value)
	_settings_dirty = false


func _save_settings() -> void:
	var s := _settings_node()
	if s == null: return
	_split_defaults(s)
	var names: Array = s.get("setting_names")
	var values: Array = s.get("setting_values")
	var cfg := ConfigFile.new()
	for i in mini(names.size(), values.size()):
		cfg.set_value("settings", str(names[i]), float(values[i]))
	cfg.save(SETTINGS_FILE)


func _split_defaults(s: Node) -> void:
	if _setting_defaults.is_empty(): return
	var defaults = s.get("default_values")
	if defaults is Array and not is_same(defaults, s.get("setting_values")): return
	var fresh = s.get("default_values").duplicate() if defaults is Array else []
	fresh.assign(_setting_defaults)
	s.set("default_values", fresh)


func _on_setting_changed(_setting: String, _value: float) -> void:
	_settings_dirty = true


func _game() -> Node:
	return get_node_or_null("/root/Game")


func _player() -> Node:
	return get_tree().get_first_node_in_group("Player")


func _save_checkpoint(number: int, title: String, icon: Texture2D, load_scene: String) -> void:
	var id := _next_id
	_next_id += 1
	var game := _game()
	var list = game.get("saves") if game != null else null
	if list is Array and not list.is_empty():
		var e = list.back()
		if e is Array and e.size() >= 4 and int(e[3]) == number: e[3] = id
	_fresh_run = false
	_store_progress()

	if wait_for_cutscenes and _in_cutscene():
		var scene := get_tree().current_scene
		await _wait_cutscene_end()
		if scene != get_tree().current_scene: return

	_saving_id = id
	var ok := save_game(AUTOSAVE, title, icon, load_scene)
	_saving_id = 0
	if not ok: return
	_copy_slot(AUTOSAVE, SAVE_SLOT % id)
	_store_progress()


func _in_cutscene() -> bool:
	if _loading or not _pending.is_empty(): return true
	var player := _player()
	if player != null and (player.get("movable") == false or player.get("camera_movable") == false): return true
	var transition := get_node_or_null("/root/CameraTransition")
	return transition != null and transition.get("transitioning") == true


func _wait_cutscene_end() -> void:
	var start := Time.get_ticks_msec()
	while _in_cutscene() and (Time.get_ticks_msec() - start) / 1000.0 < cutscene_wait_limit:
		await get_tree().process_frame


func _save_screenshot(slot: String) -> void:
	if DisplayServer.get_name() == "headless": return
	var img := get_viewport().get_texture().get_image()
	if img == null: return
	img.resize(320, maxi(1, int(320.0 * img.get_height() / img.get_width())))
	img.save_png(SAVE_DIR + slot + ".png")


func _reset_for_new_game() -> void:
	custom.clear()
	playtime = 0.0
	_pending = {}
	for n in _defaults:
		var node := get_node_or_null("/root/" + str(n))
		if node == null: continue
		for k in _defaults[n]:
			if not new_game_keep.has(str(k)): _set_prop(node, k, _decode(_defaults[n][k]))
	_fresh_run = true
	_objectives.clear()
	_guard_objective = ""
	var game := _game()
	_last_objective = str(game.get("current_objective")) if game != null else ""
	_store_progress()


func _store_progress() -> void:
	var game := _game()
	var list := []
	var saves = game.get("saves") if game != null else null
	if saves is Array:
		for e in saves:
			if not e is Array: continue
			var entry := []
			for x in e:
				var enc = _encode(x, true, true)
				entry.append(null if _is_skip(enc) else enc)
			list.append(entry)
	_write(SAVE_DIR + PROGRESS_FILE, {
		"next_id": _next_id,
		"checkpoint": int(game.get("checkpoint")) if game != null else 0,
		"fresh": _fresh_run,
		"saves": list,
	})


func _restore_progress() -> void:
	var game := _game()
	if game == null or int(game.get("checkpoint")) != 0: return
	var main := _norm(str(ProjectSettings.get_setting("application/run/main_scene", "")))
	var current := get_tree().current_scene
	if current == null or main == "" or current.scene_file_path != main: return
	var saved = _read(SAVE_DIR + PROGRESS_FILE)
	if saved is Dictionary:
		_fresh_run = bool(saved.get("fresh", false))
	else:
		var data = _read(SAVE_DIR + AUTOSAVE + ".save")
		if not data is Dictionary: return
		saved = data.get("autoloads", {}).get("Game", {})
		if not saved is Dictionary: return
	for k in ["checkpoint", "saves"]:
		if saved.has(k): _set_prop(game, k, _decode(saved[k]))


func _checkpoint_slot_for(slot: String) -> String:
	if slot != AUTOSAVE: return slot
	var game := _game()
	if game == null: return slot
	var wanted := int(game.get("checkpoint"))
	if wanted <= 0:
		return "" if _fresh_run else slot
	var meta = _read(SAVE_DIR + AUTOSAVE + ".meta")
	var auto_id := int(meta.get("id", 0)) if meta is Dictionary else 0
	var auto_cp := int(meta.get("checkpoint", -1)) if meta is Dictionary else -1
	var pick := ""
	if wanted >= FIRST_ID:
		if wanted == auto_id: return slot
		pick = SAVE_SLOT % wanted
	else:
		if wanted == auto_cp and not _fresh_run: return slot
		pick = CHECKPOINT_SLOT % wanted
	if not has_save(pick):
		push_warning("SaveSystem: save '%s' is missing, loading the autosave instead." % pick)
		return "" if _fresh_run else slot
	_copy_slot(pick, AUTOSAVE)
	return AUTOSAVE


func _copy_slot(from: String, to: String) -> void:
	if from == to: return
	for ext in [".save", ".png"]:
		if FileAccess.file_exists(SAVE_DIR + from + ext):
			DirAccess.copy_absolute(SAVE_DIR + from + ext, SAVE_DIR + to + ext)
		else:
			DirAccess.remove_absolute(SAVE_DIR + to + ext)
	var meta = _read(SAVE_DIR + from + ".meta")
	if meta is Dictionary:
		meta["slot"] = to
		if to == AUTOSAVE: meta["unix"] = Time.get_unix_time_from_system()
		_write(SAVE_DIR + to + ".meta", meta)


func _on_scene_changed() -> void:
	_baseline.clear()
	_recording = false
	_history.clear()
	_counts.clear()
	var scene := _scene
	if scene == null: return
	await get_tree().process_frame
	await get_tree().process_frame
	if scene != get_tree().current_scene: return

	_take_baseline(scene)
	_hook_tree(scene)

	if not _pending.is_empty() and _pending.get("target", "") != scene.scene_file_path:
		_pending = {}
	if _pending.is_empty():
		_recording = true
	else:
		var data := _pending
		_pending = {}
		_apply(data, scene)


func _watch_game_checkpoint() -> void:
	var game := _game()
	if game == null: return
	var cp := int(game.get("checkpoint"))
	if cp == _last_checkpoint: return
	var was := _last_checkpoint
	_last_checkpoint = cp
	if cp == 0 and was > 0 and _pending.is_empty():
		_reset_for_new_game()
		return
	if not auto_detect_game_checkpoints or _game_reports: return
	if cp < was or _baseline.is_empty() or not _pending.is_empty(): return
	var title := "Checkpoint %d" % cp
	var icon: Texture2D = null
	var saves = game.get("saves")
	if saves is Array and not saves.is_empty():
		var e = saves.back()
		if e is Array and e.size() >= 4:
			title = str(e[0])
			if e[2] is Texture2D: icon = e[2]
	_save_checkpoint(cp, title, icon, "")


func _watch_objective() -> void:
	var game := _game()
	if game == null: return
	var obj := str(game.get("current_objective"))
	if obj == _last_objective: return
	_last_objective = obj
	if _loading or not _pending.is_empty(): return
	if _guard_objective != "":
		if Time.get_ticks_msec() > _guard_until:
			_guard_objective = ""
		elif obj != _guard_objective and _objectives.has(obj):
			_set_objective(_guard_objective, true)
			return
		elif _is_real_objective(obj) and not _objectives.has(obj):
			_guard_objective = ""
	if _is_real_objective(obj) and (_objectives.is_empty() or _objectives.back() != obj):
		_objectives.append(obj)


func _set_objective(obj: String, show: bool) -> void:
	var game := _game()
	if game == null: return
	var hud = game.get("hud")
	if show and hud != null and is_instance_valid(hud) and game.has_method("set_objective"):
		game.call("set_objective", obj)
	else:
		game.set("current_objective", obj)
	_last_objective = obj


func _is_real_objective(obj: String) -> bool:
	return obj != "" and obj != "none"


func _take_baseline(scene: Node) -> void:
	var player := _player()
	var list: Array = []
	_gather(scene, scene, player, list, [], false)
	for n in list:
		var hashes := {}
		var props := _collect(n, player)
		for k in props: hashes[k] = hash(props[k])
		_baseline[_path(scene, n)] = hashes


func _capture_autoloads() -> Dictionary:
	var out := {}
	for n in _autoloads:
		var node := get_node_or_null("/root/" + n)
		if node == null: continue
		var d := {}
		_collect_script(node, d, true)
		if not d.is_empty(): out[n] = d
	return out


func _capture_world(scene: Node) -> Dictionary:
	var player := _player()
	var list: Array = []
	var spawn_nodes: Array = []
	_gather(scene, scene, player, list, spawn_nodes, true)

	var changed_nodes := {}
	var present := {}
	for n in list:
		var path := _path(scene, n)
		present[path] = true
		var base: Dictionary = _baseline.get(path, {})
		var changed := {}
		var props := _collect(n, player)
		for k in props:
			if not base.has(k) or base[k] != hash(props[k]): changed[k] = props[k]
		if not changed.is_empty(): changed_nodes[path] = changed

	var missing := {}
	var player_path := _path(scene, player) if player != null else "<none>"
	for path in _baseline:
		if present.has(path) or path == ".": continue
		if path == player_path or path.begins_with(player_path + "/"): continue
		missing[path] = true
	var removed: Array = []
	for path in missing:
		var parent: String = path.get_base_dir()
		if parent == "" or not missing.has(parent): removed.append(path)

	var spawned: Array = []
	for n in spawn_nodes:
		var sub: Array = []
		_gather(n, n, player, sub, [], false)
		var props := {}
		for s in sub:
			var p := _collect(s, player)
			if not p.is_empty(): props[_path(n, s)] = p
		spawned.append({
			"scene": n.scene_file_path,
			"parent": _path(scene, n.get_parent()),
			"name": str(n.name),
			"props": props,
		})

	return {"nodes": changed_nodes, "removed": removed, "spawned": spawned}


func _gather(node: Node, scene: Node, player: Node, list: Array, spawned: Array, diffing: bool) -> void:
	list.append(node)
	for child in node.get_children():
		if child.is_in_group(IGNORE_GROUP) or child.is_queued_for_deletion(): continue
		if diffing and not _baseline.has(_path(scene, child)):
			if not _in_player(node, player) and _can_respawn(child): spawned.append(child)
			continue
		_gather(child, scene, player, list, spawned, diffing)


func _can_respawn(n: Node) -> bool:
	if n.scene_file_path == "": return false
	return not (n is Control or n is CanvasLayer or n is GPUParticles3D
			or n is CPUParticles3D or n is AudioStreamPlayer3D)


func _collect(node: Node, player: Node) -> Dictionary:
	var out := {}
	if _in_player(node, player):
		if node == player or (node.get_parent() == player and node.name == &"Neck"):
			out["transform"] = node.get("transform")
	else:
		for cls in ENGINE_PROPS:
			if node.is_class(cls):
				for p in ENGINE_PROPS[cls]: out[p] = node.get(p)
		if node is AnimationPlayer:
			var ap := node as AnimationPlayer
			out["__anim"] = {
				"a": ap.assigned_animation,
				"c": ap.current_animation,
				"p": ap.current_animation_position if ap.current_animation != "" else 0.0,
				"playing": ap.is_playing(),
			}
		elif node is Timer:
			var t := node as Timer
			out["__timer"] = {"left": t.time_left, "stopped": t.is_stopped()}
		elif node is AudioStreamPlayer3D or node is AudioStreamPlayer:
			if node.get("stream") != null:
				out["__audio"] = {"playing": node.get("playing"), "pos": node.call("get_playback_position")}
		elif node is MeshInstance3D:
			var mats := _collect_materials(node as MeshInstance3D)
			if not mats.is_empty(): out["__mat"] = mats
		if not (node is AnimationPlayer or node is AnimationTree or node is Timer):
			out["__proc"] = [node.is_processing(), node.is_physics_processing()]
		var groups := []
		for g in node.get_groups():
			if not str(g).begins_with("_"): groups.append(str(g))
		groups.sort()
		out["__groups"] = groups
	if node.get_script() != null: _collect_script(node, out)
	return out


func _collect_script(node: Node, out: Dictionary, lenient: bool = false) -> void:
	for p in node.get_property_list():
		if not (p.usage & PROPERTY_USAGE_SCRIPT_VARIABLE): continue
		var pname: String = p.name
		if ignored_variables.has(pname): continue
		var raw = node.get(pname)
		if (raw is Array or raw is Dictionary) and raw.size() > MAX_ELEMENTS: continue
		var enc = _encode(raw, lenient)
		if _is_skip(enc):
			if lenient and (raw is Array or raw is Dictionary):
				push_warning("SaveSystem: %s.%s could not be saved (it holds nodes or other objects)." % [node.name, pname])
			continue
		out[pname] = enc


func _collect_materials(mi: MeshInstance3D) -> Array:
	var out := []
	var has_override := mi.material_override != null
	for i in (1 if has_override else mi.get_surface_override_material_count()):
		var mat: Material = mi.material_override if has_override else mi.get_active_material(i)
		var d := {}
		if mat is BaseMaterial3D:
			for k in ["albedo_color", "emission_enabled", "emission", "emission_energy_multiplier"]:
				d[k] = mat.get(k)
		elif mat is ShaderMaterial and (mat as ShaderMaterial).shader != null:
			var sm := mat as ShaderMaterial
			for u in sm.shader.get_shader_uniform_list():
				var enc = _encode(sm.get_shader_parameter(u.name))
				if not _is_skip(enc): d["shader:" + str(u.name)] = enc
		if not d.is_empty(): out.append({"i": i, "o": has_override, "m": d})
	return out


func _apply(data: Dictionary, scene: Node) -> void:
	_loading = true
	_guard_objective = ""
	var game := _game()
	var autoloads: Dictionary = data.get("autoloads", {})
	_release_enemies()
	_freeze_token += 1
	_freeze_enemies(scene)
	_restore_autoloads(autoloads)
	_restore_player(data)
	if game != null: _last_checkpoint = int(game.get("checkpoint"))
	var same_level: bool = data.get("scene", "") == scene.scene_file_path
	var world: Dictionary = data.get("world", {}) if same_level else {}
	var events: Array = data.get("signals", []) if same_level else []

	var covered: bool = replay_signals and not events.is_empty()
	var cover: CanvasLayer = null
	var bus := AudioServer.get_bus_index("Master")
	var was_muted := AudioServer.is_bus_mute(bus)
	if covered:
		if hide_while_loading: cover = _make_cover()
		if mute_while_loading: AudioServer.set_bus_mute(bus, true)
		var prev_scale := Engine.time_scale
		Engine.time_scale = maxf(1.0, fast_forward_speed)
		await _replay(events, scene)
		await _wait_settled(scene)
		Engine.time_scale = prev_scale
		if not _alive(scene):
			_abort_apply(cover, bus, was_muted)
			return
		_stop_sounds(scene)
		_after_replay = true
	_history = events.duplicate(true)

	_restore_autoloads(autoloads)
	_restore_player(data)
	if game != null: _last_checkpoint = int(game.get("checkpoint"))
	var saved_objective := str(game.get("current_objective")) if game != null else "none"
	_objectives = data.get("objectives", []).duplicate()
	if _objectives.is_empty() and _is_real_objective(saved_objective): _objectives = [saved_objective]

	for path in world.get("removed", []):
		var n := scene.get_node_or_null(NodePath(path))
		if n != null and n != scene: n.queue_free()
	for s in world.get("spawned", []):
		_respawn(s, scene)
	var nodes: Dictionary = world.get("nodes", {})
	for path in nodes:
		var n := scene.get_node_or_null(NodePath(path))
		if n != null: _apply_props(n, nodes[path])

	var player := _player()
	if player is CharacterBody3D: player.set("velocity", Vector3.ZERO)
	_settle_enemies(scene, nodes)
	if _materials_changed:
		_materials_changed = false
		for ap in scene.find_children("*", "AnimationPlayer", true, false):
			if not _in_player(ap, player): (ap as AnimationPlayer).clear_caches()

	await get_tree().process_frame
	if not _alive(scene):
		_abort_apply(cover, bus, was_muted)
		return
	for h in get_tree().root.find_children("*", "Node3D", true, false):
		if _is_charge_hand(h): _sync_charge_lights(h)

	if covered:
		await get_tree().create_timer(0.6, true, false, true).timeout
		if not _alive(scene):
			_abort_apply(cover, bus, was_muted)
			return
		var keep := {}
		for path in nodes:
			if nodes[path].has("__audio") and nodes[path]["__audio"].get("playing", false): keep[path] = true
		_stop_sounds(scene, keep)
		_after_replay = false
		AudioServer.set_bus_mute(bus, was_muted)
		if cover != null:
			var tw := create_tween()
			tw.tween_property(cover.get_child(0), "color:a", 0.0, 0.3)
			await tw.finished
			cover.queue_free()

	if _is_real_objective(saved_objective): _set_objective(saved_objective, restore_objective_popup)
	_release_enemies_later()
	await get_tree().create_timer(0.5).timeout
	_loading = false
	if not _alive(scene): return
	if game != null and _is_real_objective(saved_objective) \
			and str(game.get("current_objective")) != saved_objective:
		_set_objective(saved_objective, true)
	_last_objective = str(game.get("current_objective")) if game != null else ""
	if _is_real_objective(_last_objective):
		_guard_objective = _last_objective
		_guard_until = Time.get_ticks_msec() + int(objective_guard_time * 1000.0)
	_recording = true
	_store_progress()
	game_loaded.emit(data.get("slot", AUTOSAVE))


func _alive(scene) -> bool:
	return is_instance_valid(scene) and scene.is_inside_tree() and scene == get_tree().current_scene


func _abort_apply(cover: CanvasLayer, bus: int, was_muted: bool) -> void:
	_loading = false
	_replaying = false
	_after_replay = false
	AudioServer.set_bus_mute(bus, was_muted)
	if cover != null and is_instance_valid(cover): cover.queue_free()
	_release_enemies()


func _restore_player(data: Dictionary) -> void:
	_restore_hands(data.get("hands", {}))
	_restore_held_hand(data.get("held_hand", {}))
	_restore_gasmask(data.get("gasmask", {}))
	_restore_flashlight(data.get("flashlight", {}))
	_restore_glowby(data.get("glowby", {}))
	_restore_magnet_cuffs(data.get("magnet_cuffs", {}))
	_restore_health(data.get("health", {}))
	_restore_grabpack_state(data.get("grabpack_state", {}))


func _is_enemy(n: Node) -> bool:
	var s: Script = n.get_script()
	return s != null and enemy_scripts.has(s.resource_path.get_file())


func _freeze_enemy(n: Node) -> void:
	if not _loading or not is_instance_valid(n) or _frozen.has(n): return
	_frozen[n] = n.is_physics_processing()
	n.set_physics_process(false)
	if n is CharacterBody3D: (n as CharacterBody3D).velocity = Vector3.ZERO


func _freeze_enemies(scene: Node) -> void:
	for n in scene.find_children("*", "", true, false):
		if _is_enemy(n): _freeze_enemy(n)


func _settle_enemies(scene: Node, nodes: Dictionary) -> void:
	for n in _frozen.keys():
		if not is_instance_valid(n): continue
		var props: Dictionary = nodes.get(_path(scene, n), {})
		if props.has("__proc"): _frozen[n] = bool(props["__proc"][1])
		n.set_physics_process(false)
		if n is CharacterBody3D: (n as CharacterBody3D).velocity = Vector3.ZERO
		_resync_monster(n)


func _release_enemies_later() -> void:
	var token := _freeze_token
	await get_tree().create_timer(enemy_grace_time, true, false, true).timeout
	if token == _freeze_token: _release_enemies()


func _release_enemies() -> void:
	for n in _frozen.keys():
		if is_instance_valid(n): n.set_physics_process(_frozen[n])
	_frozen.clear()


func _resync_monster(n: Node) -> void:
	if not (n.has_method("set_action") and "current_action" in n and "current_state" in n): return
	var consts: Dictionary = n.get_script().get_script_constant_map()
	var states: Dictionary = consts.get("states", {})
	var actions: Dictionary = consts.get("actions", {})
	if actions.is_empty() or states.is_empty(): return
	var state := int(n.get("current_state"))
	if state == int(states.get("disabled", 0)): return
	var action := int(n.get("current_action"))
	if action == int(actions.get("jumpscare", -1)):
		var fallback: int = states.get("roaming", 0) if n.get("roaming_ai_marks") != null else states.get("disabled", 0)
		if n.has_method("set_state"): n.call("set_state", fallback)
		return
	if action == int(actions.get("taunt", -1)):
		var walk := int(n.get("chase_move_action")) == int(consts.get("path_follow_state", {}).get("walk", -1))
		action = int(actions.get("walk", 1)) if walk else int(actions.get("run", 2))
	n.call("set_action", action)


func _capture_held_hand() -> Dictionary:
	var right_hand: Node = _hand_nodes()[1]
	if right_hand == null: return {}
	var hand = right_hand.get("current_hand_node")
	if not (hand is Node and is_instance_valid(hand)) or hand.get_script() == null: return {}
	var vars := {}
	_collect_script(hand, vars, true)
	return {"scene": hand.scene_file_path, "vars": vars}


func _restore_held_hand(d: Dictionary) -> void:
	if d.is_empty(): return
	var right_hand: Node = _hand_nodes()[1]
	if right_hand == null: return
	var hand = right_hand.get("current_hand_node")
	if not (hand is Node and is_instance_valid(hand)) or hand.scene_file_path != d.get("scene", ""): return
	var vars: Dictionary = d.get("vars", {})
	for k in vars: _set_prop(hand, k, _decode(vars[k]))

	if "flares_count" in hand and "max_flares" in hand:
		var count := int(hand.get("flares_count"))
		var label = hand.get("counter")
		if label != null and is_instance_valid(label): label.set("text", str(count))
		var anim = hand.get("flare_counter")
		if anim is AnimatedSprite2D or anim is AnimatedSprite3D:
			anim.visible = count < int(hand.get("max_flares"))
			if anim.visible: anim.play("Recharge")

	if hand.has_method("set_power") and "remaining_power" in hand:
		var left := float(vars.get("remaining_power", 0.0))
		var on := bool(vars.get("powered", false)) and left > 0.0
		hand.call("set_power", on)
		hand.set("remaining_power", left if on else 0.0)

	if hand.has_method("on_game_loaded"): hand.call("on_game_loaded")


func _capture_grabpack_state() -> Dictionary:
	var nodes := _hand_nodes()
	var grabpack: Node = nodes[0]
	var right_hand: Node = nodes[1]
	var out := {}
	if grabpack != null:
		out["wire_powered"] = bool(grabpack.get("wire_powered"))
		out["lowered"] = bool(grabpack.get("grabpack_lowered"))
	if right_hand != null and right_hand.get("disabled") != null:
		out["right_disabled"] = bool(right_hand.get("disabled"))
	out["wire_left"] = _wire_power_path(wire_left_material)
	out["wire_right"] = _wire_power_path(wire_right_material)
	return out


func _wire_power_path(material_path: String) -> String:
	if not ResourceLoader.exists(material_path): return ""
	var mat := load(material_path) as Material
	if mat == null or mat.next_pass == null: return ""
	return mat.next_pass.resource_path if not "::" in mat.next_pass.resource_path else ""


func _set_wire_power(material_path: String, power_path: String) -> void:
	if not ResourceLoader.exists(material_path): return
	var mat := load(material_path) as Material
	if mat == null: return
	mat.next_pass = load(power_path) as Material if power_path != "" and ResourceLoader.exists(power_path) else null


func _restore_grabpack_state(d: Dictionary) -> void:
	if d.is_empty(): return
	var nodes := _hand_nodes()
	var grabpack: Node = nodes[0]
	var right_hand: Node = nodes[1]

	_set_wire_power(wire_left_material, d.get("wire_left", ""))
	_set_wire_power(wire_right_material, d.get("wire_right", ""))
	if grabpack != null: grabpack.set("wire_powered", d.get("wire_powered", false))

	if right_hand != null and d.has("right_disabled") and right_hand.get("disabled") != null:
		var want := bool(d["right_disabled"])
		if want != bool(right_hand.get("disabled")):
			right_hand.call("disable_hand" if want else "enable_hand")

	if grabpack == null or not d.has("lowered"): return
	var start := Time.get_ticks_msec()
	while is_instance_valid(grabpack) and Time.get_ticks_msec() - start < 2000 \
			and (Time.get_ticks_msec() - start < 400
			or int(grabpack.get("grabpack_queue")) != int(grabpack.get("current_grabpack"))):
		await get_tree().process_frame
	if not is_instance_valid(grabpack): return
	var lowered := bool(d["lowered"])
	if lowered == bool(grabpack.get("grabpack_lowered")): return
	if lowered:
		grabpack.call("lower_grabpack_no_sound" if grabpack.has_method("lower_grabpack_no_sound") else "lower_grabpack")
	else:
		grabpack.call("raise_grabpack")


func _restore_autoloads(all: Dictionary) -> void:
	for n in all:
		var node := get_node_or_null("/root/" + str(n))
		if node == null: continue
		for k in all[n]:
			if str(n) == "Game" and str(k) == "saves": continue
			_set_prop(node, k, _decode(all[n][k]))


func _hand_nodes() -> Array:
	var player := _player()
	if player == null: return [null, null]
	var grabpack = player.get("grabpack")
	var right_hand = player.get("right_hand")
	if not (grabpack is Node and is_instance_valid(grabpack)): grabpack = null
	if not (right_hand is Node and is_instance_valid(right_hand)): right_hand = null
	return [grabpack, right_hand]


func _capture_hands() -> Dictionary:
	var nodes := _hand_nodes()
	var grabpack: Node = nodes[0]
	var right_hand: Node = nodes[1]
	var out := {}
	if grabpack != null:
		out["grabpack"] = int(grabpack.get("current_grabpack"))
	if right_hand != null and right_hand.get("hands") is Array:
		var scenes := []
		for h in right_hand.get("hands"):
			scenes.append(h.resource_path if h is PackedScene else "")
		out["hands"] = scenes
		out["current"] = int(right_hand.get("current_hand"))
	return out


func _restore_hands(d: Dictionary) -> void:
	if d.is_empty(): return
	var nodes := _hand_nodes()
	var grabpack: Node = nodes[0]
	var right_hand: Node = nodes[1]

	if right_hand != null and d.has("hands") and right_hand.get("hands") is Array:
		var scenes: Array[PackedScene] = []
		for p in d["hands"]:
			if p == "" or not ResourceLoader.exists(p): continue
			var ps := load(p) as PackedScene
			if ps != null: scenes.append(ps)
		if not scenes.is_empty():
			var list: Array = right_hand.get("hands")
			list.clear()
			list.append_array(scenes)
			var idx := clampi(int(d.get("current", 0)), 0, scenes.size() - 1)
			right_hand.set("awaiting_switch", false)
			right_hand.set("hand_queue", idx)
			var cur = right_hand.get("current_hand_node")
			var same: bool = cur is Node and is_instance_valid(cur) \
					and int(right_hand.get("current_hand")) == idx \
					and cur.scene_file_path == scenes[idx].resource_path
			if not same and right_hand.has_method("set_hand"): right_hand.call("set_hand", idx)

	if grabpack != null and d.has("grabpack") and grabpack.has_method("switch_grabpack"):
		var g := int(d["grabpack"])
		if int(grabpack.get("current_grabpack")) != g and int(grabpack.get("grabpack_queue")) != g:
			grabpack.call("switch_grabpack", g)


func _gasmask_node() -> Node:
	var hud := get_tree().get_first_node_in_group("HUD")
	if hud == null: return null
	var mask = hud.get("gas_mask")
	return mask if mask is Node and is_instance_valid(mask) else null


func _capture_gasmask() -> Dictionary:
	var player := _player()
	if player == null or player.get("gasmask") == null: return {}
	var out := {
		"has": bool(player.get("gasmask")),
		"type": int(player.get("gasmask_type")),
		"toggleable": bool(player.get("gasmask_toggleable")),
	}
	var mask := _gasmask_node()
	if mask != null:
		out["equipped"] = bool(mask.get("equipped"))
		out["o2"] = int(mask.get("current_o2"))
	return out


func _restore_gasmask(d: Dictionary) -> void:
	if d.is_empty(): return
	var player := _player()
	if player == null or player.get("gasmask") == null: return
	player.set("gasmask", d.get("has", false))
	player.set("gasmask_type", d.get("type", 0))
	player.set("gasmask_toggleable", d.get("toggleable", false))

	var mask := _gasmask_node()
	if mask == null or not d.has("equipped"): return
	mask.set("current_o2", d.get("o2", 60))
	var label = mask.get("count_label")
	if label is Label: label.text = str(d.get("o2", 60))
	var want: bool = d["equipped"] and d.get("has", false)
	var is_on := bool(mask.get("equipped"))
	if is_on and (not want or int(mask.get("current_mask")) != int(d.get("type", 0))):
		mask.call("unequip_mask_no_sound")
		if not want: return
		await get_tree().create_timer(0.15, true, false, true).timeout
		if not is_instance_valid(mask) or bool(mask.get("equipped")): return
		is_on = false
	if want and not is_on:
		mask.call("equip_mask_no_sound")


func _capture_flashlight() -> Dictionary:
	var player := _player()
	if player == null or player.get("flashlight") == null: return {}
	return {
		"on": bool(player.get("flashlight")),
		"togglable": bool(player.get("flashlight_togglable")),
	}


func _restore_flashlight(d: Dictionary) -> void:
	if d.is_empty(): return
	var player := _player()
	if player == null or player.get("flashlight") == null: return
	var was_on := bool(player.get("flashlight"))
	var on := bool(d.get("on", false))
	player.set("flashlight", on)
	player.set("flashlight_togglable", d.get("togglable", false))
	var light := player.get_node_or_null("Neck/Camera3D/Flashlight") as Node3D
	if light != null: light.visible = on

	var grabpack: Node = _hand_nodes()[0]
	if grabpack == null: return
	var waited := 0
	while is_instance_valid(grabpack) and waited < 120 \
			and (int(grabpack.get("grabpack_queue")) != int(grabpack.get("current_grabpack"))
			or grabpack.get("pack_bone_data_node") == null):
		await get_tree().process_frame
		waited += 1
	if not is_instance_valid(grabpack) or not is_instance_valid(player): return
	if bool(player.get("flashlight")) != on: return
	var data = grabpack.get("pack_bone_data_node")
	var pack = grabpack.get("current_grabpack_node")
	if not (data is Node and is_instance_valid(data) and bool(data.get("use_flashlight_animation"))): return
	if not (pack is Node and is_instance_valid(pack)): return
	var ap := pack.get_node_or_null("AnimationPlayer") as AnimationPlayer
	var anim := "flashlight_on" if on else "flashlight_off"
	if ap == null or not ap.has_animation(anim): return
	if not on and not was_on and ap.assigned_animation != "flashlight_on": return
	ap.play(anim)
	ap.seek(ap.get_animation(anim).length, true)


func _glowby_nodes(player: Node) -> Array:
	var out := []
	for n in player.find_children("*", "Node3D", true, false):
		if n.get_script() != null and "flashlight_var" in n and "blacklight_var" in n \
				and "current_face" in n and n.has_method("idle"):
			out.append(n)
	return out


func _capture_glowby() -> Dictionary:
	var player := _player()
	if player == null or player.get("start_with_glowby") == null: return {}
	var out := {
		"has": bool(player.get("start_with_glowby")),
		"collected": bool(player.get("glowby_collected")),
		"can_notify": bool(player.get("glowby_can_notify")),
	}
	var nodes := _glowby_nodes(player)
	if nodes.is_empty(): return out
	var g: Node = nodes[0]
	for n in nodes:
		if n.is_visible_in_tree():
			g = n
			break
	out["face"] = int(g.get("current_face"))
	out["flashlight"] = bool(g.get("flashlight_var"))
	out["blacklight"] = bool(g.get("blacklight_var"))
	out["controls_off"] = bool(g.get("disable_controls"))
	return out


func _restore_glowby(d: Dictionary) -> void:
	if d.is_empty(): return
	var player := _player()
	if player == null or player.get("start_with_glowby") == null: return
	var has := bool(d.get("has", false))
	player.set("glowby_can_notify", d.get("can_notify", true))

	if not has:
		if bool(player.get("start_with_glowby")):
			player.set("start_with_glowby", false)
			player.set("glowby_lose", true)
		return

	var already := bool(player.get("start_with_glowby")) and not bool(player.get("glowby_check"))
	player.set("start_with_glowby", true)
	if not already:
		player.set("glowby_collected", false)
		player.set("glowby_check", true)
		await get_tree().process_frame
		await get_tree().process_frame
		if not is_instance_valid(player): return
	player.set("glowby_collected", d.get("collected", true))
	if not d.has("face"): return

	var grabpack: Node = _hand_nodes()[0]
	var waited := 0
	while grabpack != null and is_instance_valid(grabpack) and waited < 120 \
			and int(grabpack.get("grabpack_queue")) != int(grabpack.get("current_grabpack")):
		await get_tree().process_frame
		waited += 1
	if not is_instance_valid(player): return

	var fl := bool(d.get("flashlight", false))
	var bl := bool(d.get("blacklight", false)) and not fl
	for g in _glowby_nodes(player):
		g.set("current_face", int(d["face"]))
		g.set("flashlight_var", fl)
		g.set("blacklight_var", bl)
		g.set("disable_controls", bool(d.get("controls_off", false)))
		g.call("idle")
	var fl_light = player.get("glowby_flashlight_player")
	var bl_light = player.get("glowby_blacklight_player")
	if fl_light is Node3D: fl_light.visible = fl
	if bl_light is Node3D: bl_light.visible = bl


func _capture_magnet_cuffs() -> Dictionary:
	var player := _player()
	if player == null or player.get("start_with_Magnet_cuffs") == null: return {}
	return {"has": bool(player.get("start_with_Magnet_cuffs"))}


func _restore_magnet_cuffs(d: Dictionary) -> void:
	if d.is_empty(): return
	var player := _player()
	if player == null or player.get("start_with_Magnet_cuffs") == null: return
	var has := bool(d.get("has", false))
	player.set("start_with_Magnet_cuffs", has)
	if not has and bool(player.get("swinging")):
		player.set("swinging", false)


func _damage_node() -> Node:
	var hud := get_tree().get_first_node_in_group("HUD")
	if hud == null: return null
	var node = hud.get("damage")
	if node is Node and is_instance_valid(node) and node.get("current_damage") != null: return node
	return null


func _capture_health() -> Dictionary:
	var node := _damage_node()
	if node == null: return {}
	return {"damage": float(node.get("current_damage"))}


func _restore_health(d: Dictionary) -> void:
	if d.is_empty(): return
	var node := _damage_node()
	if node == null: return
	var dmg := clampf(float(d.get("damage", 0.0)), 0.0, 99.0)
	node.set("current_damage", dmg)
	if node.has_method("update_sprite"): node.call("update_sprite")


func _respawn(s: Dictionary, scene: Node) -> void:
	var file: String = s["scene"]
	var parent := scene.get_node_or_null(NodePath(s["parent"]))
	if parent == null or not ResourceLoader.exists(file): return
	var packed := load(file) as PackedScene
	if packed == null: return
	var saved_tf = s["props"].get(".", {}).get("transform", null)
	if saved_tf is Transform3D:
		for c in parent.get_children():
			if c.scene_file_path == file and c is Node3D \
					and (c as Node3D).transform.origin.distance_to(saved_tf.origin) < 0.05:
				return
	var inst := packed.instantiate()
	inst.name = s["name"]
	parent.add_child(inst)
	for rel in s["props"]:
		var n := inst.get_node_or_null(NodePath(rel))
		if n != null: _apply_props(n, s["props"][rel])


func _apply_props(n: Node, props: Dictionary) -> void:
	for k in props:
		match k:
			"__anim": _apply_anim(n, props[k])
			"__timer": _apply_timer(n, props[k])
			"__audio": _apply_audio(n, props[k])
			"__mat": _apply_materials(n, props[k])
			"__groups": _apply_groups(n, props[k])
			"__proc":
				n.set_process(props[k][0])
				n.set_physics_process(props[k][1])
			_: _set_prop(n, k, _decode(props[k]))
	if n is RigidBody3D and props.has("transform"):
		var rb := n as RigidBody3D
		PhysicsServer3D.body_set_state(rb.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, rb.global_transform)
	if n.has_method("on_game_loaded"): n.call("on_game_loaded")


func _apply_anim(ap: AnimationPlayer, d: Dictionary) -> void:
	var a: String = d.get("a", "")
	if a == "" or not ap.has_animation(a): return
	if _after_replay and ap.assigned_animation != "":
		var looping: bool = ap.get_animation(a).loop_mode != Animation.LOOP_NONE
		if not (looping and d.get("playing", false) and not ap.is_playing()): return
	ap.play(a)
	if d.get("c", "") == "":
		ap.seek(ap.get_animation(a).length, true)
	else:
		ap.seek(d.get("p", 0.0), true)
		if not d.get("playing", false): ap.pause()


func _apply_timer(t: Timer, d: Dictionary) -> void:
	if d.get("stopped", true): t.stop()
	elif d.get("left", 0.0) > 0.0: t.start(d["left"])


func _apply_audio(n: Node, d: Dictionary) -> void:
	if n.get("stream") == null: return
	if d.get("playing", false): n.call("play", d.get("pos", 0.0))
	else: n.call("stop")


func _apply_groups(n: Node, saved: Array) -> void:
	for g in saved:
		if not n.is_in_group(g): n.add_to_group(g)
	for g in n.get_groups():
		if not str(g).begins_with("_") and not saved.has(str(g)): n.remove_from_group(g)


func _apply_materials(n: Node, list: Array) -> void:
	var mi := n as MeshInstance3D
	if mi == null: return
	for e in list:
		var cur: Material = mi.material_override if e["o"] else mi.get_active_material(e["i"])
		if cur == null: continue
		var mat := cur.duplicate() as Material
		for k in e["m"]:
			if str(k).begins_with("shader:"):
				if mat is ShaderMaterial: (mat as ShaderMaterial).set_shader_parameter(str(k).substr(7), _decode(e["m"][k]))
			else:
				mat.set(k, e["m"][k])
		if e["o"]: mi.material_override = mat
		else: mi.set_surface_override_material(e["i"], mat)
		_materials_changed = true


func _is_charge_hand(n: Node) -> bool:
	return n.get_script() != null and "charged_color" in n and "empty_color" in n \
			and n.has_node("Skeleton3DE/charge1")


func _sync_charge_lights(hand: Node) -> void:
	if not is_instance_valid(hand): return
	var game := _game()
	if game == null or game.get("omni_charges") == null: return
	var total := 0
	while hand.has_node("Skeleton3DE/charge%d" % (total + 1)): total += 1
	var lit := int(game.get("omni_charges"))
	for k in range(1, total + 1):
		var mesh := hand.get_node("Skeleton3DE/charge%d" % k) as MeshInstance3D
		if mesh == null: continue
		var mat := mesh.get_surface_override_material(0) as StandardMaterial3D
		if mat == null: continue
		mat.albedo_color = hand.get("charged_color") if k > total - lit else hand.get("empty_color")


func _on_node_added(node: Node) -> void:
	if _is_charge_hand(node): _sync_charge_lights.call_deferred(node)
	if _loading and _is_enemy(node): _freeze_enemy.call_deferred(node)
	if not (_recording or _replaying): return
	var scene := get_tree().current_scene
	if scene != null and scene.is_ancestor_of(node): _hook_node(node)


func _hook_tree(scene: Node) -> void:
	var list: Array = []
	_gather(scene, scene, null, list, [], false)
	for n in list: _hook_node(n)


func _hook_node(n: Node) -> void:
	var engine_node := n is Area3D or n is Area2D or n is BaseButton
	if n.get_script() == null and not engine_node: return
	if n.has_meta("_ss_hooked") or n.is_in_group(IGNORE_GROUP) or n.is_in_group(NO_REPLAY_GROUP): return
	if _in_player(n, _player()): return

	var names := {}
	var s: Script = n.get_script()
	if s != null:
		var script_sigs := {}
		while s != null:
			for sg in s.get_script_signal_list(): script_sigs[sg["name"]] = true
			s = s.get_base_script()
		for sg in n.get_signal_list():
			if script_sigs.has(sg["name"]): names[sg["name"]] = [sg["args"].size(), false]
	if engine_node:
		for sg in n.get_signal_list():
			if record_engine_signals.has(sg["name"]) and not names.has(sg["name"]) \
					and n.get_signal_connection_list(sg["name"]).size() > 0:
				names[sg["name"]] = [sg["args"].size(), true]
	if names.is_empty(): return

	n.set_meta("_ss_hooked", true)
	for sname in names:
		var cb := _make_callback(n, str(sname), names[sname][0], names[sname][1])
		if cb.is_valid(): n.connect(sname, cb)


func _make_callback(n: Node, sname: String, argc: int, engine: bool) -> Callable:
	match argc:
		0: return func(): _on_signal(n, sname, [], engine)
		1: return func(a): _on_signal(n, sname, [a], engine)
		2: return func(a, b): _on_signal(n, sname, [a, b], engine)
		3: return func(a, b, c): _on_signal(n, sname, [a, b, c], engine)
		4: return func(a, b, c, d): _on_signal(n, sname, [a, b, c, d], engine)
		5: return func(a, b, c, d, e): _on_signal(n, sname, [a, b, c, d, e], engine)
		6: return func(a, b, c, d, e, f): _on_signal(n, sname, [a, b, c, d, e, f], engine)
	return Callable()


func _on_signal(n: Node, sname: String, args: Array, engine: bool) -> void:
	if not (_recording or _replaying) or not is_instance_valid(n): return
	if replay_ignore_signals.has(sname) or _is_player_event(n, sname): return
	var scene := get_tree().current_scene
	if scene == null or not (n == scene or scene.is_ancestor_of(n)): return
	var enc := []
	for a in args:
		var e = _encode_arg(a, engine)
		if _is_skip(e): return
		enc.append(e)
	var ev := {"n": _path(scene, n), "s": sname, "a": enc}
	var h := hash(ev)
	if _replaying:
		if h == _expect_self: _expect_self = 0
		else: _seen.append(h)
		return
	var key: String = str(ev["n"]) + "." + sname
	_counts[key] = int(_counts.get(key, 0)) + 1
	if _counts[key] > MAX_PER_SIGNAL: return
	if not _history.is_empty() and hash(_history.back()) == h: return
	_history.append(ev)
	if _history.size() > MAX_EVENTS: _history.pop_front()


func _is_player_event(n: Node, sname: String) -> bool:
	if not skip_player_events or not player_event_signals.has(sname): return false
	var s: Script = n.get_script()
	while s != null:
		if s.get_global_name() == &"HandGrab": return true
		s = s.get_base_script()
	return false


func _encode_arg(a: Variant, engine: bool) -> Variant:
	if a is Node:
		if not is_instance_valid(a) or not a.is_inside_tree(): return _skip
		if skip_player_events and _in_player(a, _player()): return _skip
		if engine and a.is_in_group("Player"): return _skip
		return {"__node": str(a.get_path())}
	return _encode(a)


func _decode_arg(a: Variant) -> Variant:
	if typeof(a) == TYPE_DICTIONARY and a.size() == 1 and a.has("__node"):
		return get_node_or_null(NodePath(a["__node"]))
	return _decode(a)


func _replay(events: Array, scene: Node) -> void:
	_replaying = true
	_seen.clear()
	var player := _player()
	for ev in events:
		if not _alive(scene): break
		var h := hash(ev)
		if _seen.has(h):
			_seen.erase(h)
			continue
		var n := scene.get_node_or_null(NodePath(ev["n"]))
		if n == null or not n.has_signal(ev["s"]) or _is_player_event(n, str(ev["s"])): continue
		var args := []
		var ok := true
		for a in ev["a"]:
			var v = _decode_arg(a)
			if (v == null and typeof(a) == TYPE_DICTIONARY and a.has("__node")) \
					or (skip_player_events and v is Node and _in_player(v, player)):
				ok = false
				break
			args.append(v)
		if not ok: continue
		_expect_self = h
		n.callv("emit_signal", [ev["s"]] + args)
		_expect_self = 0
		if events.size() <= 40: await _wait_settled(scene, event_wait)
		else: await get_tree().process_frame
	_replaying = false


func _wait_settled(scene, min_wait: float = 0.3) -> void:
	var start := Time.get_ticks_msec()
	await get_tree().create_timer(min_wait, true, false, true).timeout
	var player := _player()
	while (Time.get_ticks_msec() - start) / 1000.0 < max_settle_time:
		if not _alive(scene): return
		var busy := false
		for ap in scene.find_children("*", "AnimationPlayer", true, false):
			var player_ap := ap as AnimationPlayer
			if _in_player(ap, player) or not player_ap.is_playing(): continue
			var anim := player_ap.get_animation(player_ap.current_animation)
			if anim != null and anim.loop_mode == Animation.LOOP_NONE: busy = true
		if not busy: break
		await get_tree().process_frame


func _stop_sounds(scene: Node, keep: Dictionary = {}) -> void:
	var player := _player()
	for cls in ["AudioStreamPlayer3D", "AudioStreamPlayer"]:
		for a in scene.find_children("*", cls, true, false):
			if _in_player(a, player) or keep.has(_path(scene, a)): continue
			if a.get("playing"): a.call("stop")


func _make_cover() -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.layer = 128
	layer.process_mode = Node.PROCESS_MODE_ALWAYS
	var rect := ColorRect.new()
	rect.color = Color.BLACK
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(rect)
	get_tree().root.add_child(layer)
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return layer


func _set_prop(node: Object, prop: String, value: Variant) -> void:
	var cur = node.get(prop)
	if typeof(cur) == TYPE_ARRAY and typeof(value) == TYPE_ARRAY:
		cur.clear()
		for e in value: cur.append(e)
	elif typeof(cur) == TYPE_DICTIONARY and typeof(value) == TYPE_DICTIONARY:
		cur.clear()
		cur.merge(value)
	else:
		node.set(prop, value)


func _norm(p: String) -> String:
	return ResourceUID.ensure_path(p) if p.begins_with("uid://") else p


func _path(scene: Node, n: Node) -> String:
	return str(scene.get_path_to(n))


func _in_player(n: Node, player: Node) -> bool:
	return player != null and (n == player or player.is_ancestor_of(n))


func _is_skip(v: Variant) -> bool:
	return typeof(v) == TYPE_OBJECT and v == _skip


func _encode(v: Variant, lenient: bool = false, nested: bool = false) -> Variant:
	match typeof(v):
		TYPE_OBJECT:
			if not is_instance_valid(v): return null if (lenient and nested) else _skip
			if v is Resource and v.resource_path != "" and not "::" in v.resource_path:
				return {"__res": v.resource_path}
			if lenient and v is Texture2D:
				var img: Image = (v as Texture2D).get_image()
				if img != null and img.get_width() * img.get_height() <= MAX_ICON_PIXELS:
					img = img.duplicate() as Image
					if img.is_compressed(): img.decompress()
					return {"__img": img.save_png_to_buffer()}
			if lenient and nested and v is Resource: return null
			return _skip
		TYPE_ARRAY:
			var arr := []
			for e in v:
				var x = _encode(e, lenient, true)
				if _is_skip(x): return _skip
				arr.append(x)
			return arr
		TYPE_DICTIONARY:
			var d := {}
			for k in v:
				var x = _encode(v[k], lenient, true)
				if _is_skip(x): return _skip
				d[k] = x
			return d
		TYPE_RID, TYPE_CALLABLE, TYPE_SIGNAL:
			return _skip
	return v


func _decode(v: Variant) -> Variant:
	match typeof(v):
		TYPE_DICTIONARY:
			if v.size() == 1 and v.has("__res"):
				return load(v["__res"]) if ResourceLoader.exists(v["__res"]) else null
			if v.size() == 1 and v.has("__img"):
				var img := Image.new()
				if img.load_png_from_buffer(v["__img"]) != OK: return null
				return ImageTexture.create_from_image(img)
			var d := {}
			for k in v: d[k] = _decode(v[k])
			return d
		TYPE_ARRAY:
			var arr := []
			for e in v: arr.append(_decode(e))
			return arr
	return v


func _write(path: String, data: Variant) -> bool:
	var f := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if f == null:
		push_error("SaveSystem: cannot write '%s' (error %d)." % [path, FileAccess.get_open_error()])
		return false
	f.store_var(data, false)
	f.close()
	DirAccess.rename_absolute(path + ".tmp", path)
	return true


func _read(path: String) -> Variant:
	if not FileAccess.file_exists(path): return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null: return null
	var v = f.get_var(false)
	f.close()
	return v
