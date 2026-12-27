extends RigidBody3D

@onready var omni_light_3d = $OmniLight3D
@onready var impact = $Impact
@onready var gpu_particles_3d_2: GPUParticles3D = $GPUParticles3D2

var frame: float = 0.0
var frame_1: float = 0.0

func _process(delta):
	frame += 1.0 * delta
	if frame > 10:
		queue_free()
	if omni_light_3d.light_energy > 0.0:
		omni_light_3d.light_energy -= 1.0 * delta
	return


func _on_area_3d_body_entered(_body: Node3D) -> void:
	impact.play()
