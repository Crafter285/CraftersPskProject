extends Node
class_name HandSignalConnector

signal hand_used
signal hand_launched
signal hand_reached_target
signal hand_finished_retract
signal hand_started_retract

func unused():
	emit_signal("hand_used")
	emit_signal("hand_launched")
	emit_signal("hand_reached_target")
	emit_signal("hand_finished_retract")
	emit_signal("hand_started_retract")
