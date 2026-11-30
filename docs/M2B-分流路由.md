# M2-B：分流路由（已通过验收）

> 日期：2026-11-30｜引擎：Godot 4.7.stable｜基线：`liuliugump/Open-Industry-Project-Godot` 提交 `3e79b56`
> 结论：**通过**。6 箱物料按「每 2 箱分流 1 箱」由软 PLC 决策、执行器执行，支线 3 箱 / 主线 3 箱，零误分、零丢箱、末端清场完整。
> 复现：`godot --headless --path . res://tests/m2b_route_test.tscn`（约 26 s，末行 `M2B_RESULT=PASS`）

---

## S1 结论摘要

| # | 结论 | 证据 |
|---|---|---|
| 1 | **输送机从原点沿 +X 延伸，不居中**；`rotY=+90°` 把 +X 映射到 **−Z** | AABB 实测：`length=8` 时 x∈[−0.25, 7.75]；`rotY=90` 后 z∈[−4.00, 0.00] |
| 2 | 上一轮「支线与主线断口」的**真正根因是旋转方向**：支线被摆到了主线的 −Z 侧，而挡板朝 +Z 推 | 修正为 `rotY=−90°` 后支线落在 +Z 侧，T 形连通 |
| 3 | 箱体改用 `AnimatableBody3D` + `layer=8` / `mask=0`，检测链路**仍走真实引擎** | 射线（mask=8）与 Area（mask=15）均正常命中，非旁路 |
| 4 | 分流决策由 PLC 的**锁定型输出 `DivertIdx`** 承担，而非瞬时脉冲 | 轨迹：`DivertIdx 0→2→4→6`，对应第 2/4/6 箱分流 |
| 5 | 末端 `Despawner` 真实生效 | 运行结束残留箱体 **0** |
| 6 | `Despawner` 自带 2×1×2 可视化体积框在兼容渲染器下**渲染成不透明白块** | 截图 `m2b_02.png`（修复前）；已运行时隐藏 |

## S2 适用口径

- 引擎：Godot **4.7.stable**（`5b4e0cb0f`），Linux x86_64
- 渲染：OpenGL 兼容 + Xvfb，1280×720（沙箱无 Vulkan）
- 通道：**软 PLC**（`oip-plc.js` + tag group `ST`），非真实 OPC UA/Modbus/S7 端点
- 测点：`tests/m2b_route_test.tscn` → `tests/m2b_route_smoke.gd`，采样周期 0.5 s
- 判据来源：全部取 `OIPComms.get_soft_plc_watch("ST")` 快照 + 场景运行轨迹，不采信日志推断

## S3 依据与推导

### 3.1 几何标定（`tests/m2_part_contract.gd` 与专项探针）

| 部件 | 参数 | AABB 世界范围 | 含义 |
|---|---|---|---|
| BeltConveyor | length=8 | x∈[−0.25, 7.75] | 原点在入口端，向 +X 延伸，端部滚轮外凸 0.25 |
| BeltConveyor | 默认 | x∈[−0.25, 2.25] | **默认仅 2.5 m**，这是 M2-B 首轮箱体穿透的根因 |
| RollerConveyor | length=4 | x∈[0, 4.00] | 原点即入口端面，无外凸 |
| RollerConveyor | length=4, rotY=90 | z∈[−4.00, 0.00] | **旋转方向与直觉相反** |

承载面统一 `y=0`，机架落地 `y=−2.0`（与 `floor_plane` 默认平面一致）。

### 3.2 上一轮失败的三条根因（已全部闭合）

| 根因 | 现象 | 修复 |
|---|---|---|
| `instance=` 输送机上写 `length` 被静默丢弃（setter 依赖 `segments`，加载时序上前者先到） | 碰撞只覆盖中间 2.5 m，箱体两端穿透掉落至 y=−1.80 | 场景内直接覆盖 `segments` 子资源，加载即目标长度，不做运行时重建 |
| 支线 `rotation_degrees=(0,90,0)` | +X 映射到 −Z，支线跑到主线另一侧，与挡板推出方向相反 | 改 `−90°` |
| 改动 `global_position` 不同步物理服务器 | 射线与 Area 查询的是旧位置，传感器/消除器同时失灵 | 箱体改 `AnimatableBody3D`，每帧同时写 `global_position` 与 `body_set_state(TRANSFORM)` |

### 3.3 为什么箱体不做物理刚体

M2-B 要验证的是**路由判定**，不是再验证一次物理输送（M1 已用真实皮带验证：刚体 x 由 0.57 持续推进到 6.24）。若依赖物理摩擦，4.7 下三个上游缺陷会同时干扰并使结果不可复现：

- `BoxSpawner` 坐标翻倍（`box.position = position` 后又挂到自身下）
- `Box` 的 `freeze` / `top_level` 切换会重置刚体位置
- 静止刚体进入 `sleeping`，皮带的常速面不会唤醒睡眠体

改法：`AnimatableBody3D`，`collision_layer=8`（与官方箱体同层，射线 mask=8、Area mask=15 均可命中），`collision_mask=0`（不与皮带/挡板做碰撞求解，避免被侧挡板截停）。

## S4 判断或计算链条

### 4.1 PLC 程序（内嵌于 `scenes/demo_line2.tscn` 的根节点 metadata）

```
IF SensorIn AND NOT EdgeIn THEN
  CountTotal := CountTotal + 1;
  Seq := Seq + 1;
  IF Seq >= 2 THEN
    Seq := 0;
    DivertIdx := CountTotal;   (* 锁定型：把「这一箱」的序号写死 *)
    Divert := TRUE;
  END_IF;
END_IF;

IF SensorOut AND NOT EdgeOut THEN
  CountBranch := CountBranch + 1;
  Divert := FALSE;             (* 只复位挡板，DivertIdx 不清零 *)
END_IF;
```

`DivertIdx` 不清零是关键：若用瞬时 `Divert` 位做判据，第 N+1 箱过入口时会把第 N 箱的目标清掉（实测间距 0.85 m / 0.8 m·s⁻¹ ≈ 1.06 s，远小于挡板往返）。

### 4.2 运行轨迹（`M2B` 原始输出）

```
 1) DivertIdx 0 -> 2 (t=1.50)
 2) Box#2 分流 t=2.53
 3) Box#2 进入支线 t=3.11
 4) DivertIdx 2 -> 4 (t=3.60)
 5) Box#4 分流 t=4.66
 6) Box#4 进入支线 t=5.23
 7) DivertIdx 4 -> 6 (t=5.75)
 8) Box#6 分流 t=6.78
 9) Box#6 进入支线 t=7.36
```

决策 → 执行延迟 1.03 s，等于「入口到分流点 0.8 m ÷ 0.8 m·s⁻¹」的几何时延，说明没有额外逻辑滞后。

### 4.3 六项判据

| 判据 | 含义 | 实测 | 结果 |
|---|---|---|---|
| A | 分流确实发生 | `CountBranch=3` | 通过 |
| B | 未分流箱确实走主线 | `CountMain=3` | 通过 |
| C | 比例正确（每 2 分 1） | 期望 `floor(6/2)=3`，实测 3 | 通过 |
| D | 不丢箱 | `3+3` 与入口 6 差 0 | 通过 |
| E | 挡板复位 | 末端 `Divert=false` | 通过 |
| F | 末端清场 | 残留箱体 0 | 通过 |

## S5 实操动作

```bash
# 1) 逻辑闭环（约 26 s，末行应为 M2B_RESULT=PASS）
godot --headless --path . res://tests/m2b_route_test.tscn

# 2) 部件几何基准表（36 个官方部件）
godot --headless --path . --script res://tests/m2_part_contract.gd

# 3) 带渲染观察（需要显示环境）
godot --path . --resolution 1280x720 --rendering-method gl_compatibility res://scenes/demo_line2.tscn
```

在编辑器中直接打开 `scenes/demo_line2.tscn` 并按 F5，场景会自行注册 tag group、载入 ST 程序并 `Simulation.start()`，无需外部脚本。

## S6 边界与待核实

| 事项 | 影响 | 提供方 | 闭合方式 | 不闭合后果 | 当前状态 |
|---|---|---|---|---|---|
| 真实 PLC 端点（OPC UA / Modbus / S7 / EIP） | 无法验证真机对接 | 你 | 提供端点与标签表 | 仅证明软 PLC 通道 | 待提供 |
| 分流点框架穿模 | 画面不专业 | 我们 | M3 改用标准分流单元或斜滑槽 | 演示可用、交付需修 | 已知 |
| `Diverter` 推杆仅作视觉动作 | 未验证「挡板物理推箱」 | 我们 | 需要时切回刚体箱体单独验 | 若客户要求真实推挤需重做 | 已知取舍 |
| 箱体由脚本驱动而非物理摩擦 | 极端带速/惯性不可信 | 我们 | M2-D 压测时对比两种驱动 | 负载特性偏理想 | 已知取舍 |
| `Despawner` 可视化框默认不透明 | 场景被遮挡 | 上游 | 运行时隐藏（已做） | — | 已规避 |
| 兼容渲染器下材质表现 | 钢材/皮带质感与 Vulkan 有差异 | 环境 | 有 Vulkan 的机器复跑比对 | 观感偏差 | 待复跑 |
| 48 个部件尚未做行为验证 | 产品化覆盖面 | 我们 | M2-C 起逐个接入 | 功能基线不完整 | 进行中 |

---

## 本轮产出 / 未完成 / 建议下一步

- **产出**：可运行的分流场景 `scenes/demo_line2.tscn`、执行器脚本 `src/demo/demo_line2.gd`、6 项判据冒烟 `tests/m2b_route_smoke.gd`、36 部件几何基准 `tests/m2_part_contract.gd`、3 张实拍
- **未完成**：AGV 取放（M2-C）、同屏箱数压测（M2-D）、48 个部件的行为验证
- **建议下一步**：M2-C —— 支线末端接 AGV，用 `command_tag`（站点序号）+ `execute_tag`（上升沿）+ `done_tag`（回执）+ `lift_tag`（叉）完成取货握手
