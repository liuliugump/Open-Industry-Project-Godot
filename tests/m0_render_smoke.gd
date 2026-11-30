extends SceneTree
## M0 冒烟：实例化官方部件 + 渲染截图，验证“上游工程在 Linux/4.7 下真的能画出来”。
## 运行：xvfb-run -a godot --path . --resolution 1280x720 --script res://tests/m0_render_smoke.gd

const SHOT_DIR := "/workspace/oip_shots"

func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(SHOT_DIR)
	var stage := Node3D.new()
	stage.name = "Stage"
	root.add_child(stage)

	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.09, 0.11, 0.14)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.5, 0.55, 0.6)
	e.ambient_light_energy = 0.6
	env.environment = e
	stage.add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 35, 0)
	sun.light_energy = 1.4
	sun.shadow_enabled = true
	stage.add_child(sun)

	var floor_mi := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(60, 60)
	floor_mi.mesh = plane
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.18, 0.20, 0.23)
	floor_mi.material_override = mat
	stage.add_child(floor_mi)

	var cam := Camera3D.new()
	cam.position = Vector3(5.5, 2.8, 5.5)
	cam.look_at_from_position(Vector3(5.5, 2.8, 5.5), Vector3(0, 0.35, 0), Vector3.UP)
	cam.fov = 55
	stage.add_child(cam)
	cam.current = true

	# 实例化官方部件（沿 X 轴排开）
	var parts := [
		"res://parts/BeltConveyor.tscn",
		"res://parts/BeltSpurConveyor.tscn",
		"res://parts/DiffuseSensor.tscn",
		"res://parts/BoxSpawner.tscn",
		"res://parts/Box.tscn",
	]
	var loaded := 0
	var x := -6.0
	for p: String in parts:
		if not ResourceLoader.exists(p):
			print("[M0] 缺失部件: ", p)
			continue
		var ps: PackedScene = load(p)
		if ps == null:
			print("[M0] 加载失败: ", p)
			continue
		var inst: Node = ps.instantiate()
		if inst is Node3D:
			(inst as Node3D).position = Vector3(x, 0, 0)
			x += 2.6
		stage.add_child(inst)
		loaded += 1
		print("[M0] 已实例化: ", p, " -> ", inst.get_class())

	print("[M0] 部件加载数: ", loaded, "/", parts.size())

	# 等渲染几帧
	for i in 6:
		await process_frame

	var img: Image = root.get_texture().get_image()
	if img == null:
		print("M0_RENDER_FAIL: 无视口图像")
		quit(1)
		return
	var path := SHOT_DIR + "/m0_official_parts.png"
	var err := img.save_png(path)
	if err != OK:
		print("M0_RENDER_FAIL: 保存失败 ", err)
		quit(1)
		return
	print("[M0] 截图已保存: ", path, " 尺寸=", img.get_width(), "x", img.get_height())
	print("M0_RENDER_OK parts=%d" % loaded)
	quit(0)
