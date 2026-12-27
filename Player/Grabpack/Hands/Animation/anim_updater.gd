@tool
extends Node3D

@export var wow = false

func _process(delta):
	if wow:
		update_anim()
		wow = false

func update_anim():
	var anim_player = $AnimationPlayer
	if anim_player:
		for animation_name in anim_player.get_animation_list():
			var animation = anim_player.get_animation(animation_name)
			for i in range(animation.get_track_count()):
				var old_path = animation.track_get_path(i)
				if old_path.is_empty():
					continue
				var skelewel: Skeleton3D = get_node("HandScale/Skeleton3D2")
				var new_path = get_new_path(old_path)
				var bone_name = get_bone_hierarchy_path(skelewel, i)
				animation.track_set_path(i, str(new_path,":", bone_name))


func get_new_path(old_path: NodePath) -> NodePath:
	var new_base_path = "HandScale/Skeleton3D2"
	return new_base_path
func get_bone_hierarchy_path(skeleton: Skeleton3D, bone_index: int) -> String:
	var hierarchy = []
	while bone_index != -1:
		hierarchy.insert(0, skeleton.get_bone_name(bone_index))
		bone_index = skeleton.get_bone_parent(bone_index)
	return "/".join(hierarchy)
