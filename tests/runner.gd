extends Node


func _ready():
	var path: String = OS.get_cmdline_user_args()[0]
	var scenario: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var subject: Script = load("res://" + scenario.source)
	var driver_path: String = "res://" + scenario.driver
	var driver: Script = load(driver_path)

	if !subject or !driver or !subject.can_instantiate() or !driver.can_instantiate():
		get_tree().quit(1)
		return

	var snapshots: Array = driver.new().run(subject, scenario)
	print("RESULT ", JSON.stringify(snapshots, "", true, true))
	get_tree().quit()
