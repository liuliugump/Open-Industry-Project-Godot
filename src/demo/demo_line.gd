@tool
extends Node3D
## DemoLine —— 官方功能基线示例场景（M1）
##
## 场景内容：一条直线皮带输送机 + 箱体生成器 + 漫反射光电传感器，
## 由内嵌软 PLC（oip-plc.js，tag group "ST"）闭环控制。
##
## 链路：BoxSpawner 落箱 → 皮带以 PLC 下发的 BeltSpeed 输送 → 传感器遮挡
##      → 写 Sensor1 → PLC 上升沿计数 / 堵塞保护 → 回写 BeltSpeed、Running
##      → 皮带调速或停带。
##
## 自举说明：
##   - 上游的标签组配置存在 `oip_data/`（已被 .gitignore 忽略，属用户本地设置），
##     示例场景因此自己注册 tag group "ST"，保证 clone 下来即可运行；
##   - ST 程序写在根节点 metadata `oip_st_program`（与上游 st_editor 插件同一约定）；
##   - `auto_enable_comms` 打开时会强制启用全局通信开关，仅为让示例开箱即跑，
##     在既有产线工程里应关掉本项，改由 Comms 面板控制。

const TAG_GROUP: String = "ST"
const PLC_BUNDLE: String = "res://oip-plc.js"
const POLLING_MS: int = 50
## 扩展的 watchdog 线程需要 ~500ms 才能把 process_frame 接到轮询回调。
const COMMS_WARMUP_SEC: float = 0.6

@export var auto_start: bool = true:
	set(value):
		auto_start = value
@export var auto_enable_comms: bool = true

@onready var camera: Camera3D = $Camera3D
@onready var belt: Node3D = $BeltConveyor
@onready var sensor: Node3D = $DiffuseSensor


func _ready() -> void:
	if camera != null:
		camera.look_at(Vector3(2.6, -0.5, 0.0))
	if Engine.has_singleton("OIPComms"):
		_bootstrap_plc()
	if auto_start and not Engine.is_editor_hint():
		_start_simulation.call_deferred()


## 注册标签组 + 下发 ST 程序（幂等，可重复调用）。
func _bootstrap_plc() -> void:
	var groups: Array = OIPComms.get_tag_groups()
	if not (TAG_GROUP in groups):
		OIPComms.register_tag_group(TAG_GROUP, POLLING_MS, "soft_plc", PLC_BUNDLE, "", "")
	var src: String = String(get_meta("oip_st_program", ""))
	if not src.is_empty():
		OIPComms.set_soft_plc_program(TAG_GROUP, src)
	# 打开在线监视：每次扫描留一份全变量快照，示例与调试都靠它读 Count/ET 等中间量
	OIPComms.set_soft_plc_watch_enabled(TAG_GROUP, true)
	if auto_enable_comms and not OIPComms.get_enable_comms():
		OIPComms.set_enable_comms(true)


func _start_simulation() -> void:
	await get_tree().create_timer(COMMS_WARMUP_SEC).timeout
	if not Simulation.is_running():
		Simulation.start()


## 供测试/外部调用：把当前链路状态打成一行文本。
func describe_state() -> String:
	var speed: float = float(belt.get("speed")) if belt != null else -1.0
	var detected: bool = bool(sensor.get("detected")) if sensor != null else false
	return "belt.speed=%.2f sensor.detected=%s sim_running=%s" % [
		speed, detected, Simulation.is_running()
	]
