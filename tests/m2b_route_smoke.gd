extends Node
## M2-B 分流路由冒烟：验证「入口判定 → PLC 下发目标序号 → 支线确认 → 计数复位」整条链。
##
## 判据（全部基于软 PLC 在线监视快照 + 场景运行轨迹，不采信日志推断）：
##   A 分流确实发生：CountBranch > 0
##   B 未分流箱确实走主线：CountMain > 0
##   C 比例正确：按 PLC 程序「每 2 箱分 1 箱」，branch == floor(total / 2)（容差 1）
##   D 不丢箱：branch + main 与入口计数差额 <= 1（在途最多 1 个）
##   E 挡板能复位：运行结束时 Divert == false

const TAG_GROUP: String = "ST"
const WARMUP_SEC: float = 1.5
const RUN_SEC: float = 26.0

var _demo: Node3D
var _comms: Object


func _ready() -> void:
	Engine.max_fps = 60
	# 场景根就是 DemoLine2 实例（SoftPlcBridge 从场景根读 ST 程序 metadata）
	_demo = get_parent() as Node3D
	if _demo == null:
		print("M2B_RESULT=FAIL reason=no_demo")
		get_tree().quit(1)
		return
	_comms = Engine.get_singleton("OIPComms")
	_run()


func _run() -> void:
	await get_tree().create_timer(WARMUP_SEC).timeout
	print("[M2B] simulation=%s comms=%s" % [
		str(Simulation.is_running()), str(_comms != null)])

	var t: float = 0.0
	var tick: int = 0
	var last_branch: int = 0
	var last_main: int = 0
	while t < RUN_SEC:
		await get_tree().create_timer(0.5).timeout
		t += 0.5
		tick += 1
		var w: Dictionary = _comms.get_soft_plc_watch(TAG_GROUP) if _comms != null else {}
		var branch: int = int(w.get("CountBranch", 0))
		var main: int = int(w.get("CountMain", 0))
		if tick % 6 == 0:
			print("[M2B][diag] t=%.1f alive=%d watch=%s" % [
				t, _alive_boxes(), _brief(w)])
			print("[M2B][diag]   pos=%s" % _box_positions())
		if branch != last_branch or main != last_main:
			print("[M2B] t=%.1f 支线+%d 主线+%d (累计 %d/%d) Divert=%s DivertIdx=%s" % [
				t, branch - last_branch, main - last_main, branch, main,
				str(w.get("Divert", "?")), str(w.get("DivertIdx", "?"))])
			last_branch = branch
			last_main = main

	var w: Dictionary = _comms.get_soft_plc_watch(TAG_GROUP) if _comms != null else {}
	var branch: int = int(w.get("CountBranch", 0))
	var main: int = int(w.get("CountMain", 0))
	var total: int = int(w.get("CountTotal", 0))
	var divert_end: bool = bool(w.get("Divert", false))

	var a: bool = branch > 0
	var b: bool = main > 0
	var expect_branch: int = floori(float(total) / 2.0)
	var c: bool = absi(branch - expect_branch) <= 1
	var d: bool = total > 0 and absi(branch + main - total) <= 1
	var e: bool = not divert_end

	print("[M2B] 入口总数=%d 支线=%d 主线=%d 期望支线=%d 末端Divert=%s" % [
		total, branch, main, expect_branch, str(divert_end)])
	var traces: Array = _demo.call("get_trace")
	print("[M2B] 场景轨迹(%d 条)：\n%s" % [traces.size(), String(_demo.call("get_trace_text"))])
	var cleared: bool = _alive_boxes() == 0
	print("[M2B] 末端清场：残留箱体=%d" % _alive_boxes())
	print("M2B_CHECK A 分流发生=%s  B 主线通行=%s  C 比例正确=%s  D 不丢箱=%s  E 挡板复位=%s  F 末端清场=%s" % [
		str(a), str(b), str(c), str(d), str(e), str(cleared)])
	e = e and cleared
	var passed: bool = a and b and c and d and e
	print("M2B_RESULT=%s branch=%d main=%d total=%d" % [
		"PASS" if passed else "FAIL", branch, main, total])
	get_tree().quit(0 if passed else 1)


func _alive_boxes() -> int:
	var n: int = 0
	for ch: Node in _demo.get_children():
		if String(ch.name).begins_with("Box"):
			n += 1
	return n


func _box_positions() -> String:
	var parts: Array[String] = []
	for ch: Node in _demo.get_children():
		if not String(ch.name).begins_with("Box"):
			continue
		var gp: Vector3 = (ch as Node3D).global_position
		parts.append("%s(%.1f,%.1f)" % [ch.name, gp.x, gp.z])
	return " ".join(parts)


func _brief(w: Dictionary) -> String:
	return "total=%s branch=%s main=%s div=%s idx=%s" % [
		str(w.get("CountTotal", "-")), str(w.get("CountBranch", "-")),
		str(w.get("CountMain", "-")), str(w.get("Divert", "-")),
		str(w.get("DivertIdx", "-"))]
