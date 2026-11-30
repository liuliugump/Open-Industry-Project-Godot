extends Node
## M1-B 冒烟：加载官方示例场景 demo_line.tscn，验证两条闭环。
##
## 阶段一（正常运行）：Simulation.start → 部件运转 → 箱体被皮带输送 → 传感器触发
##   → 软 PLC 上升沿计数 → PLC 回写 BeltSpeed，带速稳定在 0.6 m/s。
## 阶段二（堵转保护）：强制 Sensor1 持续遮挡 > 4s → PLC 判堵塞 → BeltSpeed=0、
##   Running=false，皮带真的停住；遮挡解除后恢复 0.6 m/s。
##
## 运行（无头，只验逻辑）：
##   /tmp/Godot_v4.7-stable_linux.x86_64 --headless --path . res://tests/m1_line_test.tscn
## 运行（带画面与截图）：
##   xvfb-run -a /tmp/Godot_v4.7-stable_linux.x86_64 --path . --resolution 1280x720 \
##     --rendering-method gl_compatibility res://tests/m1_line_test.tscn

const SHOT_DIR := "/workspace/oip_shots"
const DURATION_SEC := 12.0
const SAMPLE_STEP := 0.25

var _demo: Node3D
var _belt: Node3D
var _spawner: Node3D
var _sensor: Node3D
var _comms: Object

var _speed_min: float = 99.0
var _speed_max: float = -1.0
var _speed_last: float = -1.0
var _sensor_hits: int = 0
var _box_max_x: float = -99.0
var _box_count: int = 0
var _plc_count: int = 0
var _comms_error: String = ""
var _shots: int = 0


func _ready() -> void:
	Engine.max_fps = 60
	DirAccess.make_dir_recursive_absolute(SHOT_DIR)
	_comms = Engine.get_singleton("OIPComms") if Engine.has_singleton("OIPComms") else null

	_demo = (load("res://scenes/demo_line.tscn") as PackedScene).instantiate() as Node3D
	_demo.set("auto_start", false)
	add_child(_demo)
	_belt = _demo.get_node("BeltConveyor")
	_spawner = _demo.get_node("BoxSpawner")
	_sensor = _demo.get_node("DiffuseSensor")
	_spawner.set("boxes_per_minute", 60)  # 默认 30/分钟对 12s 冒烟太慢，测试内加速
	_run.call_deferred()


func _run() -> void:
	print("[M1B] 场景就绪：", _demo.describe_state())
	await get_tree().create_timer(0.8).timeout  # 等扩展 watchdog 接线
	Simulation.start()
	print("[M1B] Simulation.start() 后 belt.speed=", _belt.get("speed"), "（场景默认 2.0，待 PLC 改写）")

	var ok_phase1: bool = await _phase_run()
	var ok_phase2: bool = await _phase_jam()
	var ok_clean: bool = _comms_error.is_empty()

	print("[M1B] 汇总 speed[min=%.2f max=%.2f last=%.2f] boxes=%d box_max_x=%.2f sensor_hits=%d plc.Count=%d comms_error='%s'" % [
		_speed_min, _speed_max, _speed_last, _box_count, _box_max_x, _sensor_hits, _plc_count, _comms_error
	])
	print("[M1B] 阶段一(运行闭环)=%s 阶段二(堵转保护)=%s 通信无错=%s" % [ok_phase1, ok_phase2, ok_clean])

	var passed: bool = ok_phase1 and ok_phase2 and ok_clean
	print("M1B_RESULT=", "PASS" if passed else "FAIL", " shots=", _shots)
	get_tree().quit(0 if passed else 1)


func _phase_run() -> bool:
	var t: float = 0.0
	var next_shot_at: float = 3.0
	while t < DURATION_SEC:
		await get_tree().create_timer(SAMPLE_STEP).timeout
		t += SAMPLE_STEP

		var speed: float = float(_belt.get("speed"))
		_speed_last = speed
		_speed_min = minf(_speed_min, speed)
		_speed_max = maxf(_speed_max, speed)

		if bool(_sensor.get("detected")):
			_sensor_hits += 1

		_box_count = 0
		for child: Node in _spawner.get_children():
			if child is Box:
				_box_count += 1
				var rb: Node3D = child.get_node_or_null("RigidBody3D")
				if rb != null:
					_box_max_x = maxf(_box_max_x, rb.global_position.x)

		if _comms != null:
			_plc_count = int(_comms.get_soft_plc_watch("ST").get("Count", 0))
			_comms_error = String(_comms.get_comms_error())

		if t >= next_shot_at and DisplayServer.get_name() != "headless":
			await _capture("m1_line_%02d.png" % (_shots + 1))
			next_shot_at += 4.0

		if int(t * 4) % 8 == 0:
			print("[M1B] t=%.2fs speed=%.2f boxes=%d box_max_x=%.2f sensor=%s plc.Count=%d" % [
				t, speed, _box_count, _box_max_x, bool(_sensor.get("detected")), _plc_count
			])

	var ok_speed: bool = absf(_speed_last - 0.6) <= 0.02
	var ok_boxes: bool = _box_count >= 1 and _box_max_x >= 1.5
	var ok_sensor: bool = _sensor_hits > 0
	var ok_plc: bool = _plc_count >= 1
	print("[M1B] 阶段一判定 PLC→执行器(带速0.6)=%s 部件运转(箱体移动)=%s 传感器触发=%s 传感器→PLC(计数=%d)=%s" % [
		ok_speed, ok_boxes, ok_sensor, _plc_count, ok_plc
	])
	return ok_speed and ok_boxes and ok_sensor and ok_plc


func _phase_jam() -> bool:
	if _comms == null:
		return false
	# 停止供料并清空在途箱体：否则箱体持续穿过传感器，会把强制遮挡写回 false
	_spawner.set("disable", true)
	for child: Node in _spawner.get_children():
		if child is Box:
			child.queue_free()
	await get_tree().create_timer(1.0).timeout  # 让传感器落回无遮挡并完成一次写回

	_comms.write_bit("ST", "Sensor1", true)
	await get_tree().create_timer(4.5).timeout
	var speed_jammed: float = float(_belt.get("speed"))
	var watch: Dictionary = _comms.get_soft_plc_watch("ST")
	if DisplayServer.get_name() != "headless":
		await _capture("m1_line_%02d.png" % (_shots + 1))
	print("[M1B] 堵转 4.5s 后 speed=%.2f Running=%s Block.Q=%s Block.ET=%.2f" % [
		speed_jammed, watch.get("Running", "?"), watch.get("Block.Q", "?"), float(watch.get("Block.ET", 0.0))
	])

	_comms.write_bit("ST", "Sensor1", false)
	await get_tree().create_timer(0.6).timeout
	var speed_recovered: float = float(_belt.get("speed"))
	print("[M1B] 解除遮挡 0.6s 后 speed=%.2f" % speed_recovered)

	var ok: bool = is_zero_approx(speed_jammed) and not bool(watch.get("Running", true)) \
		and absf(speed_recovered - 0.6) <= 0.02
	print("[M1B] 阶段二判定 停带=%s 恢复=%s" % [is_zero_approx(speed_jammed), absf(speed_recovered - 0.6) <= 0.02])
	return ok


func _capture(file_name: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	if img == null:
		return
	img.save_png(SHOT_DIR + "/" + file_name)
	_shots += 1
	print("[M1B] 截图 ", file_name, " ", img.get_width(), "x", img.get_height())
