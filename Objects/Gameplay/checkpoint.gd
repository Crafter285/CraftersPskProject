extends Node

@export var checkpoint_number: int = 1
@export var save_title: String = "Checkpoint"
@export var save_icon: Texture2D
@export_file("*.tscn") var load_scene: String = ""
@export var only_player: bool = true


func _ready() -> void:
	var area := _find_area()
	if area != null:
		area.body_entered.connect(_on_body_entered)


func _find_area() -> Area3D:
	var me: Node = self
	if me is Area3D: return me as Area3D
	if get_parent() is Area3D: return get_parent() as Area3D
	for c in get_children():
		if c is Area3D: return c as Area3D
	return null


func _on_body_entered(body: Node3D) -> void:
	if only_player and not body.is_in_group("Player"):
		return
	activate()


func activate(_a = null, _b = null, _c = null) -> void:
	var sys := get_node_or_null("/root/SaveSystem")
	if sys == null:
		push_error("Checkpoint: add save_system.gd as an Autoload named SaveSystem (Project Settings > Globals).")
		return
	sys.call("checkpoint", checkpoint_number, save_title, save_icon, load_scene)
