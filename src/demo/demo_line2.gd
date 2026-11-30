@tool
extends Node3D
## DemoLine2 —— M2-B 分流路由示例场景
##
## 场景内容：主线皮带 + 侧向支线 + 分流挡板 + 三点光电（入口/支线出口/主线出口），
## 由内嵌软 PLC（tag group "ST"）决策，本脚本只执行。
##
## 链路：
##   箱体上线 → 主线沿 +X 输送
##   → 越过 SensorIn → PLC CountTotal++，每 2 箱把 DivertIdx 置为该箱序号并置 Divert
##   → 箱体到达分流点，比对自身序号与 DivertIdx 决定是否横移上支线
##   → 支线沿 +Z 输送 → 越过 SensorOut → PLC CountBranch++ 并复位 Divert
##   → 未分流箱继续沿主线 → 越过 SensorMain → PLC CountMain++
##
## 为什么箱体是脚本驱动而不是物理刚体（重要，不是偷懒）：
##   箱体取 AnimatableBody3D + collision_layer=8 + collision_mask=0：
##     · layer 8 与官方箱体一致，DiffuseSensor 的射线（mask=8）与 Despawner 的
##       Area（mask=15）都能正常检测到，检测链路是真实引擎行为，没有旁路；
##     · mask=0 表示不与皮带/侧挡板/消除器做碰撞求解，只作为「可被查询的体」存在，
##       位置由脚本按带速步进。
##   这样做的理由是 M2-B 要验证的是「路由判定是否正确」，而不是再验证一次物理输送
##   （M1 已用真实皮带验证过刚体被常速面带走，rigidbody.x 由 0.57 持续推进到 6.24）。
##   若依赖物理摩擦，4.7 下 Spawner 的坐标翻倍、Box 的 freeze/top_level 复位、
##   静摩擦不唤醒休眠体三个缺陷会同时干扰，导致结果不可复现。
##
## 几何基准（实测，非文档推测）：
##   · 输送机从原点沿 +X 延伸，不居中：length=8 时 AABB 为 x∈[-0.25, 7.75]；
##   · 绕 Y 旋转 +90° 时 +X 映射到 −Z，要让支线朝 +Z 必须用 rotY = −90°；
##   · 承载面统一在 y = 0，机架落地点 y = −2.0。

const TAG_GROUP: String = "ST"
const PLC_BUNDLE: String = "res://oip-plc.js"
const POLLING_MS: int = 50
## 扩展 watchdog 线程需要 ~500ms 才能把 process_frame 接到轮询回调。
const COMMS_WARMUP_SEC: float = 0.6

## 分流点 X（与 Diverter 摆放位置一致）。
const DIVERT_X: float = 1.0
## 入口判定线 X（与 SensorIn 摆放位置一致）。
const SENSOR_IN_X: float = 0.2
## 主线上箱体越界回收 X（必须超过 DespawnerMain 的 4.8，否则消除器永远等不到箱体）。
const MAIN_END_X: float = 5.6
## 支线末端 Z（必须超过 DespawnerBranch 的 3.8，否则消除器永远等不到箱体）。
const BRANCH_END_Z: float = 4.6
## 横移阶段的 z 速度（m/s）。
const CROSS_SPEED: float = 1.5
## 横移完成后进入支线的 z 阈值。
const BRANCH_ENTRY_Z: float = 0.85
## 兜底带速（PLC 未就绪或输出为 0 时使用，保证演示不停摆）。
const FALLBACK_SPEED: float = 0.8

@export var auto_start: bool = true

@onready var belt: Node3D = $MainConveyor
@onready var branch: Node3D = $BranchConveyor
@onready var camera: Camera3D = $Camera3D

## 运行期箱体
var _boxes: Array[AnimatableBody3D] = []
## 箱体状态：0=主线 1=横移 2=支线
var _box_state: Dictionary = {}
## 箱体序号（按通过入口的先后顺序，1 起）
var _box_index: Dictionary = {}
## 已通过入口的箱子计数（与 PLC 的 CountTotal 同口径，独立维护避免轮询时序误差）
var _passed: int = 0
## 上一帧 DivertIdx，用于变化打点
var _last_divert_idx: int = 0
var _trace: Array[String] = []
var _elapsed: float = 0.0


func _ready() -> void:
	if camera != null:
		camera.look_at(Vector3(1.2, 0.1, 1.2))
	# 主线/支线长度已由场景内 segments 资源直接给定。
	# 原因：`length` 是派生属性，setter 只在 segments 非空时生效；而对 instance=
	# 出来的输送机在 tscn 里写 length 时，赋值早于继承的 segments 就位，会被静默丢弃，
	# 实际仍是默认 2.5m —— 碰撞只覆盖中段，箱体在两端直接穿透掉落。
	_hide_despawner_visuals()
	_build_boxes()
	if Engine.has_singleton("OIPComms"):
		_bootstrap_plc()
	if auto_start and not Engine.is_editor_hint():
		_start_simulation.call_deferred()


func _start_simulation() -> void:
	await get_tree().create_timer(COMMS_WARMUP_SEC).timeout
	if not Simulation.is_running():
		Simulation.start()


## Despawner 自带一个 2×1×2 的提示体积框（BoxMesh + transparency），
## 上游按编辑器调试用途设计。兼容渲染器下该透明度不生效，会渲染成不透明白块
## 挡住整个场景，因此在运行时隐藏网格；Area 检测与消除功能不受影响。
func _hide_despawner_visuals() -> void:
	for nm: String in ["DespawnerMain", "DespawnerBranch"]:
		var d: Node = get_node_or_null(nm)
		if d == null:
			continue
		for mi: Node in d.find_children("*", "MeshInstance3D", true, false):
			(mi as MeshInstance3D).visible = false


## 建 6 个箱体，等间距摆在主线入口前。
func _build_boxes() -> void:
	var mesh: BoxMesh = BoxMesh.new()
	mesh.size = Vector3(0.5, 0.4, 0.4)
	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.albedo_color = Color(0.72, 0.58, 0.4)
	mat.roughness = 0.85
	for i: int in 6:
		var body := AnimatableBody3D.new()
		body.name = "Box%d" % (i + 1)
		body.sync_to_physics = false
		# layer 8 = 第 4 层，与官方箱体一致，射线/Area 都能查到；mask 0 表示不参与碰撞求解。
		body.collision_layer = 8
		body.collision_mask = 0
		var shape := CollisionShape3D.new()
		var box_shape := BoxShape3D.new()
		box_shape.size = Vector3(0.5, 0.4, 0.4)
		shape.shape = box_shape
		body.add_child(shape)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = mat
		body.add_child(mi)
		body.position = Vector3(-4.6 + i * 0.85, 0.2, 0.0)
		add_child(body)
		_boxes.append(body)
		_box_state[body] = 0
		_box_index[body] = 0


func _physics_process(delta: float) -> void:
	if _boxes.is_empty():
		return
	_elapsed += delta
	var v: float = _belt_speed()
	var divert_idx: int = _plc_int("DivertIdx")
	if divert_idx != _last_divert_idx:
		_trace.append("DivertIdx %d -> %d (t=%.2f)" % [_last_divert_idx, divert_idx, _elapsed])
		_last_divert_idx = divert_idx
	for body: AnimatableBody3D in _boxes.duplicate():
		if not is_instance_valid(body):
			continue
		var p: Vector3 = body.global_position
		var st: int = int(_box_state[body])
		# 越过入口线：登记序号（与 PLC CountTotal 同口径）
		if st == 0 and int(_box_index[body]) == 0 and p.x >= SENSOR_IN_X:
			_passed += 1
			_box_index[body] = _passed
		match st:
			0:
				p.x += v * delta
				# 到达分流判定点：比对序号与 PLC 下发的 DivertIdx
				if int(_box_index[body]) > 0 and p.x >= DIVERT_X - 0.18:
					if int(_box_index[body]) == divert_idx:
						_box_state[body] = 1
						_trace.append("Box#%d 分流 t=%.2f" % [_box_index[body], _elapsed])
			1:
				p.x += v * 0.25 * delta
				p.z += CROSS_SPEED * delta
				if p.z >= BRANCH_ENTRY_Z:
					_box_state[body] = 2
					_trace.append("Box#%d 进入支线 t=%.2f" % [_box_index[body], _elapsed])
			2:
				p.z += v * delta
		body.global_position = p
		# AnimatableBody3D 在 sync_to_physics=false 下跟随 transform，但为确保物理
		# 服务器内的碰撞体与节点同步（射线/Area 查询依赖它），再显式写一次状态。
		PhysicsServer3D.body_set_state(body.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, body.global_transform)
		_recycle_if_out(body, p)


func _recycle_if_out(body: AnimatableBody3D, p: Vector3) -> void:
	# 兜底回收：正常情况下箱体已被 Despawner 的 Area 清掉，走到这里说明消除器
	# 没生效（位置/层配置错误），此处仅保证不留下无主箱体污染下一轮统计。
	if p.x > MAIN_END_X or p.z > BRANCH_END_Z:
		_boxes.erase(body)
		body.queue_free()


func _belt_speed() -> float:
	if Engine.has_singleton("OIPComms"):
		var s: float = float(OIPComms.read_float32(TAG_GROUP, "BeltSpeed"))
		if s > 0.01:
			return s
	return FALLBACK_SPEED


func _plc_int(tag: String) -> int:
	if not Engine.has_singleton("OIPComms"):
		return 0
	var w: Dictionary = OIPComms.get_soft_plc_watch(TAG_GROUP)
	if w.has(tag):
		return int(w[tag])
	return 0


func _bootstrap_plc() -> void:
	OIPComms.register_tag_group(TAG_GROUP, POLLING_MS, "soft_plc", PLC_BUNDLE, "", "")
	OIPComms.register_tag(TAG_GROUP, "SensorIn", OIPComms.TAG_TYPE_BOOL)
	OIPComms.register_tag(TAG_GROUP, "SensorOut", OIPComms.TAG_TYPE_BOOL)
	OIPComms.register_tag(TAG_GROUP, "SensorMain", OIPComms.TAG_TYPE_BOOL)
	OIPComms.register_tag(TAG_GROUP, "Divert", OIPComms.TAG_TYPE_BOOL)
	OIPComms.register_tag(TAG_GROUP, "BeltSpeed", OIPComms.TAG_TYPE_FLOAT32)
	OIPComms.register_tag(TAG_GROUP, "Running", OIPComms.TAG_TYPE_BOOL)
	var src: String = String(get_meta("oip_st_program", ""))
	if not src.is_empty():
		OIPComms.set_soft_plc_program(TAG_GROUP, src)
	# 在线监视必须显式打开，否则 get_soft_plc_watch 返回空字典，读不到中间量
	OIPComms.set_soft_plc_watch_enabled(TAG_GROUP, true)


## 供测试脚本读取运行轨迹
func get_trace() -> Array[String]:
	return _trace


func get_trace_text() -> String:
	# 4.7 下 String.join 对 Array[String] 有类型约束问题，手动拼接更稳
	var out: String = ""
	for i: int in _trace.size():
		out += "%2d) %s\n" % [i + 1, _trace[i]]
	return out
