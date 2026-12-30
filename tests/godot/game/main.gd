extends Node2D
# Says what it found, moves a ball, and answers a click or tap with a ring and a tone.
# Started with "-- --frames=N" it quits after N frames; with "--sound" as well it first plays the tone by itself, and says
# what it went out through and how loud it was.

var frames := 0
var last_frame := -1
var listen_until := 0
var loudest := -200.0
var ring := Vector2.ZERO
var ring_age := 9.0
var label := Label.new()
var tone := AudioStreamPlayer.new()
var about := ""

func _ready() -> void:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--frames="):
			last_frame = argument.trim_prefix("--frames=").to_int()
		elif argument == "--sound":
			listen_until = Time.get_ticks_msec() + 2000
	about = "Godot %s | graphics: %s, %s | sound: %s" % [Engine.get_version_info().string,
			ask(RenderingServer, "get_current_rendering_driver_name"), RenderingServer.get_video_adapter_name(),
			ask(AudioServer, "get_driver_name")]
	print("GAME started: ", about)
	print("GAME program: ", OS.get_executable_path())
	label.position = Vector2(16, 12)
	label.size.x = 608
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(label)
	tone.stream = make_tone()
	add_child(tone)
	if listen_until:
		tone.play()

# What a method answers that Godot has only had since 4.4.
func ask(server: Object, method: String) -> String:
	return str(server.call(method)) if server.has_method(method) else "?"

# Half a second of 440 Hz, fading out.
func make_tone() -> AudioStreamWAV:
	var bytes := PackedByteArray()
	for i in 11025:
		var sample := int(sin(i * TAU * 440.0 / 22050.0) * 12000.0 * (1.0 - i / 11025.0))
		bytes.append(sample & 0xFF)
		bytes.append((sample >> 8) & 0xFF)
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = 22050
	wav.data = bytes
	return wav

func _input(event: InputEvent) -> void:
	var button := event as InputEventMouseButton
	if button and button.pressed and button.button_index == MOUSE_BUTTON_LEFT:
		ring = button.position
		ring_age = 0.0
		tone.play()
		print("GAME click at ", button.position)

func _process(delta: float) -> void:
	frames += 1
	ring_age += delta
	label.text = "%s\n%d frames/s. Tap or click for a ring and a tone." % [about, Engine.get_frames_per_second()]
	queue_redraw()
	if listen_until:
		loudest = maxf(loudest, AudioServer.get_bus_peak_volume_left_db(0, 0))
		if Time.get_ticks_msec() < listen_until:
			return
		listen_until = 0
		print("GAME sound: %s, loudest %.1f dB" % [ask(AudioServer, "get_driver_name"), loudest])
	if last_frame >= 0 and frames >= last_frame:
		last_frame = -1
		print("GAME finished after ", frames, " frames")
		get_tree().quit()

func _draw() -> void:
	var size := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.10, 0.12, 0.20))
	draw_circle(Vector2(size.x * (0.5 + 0.4 * sin(Time.get_ticks_msec() / 700.0)), size.y * 0.6), 30.0, Color(0.3, 0.8, 1.0))
	if ring_age < 1.0:
		draw_arc(ring, 20.0 + 80.0 * ring_age, 0.0, TAU, 48, Color(1.0, 1.0, 1.0, 1.0 - ring_age), 4.0)
