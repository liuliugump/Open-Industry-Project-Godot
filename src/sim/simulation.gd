@tool
extends Node
## Simulation —— 仿真运行态单例（兼容补全）
##
## 背景：上游 Open-Industry-Project-Godot 停维护版本中，大量部件脚本
## （Conveyor / AGV / Sensor / Box / Pallet …）与 comms 服务引用全局单例
## `Simulation`，但仓库内既无该脚本、project.godot 也未注册 Autoload，
## 导致 4.7 导入时 45 处 “Identifier 'Simulation' not declared”。
##
## 本文件按调用面（started / stopped / pause_toggled / is_running() /
## is_paused() / start() / stop() / toggle_pause()）补一个最小可用实现，
## 语义：仿真运行中为 running；暂停仅冻结动态体，不改变 running 状态。
##
## 注：这是“让上游可运行”的兼容补丁，非上游原始实现；如后续拿到上游
## 真实 simulation.gd，可直接替换本文件，对外契约保持一致即可。

signal started
signal stopped
signal pause_toggled(paused: bool)

var _running: bool = false
var _paused: bool = false


func is_running() -> bool:
	return _running


func is_paused() -> bool:
	return _paused


func start() -> void:
	if _running:
		return
	_running = true
	_paused = false
	started.emit()
	print("[Simulation] started")


func stop() -> void:
	if not _running:
		return
	_running = false
	if _paused:
		_paused = false
		pause_toggled.emit(false)
	stopped.emit()
	print("[Simulation] stopped")


func toggle_pause() -> void:
	if not _running:
		return
	_paused = not _paused
	pause_toggled.emit(_paused)
	print("[Simulation] paused=%s" % _paused)
