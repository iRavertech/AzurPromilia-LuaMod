# 拍摄（`features\photography`，菜单"拍摄"）

> 2026-11-27 新增。框架本身见 `FRAMEWORK.md`，索引见 `docs\INDEX.md`。"便捷工具"（截图、隐藏游戏界面）也在这一栏，说明见 `docs\toolkit.md`。

## 自由相机（`ext.camera.free_camera`，菜单"拍摄 → 自由相机"）

让镜头离开角色：自由飞行、环绕当前角色、按保存的机位运镜。**只动画面**：角色不会被移动，不发任何请求。

| 模式 | 操作 |
|---|---|
| 飞行 | W/S 前后、A/D 左右、E/Q 升降、Shift 加速 4 倍、Ctrl 减速到 1/4；方向键或按住鼠标右键转视角；Z/C 滚转、X 摆正；`[` `]`（或按住右键滚滚轮）缩放视野 |
| 环绕角色 | 转视角的键/鼠标绕着角色转，W/S 拉近拉远，A/D、E/Q 也绕着转 |
| 按机位运镜 | 按保存顺序飞过这个场景的所有机位（至少两个），每段 2/3/5/8 秒可选，首尾缓入缓出，结束后停在最后一个机位继续飞行 |

- 机位按场景保存（每个场景最多 8 个），存在 `Mods\data\features\photography\free_camera\state\camera_spots.json`；在列表里双击一个机位就飞过去。
- 飞行时**游戏操作会暂停**（`ext.services.input_block`），按键只移动镜头；没暂停成功时页面会写明"按键也会让角色走动"。
- 镜头离角色最多 `max_distance` 米（默认 120），再远游戏就不画那里的世界了。
- 设置在 `features\photography\free_camera\config\defaults\free_camera.lua`：开关快捷键（默认不绑定，游戏自己用了很多键）、速度档、
  鼠标/方向键灵敏度、最远距离、按键表。

### 怎么做到的（2026-11-27 游戏内实测）

- 主相机 `[Main Camera]` 上挂着 `Cinemachine.CinemachineBrain` 和游戏的 `Lens.Framework.Managers.CameraManager`，它们**每帧都在 LateUpdate 里重新写相机位置**。
  Unity 的 `Application.onBeforeRender` 在那之后、画面绘制之前：在这里写的位置就是画出来的位置，下一帧游戏又写回它自己的。
  所以接管相机**不改任何游戏对象或设置**，松手也不用还原什么（`probes\scripts\camera\02_override_and_freeze.lua camera=true`：
  3 秒里 193 帧回调了 190 次，游戏自己的值在底下没被动过）。这也证实了替身"每帧更新"用的那条路能走通。
- 接管由 `ext.utils.camera_rig` 统一管：同一时间只有一个功能能动相机（租约，键 `camera.main`），第二个会被告知是谁在用。
  舞蹈镜头和自由相机就靠它互不打架：自由相机开着时，带镜头的歌照常跳，但不接管画面。
- 镜头的数学（欧拉角 ↔ 四元数、飞行、环绕、机位插值）在 `ext.utils.camera_math`，纯 Lua，离线测试覆盖。

### 尚未在游戏里实测

自由相机是在游戏关闭后写的：页面、飞行、机位、运镜、和暂停游戏操作，都只有离线测试。特别要看：
- 鼠标右键转视角：用的是旧输入系统的 `Input.GetAxisRaw("Mouse X")`，客户端没配这个轴时退回到指针位移（指针被锁住时就只能用方向键）；
- 暂停游戏操作（`InputManager.ForbidInput`）对 W/A/S/D 和攻击是否真的生效，至今只做过只读检查。

## 时间冻结：没有做，原因

Better-Endfield 有"时间冻结"。这个客户端里试过用游戏自己的时间缩放（`Lens.Gameplay.Modules.BigWorld.TimeScaleManager.SetGlobalTimeScaleForever(0, StoryPause, ALL, ALL, false, nil)`，
闪避慢动作、剧情暂停用的就是这一套）定格 3 秒，再 `RemoveGlobalTimeScale` 撤掉：**撤掉后约 13 秒游戏崩溃**
（2026-11-27 15:52，Unity 主循环里的原生崩溃，转储在 `%LOCALAPPDATA%\CrashDumps\AzurPromilia.exe.39948.dmp`）。
另外客户端里还有 `CSTimeScaleSync`、`CSGamePauseReq` 这些协议，时间缩放很可能要和服务器同步。所以世界定格不再尝试；
探针里那一段已改为直接拒绝。想要"定格画面"，可以暂停舞蹈（替身停住）再用自由相机取景。

相关类型（只读看过）：`TimeManager`（`globalTimeScale`、`localTimeScale`、`pause`、`serverPause`）、`TimeScaleManager`、
`TimeScalePriority`（`UltimateSkill, Break, JointStrikeSkill, Dodge, PetCatch, PlayerSwitch, StoryPause, KiboArena`）。
这些成员**在 xLua 里读不到**（读出来是 nil），要走原生桥 `ctx.Native`（`N.sget(N.class(...), "Instance")`、`N.call(obj, "get_globalTimeScale")`）。

## 游戏相机的其他线索（只读，留给以后）

- `CameraManager` 有 `SetUIVisibleByCameraCulling`、`SetCameraForbidInput(bool, CameraForbidInputReason)`、`SetControlCameraWithMouse`、
  一整套 `Create*Tactics`（包括游戏自己的拍照相机 `CreatePhotoTactics` → `PhotoCameraTacticsManager`）。
- `Lens.Gameplay.Modules.Azur.WorldCameraManager.ChangeToCamera(...)`、`EWorldCameraMode { Free, Target, SoftLock, DollyTrack }`。
- 探针：`probes\scripts\camera\01_camera_rig.lua`（L0，类型和成员清单），结果在 `probes\results\camera\`。
