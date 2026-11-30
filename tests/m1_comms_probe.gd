extends SceneTree
## M1-A 探针：验证 oip_comms 扩展在 Linux/4.7 下可加载、可注册标签组、
## 可用内嵌 ST 引擎（oip-plc.js）跑通「写输入 → 扫描 → 读输出」闭环。
## 运行：/tmp/Godot_v4.7-stable_linux.x86_64 --headless --path . --script res://tests/m1_comms_probe.gd
##
## 三条实测约束（本版本内嵌 ST 引擎与扩展线程模型）：
##   1. 不支持 `PROGRAM … END_PROGRAM` 外壳，只接受裸声明段 + 语句体（官方示例同此风格）；
##   2. 时间字面量须小写单位：`T#1s500ms`（`T#1S500MS` 报 expected ':='）；
##   3. 轮询由扩展 watchdog 线程把 `process_frame` 嫁接到 `OIPComms::process`，
##      启动后 ~500ms 才接线；轮询间隔按墙钟计时 —— 等待必须用真实时间，
##      不能只 await 若干帧（headless 不限帧时物理帧远快于墙钟）。

const GROUP := "ST"
const PROGRAM := """VAR_INPUT
  Sensor1 : BOOL;
END_VAR
VAR_OUTPUT
  BeltSpeed : REAL;
  Running : BOOL;
END_VAR
VAR
  T : TON;
END_VAR
T(IN := Sensor1, PT := T#1s500ms);
Running := NOT T.Q;
IF T.Q THEN
  BeltSpeed := 0.0;
ELSE
  BeltSpeed := 1.0;
END_IF;
"""

var _polls: int = 0


func _initialize() -> void:
	Engine.max_fps = 60
	OS.delay_msec(900)  # 等 watchdog 完成 process_frame 接线

	print("[M1A] Engine.has_singleton(OIPComms) = ", Engine.has_singleton("OIPComms"))
	var comms: Object = Engine.get_singleton("OIPComms")
	if comms == null:
		print("M1A_FAIL: OIPComms 单例不存在（GDExtension 未加载）")
		quit(2)
		return
	comms.tag_group_polled.connect(_on_polled)

	comms.clear_tag_groups()
	comms.register_tag_group(GROUP, 50, "soft_plc", "res://oip-plc.js", "", "")
	var ok_sensor: bool = comms.register_tag(GROUP, "Sensor1", comms.TAG_TYPE_BOOL)
	var ok_speed: bool = comms.register_tag(GROUP, "BeltSpeed", comms.TAG_TYPE_FLOAT32)
	var ok_run: bool = comms.register_tag(GROUP, "Running", comms.TAG_TYPE_BOOL)
	print("[M1A] register_tag => Sensor1:%s BeltSpeed:%s Running:%s" % [ok_sensor, ok_speed, ok_run])

	# 先编译一次，拿到语法错误的即时反馈（不依赖轮询线程）
	var err: String = comms.compile_soft_plc(GROUP, PROGRAM)
	print("[M1A] compile_soft_plc => ", "OK" if err.is_empty() else err)
	if not err.is_empty():
		print("M1A_FAIL: ST 编译失败")
		quit(3)
		return

	comms.set_soft_plc_program(GROUP, PROGRAM)
	comms.set_soft_plc_watch_enabled(GROUP, true)
	comms.set_enable_comms(true)
	comms.set_sim_running(true)
	await create_timer(0.4).timeout

	if comms.get_comms_error() != "":
		print("M1A_FAIL: comms_error=", comms.get_comms_error())
		quit(3)
		return
	print("[M1A] 扫描次数=", _polls, " 初始输出 speed=", comms.read_float32(GROUP, "BeltSpeed"))

	# 传感器置位 → 定时器应 1.5s 到点 → 停带
	comms.write_bit(GROUP, "Sensor1", true)
	await create_timer(0.8).timeout
	var speed_mid: float = comms.read_float32(GROUP, "BeltSpeed")
	await create_timer(1.2).timeout
	var speed_blocked: float = comms.read_float32(GROUP, "BeltSpeed")
	var run_blocked: bool = comms.read_bit(GROUP, "Running")
	print("[M1A] 传感器=1 后 0.8s => speed=", speed_mid, "（应仍 1.0，定时器未到）")
	print("[M1A] 传感器=1 后 2.0s => speed=", speed_blocked, " Running=", run_blocked, "（应 0.0 / false）")

	# 传感器复位 → 定时器断开 → 恢复运行
	comms.write_bit(GROUP, "Sensor1", false)
	await create_timer(0.4).timeout
	var speed_clear: float = comms.read_float32(GROUP, "BeltSpeed")
	print("[M1A] 传感器=0 后 0.4s => speed=", speed_clear, "（应 1.0）")

	var passed: bool = is_equal_approx(speed_mid, 1.0) \
		and is_equal_approx(speed_blocked, 0.0) and (not run_blocked) \
		and is_equal_approx(speed_clear, 1.0) and _polls > 10
	print("M1A_RESULT=", "PASS" if passed else "FAIL", " polls=", _polls)
	comms.set_sim_running(false)
	comms.set_enable_comms(false)
	quit(0 if passed else 1)


func _on_polled(_group: String) -> void:
	_polls += 1
