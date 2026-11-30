@tool
extends SceneTree

## M2-A：部件几何与物理面批量标定
##
## 背景：M1 靠人肉试错才确定「皮带承载面 y=0」「支腿落 y=-2.0」，每接一个新部件
## 就要重踩一次。本脚本把几何锚点变成机器可读事实，作为多段线拼接的基准。
##
## 测量项：
##   nodes  —— 入树后节点总数（含运行期生成件）
##   size   —— 可见网格世界 AABB 的 宽×高×深（米）
##   bottom —— AABB 底面 y（负值 = 相对原点下沉）
##   top    —— AABB 顶面 y（输送机类即承载面高度）
##   bodies —— StaticBody3D / RigidBody3D / Area3D 数量
##
## 用法：godot --headless --path . --script res://tests/m2_part_contract.gd

const WAIT_FRAMES := 24
## 输送机类默认 length=0 不生成网格，需带参二次测量才能测到真实几何
const RETRY_LENGTH := 2.0

func _initialize() -> void:
	Engine.max_fps = 60
	_run()

func _run() -> void:
	var dir := DirAccess.open("res://parts")
	var names: Array[String] = []
	for f: String in dir.get_files():
		if f.ends_with(".tscn"):
			names.append(f)
	names.sort()

	var stage := Node3D.new()
	root.add_child(stage)

	print("| part | nodes | size WxHxD | bottom_y | top_y | bodies | note |")
	print("|---|---|---|---|---|---|---|")

	var loaded := 0
	var empty_shell: Array[String] = []

	for n: String in names:
		var ps: PackedScene = load("res://parts/" + n) as PackedScene
		if ps == null:
			print("| %s | LOADFAIL | - | - | - | - | - |" % n.get_basename())
			continue
		var inst: Node = ps.instantiate()
		stage.add_child(inst)
		for i: int in WAIT_FRAMES:
			await physics_frame
		var box := _visible_aabb(inst)
		var note := ""
		if box.size == Vector3.ZERO and _has_prop(inst, "length"):
			inst.set("length", RETRY_LENGTH)
			for i: int in WAIT_FRAMES:
				await physics_frame
			box = _visible_aabb(inst)
			note = "len=%.1f 二次测量" % RETRY_LENGTH
		if box.size == Vector3.ZERO:
			empty_shell.append(n.get_basename())
			note = "无可见网格"

		if box.size == Vector3.ZERO:
			print("| %s | %d | - | - | - | %s | %s |" % [
				n.get_basename(), _count_nodes(inst), _body_counts(inst), note])
		else:
			print("| %s | %d | %.2f x %.2f x %.2f | %.2f | %.2f | %s | %s |" % [
				n.get_basename(), _count_nodes(inst), box.size.x, box.size.y, box.size.z,
				box.position.y, box.position.y + box.size.y, _body_counts(inst), note])
		loaded += 1
		stage.remove_child(inst)
		inst.free()

	print("")
	print("M2A_TOTAL=%d LOADED=%d EMPTY_SHELL=%d" % [names.size(), loaded, empty_shell.size()])
	print("M2A_RESULT=%s" % ("PASS" if loaded == names.size() else "FAIL"))
	quit(0)

func _has_prop(n: Node, name: String) -> bool:
	for p: Dictionary in n.get_property_list():
		if String(p.name) == name:
			return true
	return false

func _count_nodes(n: Node) -> int:
	var c := 1
	for ch: Node in n.get_children(true):
		c += _count_nodes(ch)
	return c

func _visible_aabb(n: Node) -> AABB:
	var out := AABB()
	var has := false
	var stack: Array[Node] = [n]
	while stack.size() > 0:
		var cur: Node = stack.pop_back()
		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			if mi.mesh != null and mi.is_visible_in_tree():
				var a: AABB = mi.global_transform * mi.get_aabb()
				out = a if not has else out.merge(a)
				has = true
		for ch: Node in cur.get_children(true):
			stack.append(ch)
	return out

func _body_counts(n: Node) -> String:
	var s := 0
	var r := 0
	var a := 0
	var stack: Array[Node] = [n]
	while stack.size() > 0:
		var cur: Node = stack.pop_back()
		if cur is StaticBody3D:
			s += 1
		elif cur is RigidBody3D:
			r += 1
		elif cur is Area3D:
			a += 1
		for ch: Node in cur.get_children(true):
			stack.append(ch)
	return "S%d/R%d/A%d" % [s, r, a]
