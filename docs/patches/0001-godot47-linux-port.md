# 补丁 0001：Godot 4.7 + Linux 移植（M0）

> 目的：让上游 `Open-Industry-Project-Godot`（commit `117dfd9`）在 **Godot 4.7.stable + Linux** 下可导入、可渲染。
> 上游为 Godot 4.7 开发期 API + 仅 Windows 预编译通信库，直接 clone 无法运行。
> 所有改动均为**最小侵入**，不改变业务语义；降级处已就地注释。

## 一、GDScript 侧（4.7 stable API 差异）

| # | 文件 | 原写法 | 改为 | 原因 |
|---|---|---|---|---|
| 1 | `src/ResizableNode3D/resizable_node_3d.gd` | `EditorInterface.transform_requested.connect(...)` | `has_signal()` + 动态 `connect("transform_requested", cb)` | 4.7 stable 的 EditorInterface **无任何信号** |
| 2 | `addons/oip_ui/Autoload/ConveyorSnapping.gd` | `EditorInterface.get_active_node_3d()` | 选择集首个 `Node3D`（`_get_active_node_3d_fallback`） | 4.7 stable 无该方法 |
| 3 | `addons/oip_ui/Plugin.gd` | `EditorInterface.mark_scene_as_saved()` | `has_method()` + `call()`，缺失则跳过 | 4.7 已移除；仅影响编辑器“已保存”标记 |
| 4 | `addons/oip_ui/Plugin.gd` | `EditorInterface.remove_root_node()` | 取 `get_edited_scene_root()`，从父节点移除并 `queue_free()` | 4.7 已移除 |
| 5 | `addons/oip_ui/Plugin.gd` | `_editor_node.editor_layout_loaded.connect(...)` | `has_signal()` 判断，缺失则 `call_deferred()` 直接执行 | 4.7 的 EditorNode 无此信号 |
| 6 | `src/Box/Box.gd`、`src/Pallet/pallet.gd` | `EditorInterface.is_transforming()` / `keep_transform_freeze()` | `has_method()` + `call()` | 4.7 已移除（编辑器 gizmo 拖拽优化，缺失不影响运行） |
| 7 | `src/Conveyor/belt_conveyor.gd`、`src/SideGuards/{side_guard,curved_side_guard}.gd` | `body.ghost_collision_filtering_enabled = true` | `if "ghost_collision_filtering_enabled" in body:` 包裹 | 4.7 无该属性（旧 Jolt 扩展属性）；缺失时跳过碰撞过滤 |

## 二、缺失单例补全

| # | 新增 | 说明 |
|---|---|---|
| 8 | `src/sim/simulation.gd` + `project.godot` 注册 `Simulation` Autoload | 上游仓库引用全局 `Simulation`（69 处 `started`、51 处 `stopped`、`is_running()`/`is_paused()`/`pause_toggled(bool)`/`start()`/`stop()`/`toggle_pause()`），但**既无脚本也未注册**。按调用面补最小实现，`@tool` 保证编辑器上下文可见。**非上游原始实现**，契约一致，日后可无缝替换。 |

## 三、oip-comms（C++ 扩展）Linux 构建

| # | 文件 | 改动 | 原因 |
|---|---|---|---|
| 9 | `src/S7Com.cpp` | 加 `#include <algorithm>` | GCC 13 不再间接包含；`std::find`/`std::reverse` 报错（MSVC 宽松） |
| 10 | `src/oip_comms.cpp` | `Variant::##d` → `Variant::d`（3 处） | `##` 把 `::` 拆开是非法 token paste（MSVC 容忍，GCC 报错） |
| 11 | `src/oip_comms.cpp` | 新增 `oip_client_browse` / `oip_client_browse_next`（基于官方 `UA_Client_Service_browse*`），替换 3 处调用 | 上游用的 `UA_Client_browse*` 非官方 1.4.x API（其定制头独有） |
| 12 | `src/open62541.h` | 替换为本机生成的 **Linux amalgamation 头**（同 v1.4.10） | 上游自带头是 Windows 版，含 `CRITICAL_SECTION` 等 |
| 13 | `SConstruct` | 非 Windows 分支：去 `-static`（改 `-Wl,--no-undefined`），加 `-fexceptions` | `-static` 导致 `crtbeginT.o` 无法进 .so；ADS/RTDE 源码用 try/catch |
| 14 | `lib/libopen62541.a`、`lib/libplctag.a` | 用 `CMAKE_POSITION_INDEPENDENT_CODE=ON` 重编 | 未加 `-fPIC` 的静态库无法链入 .so |

## 四、构建与验证

```bash
# 一键构建（脚本已随仓库提供）
./tools/build_linux_comms.sh ../oip-comms .

# 导入验证（期望 0 SCRIPT ERROR / 0 ERROR）
godot --headless --path . --import

# 渲染验证（需 Xvfb 或桌面）
xvfb-run -a godot --path . --resolution 1280x720 \
  --rendering-driver opengl3 --rendering-method gl_compatibility \
  --script res://tests/m0_render_smoke.gd
```

实测结果（2026-11-30）：
```
IMPORT:  SCRIPT ERROR = 0, ERROR = 0
RENDER:  M0_RENDER_OK parts=5  截图 1280x720，传送带/料箱/传感器射线可见
```

## 五、已知降级（非阻塞）

| 项 | 影响 | 后续 |
|---|---|---|
| 编辑器 gizmo 拖拽实时改 size | 4.7 stable 无对应信号，拖拽手柄不实时联动，检查器可改 | 用 `EditorNode3DGizmoPlugin` 重做 |
| `ghost_collision_filtering_enabled` | 碰撞过滤不生效（传感器可能误触发） | 改用 collision layer/mask 精确配置 |
| `mark_scene_as_saved` | 编辑器可能显示场景未保存 | 接 `save_scene()` 或忽略 |
