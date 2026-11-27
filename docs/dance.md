# 舞蹈（`features\dance`）

> 从 `FRAMEWORK.md` 第四节拆出（2026-11-27）。框架本身见 `FRAMEWORK.md`，索引见 `docs\INDEX.md`。

结构照搬源项目的舞蹈功能入口层：**歌曲包 → 包管理 → 播放登记表 → 舞蹈控制**。
默认勾选里已包含 `ext.dances.dance_cast`（只在首次启动、`lua_enabled.json` 还不存在时生效；
之后在面板"Lua 启用管理"里开关）。

| 模块 | 文件 | 职责 |
|---|---|---|
| `ext.dances.dance_cast` | `cast\code\dance_cast.lua` | 入口：选舞、播放/停止；提供面板的"舞蹈控制"页 |
| `ext.dances.registry` | `playback\code\registry.lua` | 可播放条目与会话状态机：`loading → playing ⇄ paused → stopping` |
| `ext.dances.packages` | `playback\code\packages.lua` | 歌曲包的发现、校验、加载/卸载/重载 |
| `ext.dances.backend` | `playback\code\backend.lua` | 播放端口：所有碰游戏的代码都接在这一个适配器后面 |
| `ext.dances.playback_clock` | `playback\code\playback_clock.lua` | 片段时钟（暂停、跳转、前奏+循环段） |
| `config.default.local_dances` | `playback\config\defaults\local_dances.lua` | 可选热键（默认不绑定）、加载超时、停止重试间隔 |

## 现在能做什么

- 在面板的"舞蹈控制"页选舞、播放/停止。选择保存在 `Mods\data\features\dance\playback\state\dance_cast.json`。
- 默认**不绑定任何热键**（游戏自己占用了 F 键）；需要的话在 `local_dances.lua` 的 `hotkeys` 里加。
- 停止只有在后端确认角色已恢复后才算完成；没确认就保持 `stopping` 并重试，期间卸载/重载会被挡住（`degraded`）。

## 播放后端的接口

本客户端的后端已经有了：`ext.dances.native_adapter`，播在替身上（见下文"替身和播放"）。
没有后端（或后端报告不可用）时每次播放都会被拒绝，并在面板和日志里写明原因。
后端模块在 `features\dance\native\module.lua` 里声明，按名字自动接上，返回：

```lua
return {
  Available = function() return true end,                  -- 或 false, "原因"
  Begin  = function(entry, member, options) return handle end, -- 开始加载/播放；失败返回 nil, "原因"
  Update = function(handle, seconds, paused)               -- 每帧调用，seconds 是应显示的片段时间
    return "loading"                                       -- | "playing" | "finished" | "failed", "原因"
  end,
  End    = function(handle) return true end,               -- 角色已恢复；没恢复完返回 false, "原因"（会重试）
}
```

`entry.declaration` 就是歌曲包里该动作的整张表，后端需要的资源名、片段名等字段直接写在包声明里。

## 加一首歌

1. 新建 `features\dance\songs\<id>\code\package.lua`（`<id>` 用小写字母、数字、`_`、`-`）：

   ```lua
   return { id = "<id>", name = "显示名", order = 1,
     controller = "ext.dances.<id>",   -- 可选
     bundle = "<资源包标识>",          -- 可选，不能与其他歌重复
     actions = {
       { id = "main", name = "动作名", duration = 123.4 },          -- 时长单位秒
       { id = "loop", name = "循环段", duration = 30, loop = true, loop_start = 2.5 },
     } }
   ```

2. 在 `system\storage\layout.lua` 的 `modules` 里登记 `["ext.dances.<id>_package"]` 指向这个文件
   （有控制器的话再登记 `["ext.dances.<id>"]`）。登记了就会被发现，不需要改目录册。
3. 可选的控制器模块返回 `{ OnStart = function(session) end, Tick = function(session, seconds) end, OnStop = function(session, reason) end }`，
   用来做这首歌专属的镜头、灯光等；它改动的东西照常用 `ext.utils.lifecycle` 登记。

声明不合法（标识与目录不一致、动作标识重复、时长无效、资源包标识冲突）的包不会进列表，
原因在 `require("ext.dances.packages").Errors()` 和日志里。

多人舞在动作里加 `parts`，每一项是一位舞者的那一段；后端从 `options.part` 知道该放哪一段：

```lua
{ id = "main", name = "全曲", duration = 148.3,
  parts = { { name = "中间", clip = "…" }, { name = "左一", clip = "…" }, { name = "右一", clip = "…" } } }
```

## 编舞（`features\dance\choreography`，菜单"舞蹈 → 编舞"）

编舞 = 一支舞 + 若干位舞者，每位舞者有：**角色、跳哪一段、站位、朝向、起跳延迟**。
勾选 `ext.dances.choreography_page`（Lua 启用管理里叫"编舞"）后出现页面；它不依赖"舞蹈控制"页，也可以同时开。

| 模块 | 文件 | 职责 |
|---|---|---|
| `ext.dances.choreography_page` | `choreography_page.lua` | 页面：列表 / 编辑 / 单个舞者 / 选舞 / 选角色 五个视图 |
| `ext.dances.choreography` | `choreography.lua` | 编舞数据、队形和站位计算、存档（纯数据，不碰游戏） |
| `ext.dances.stage` | `stage.lua` | 演出：`gathering → performing → clearing`，角色上场、整组开跳、收场 |
| `ext.dances.actors` | `actors.lua` | 演员端口：谁能上场、怎么上场（碰游戏的部分接在适配器后面） |

- **队形**：一字横排、前后两排、人字形、弧形、纵队，以及给自带走位的多人舞用的"动作自带走位"；间距 0.6–5 米。单个舞者可以在队形基础上微调（每次 0.25 米 / 15°），
  "回到队形"撤销微调。
- **舞台对齐**：编舞里有"当前角色"时，舞台对齐到玩家脚下，**玩家自己不会被移动**；没有时整组在玩家面前 4 米处、面向玩家表演。
- **整组同步**：`registry.Play(key, member, { group = "…", delay = 秒 })`。同组的会话各自加载，先加载完的停在第一帧，
  等全组就绪后在同一帧起表；`delay` 只推迟那一位（卡农）。
- **收场**和单人舞一样严格：每个会话确认角色已恢复、每个替身确认已移除之后，演出才算结束；没确认就重试，并挡住卸载。
- 存档：`Mods\data\features\dance\playback\state\dance_routines.json`（最多 32 个编舞，每个最多 12 位）。
  菜单没有文字输入，名字自动取"编舞 N"，要改名直接改这个文件的 `name`。

演员适配器是模块 `ext.dances.native_actors`，登记后自动接上：

```lua
return {
  Available = function() return true end,                      -- 或 false, "原因"
  Anchor  = function() return { x = 0, y = 0, z = 0, yaw = 0 } end, -- 玩家位置和朝向（度）
  Roster  = function() return { { id = "hero:1040", name = "名字", group = "角色" } } end, -- 除玩家外能上场的角色
  Acquire = function(actor, placement) return handle end,      -- "player" 借用玩家自己的模型；其他的在 placement 处放一个本地替身
  Ready   = function(handle) return true end,                  -- nil = 还在加载；false, "原因" = 失败
  Release = function(handle) return true end,                  -- 没移除完返回 false, "原因"（会重试）
}
```

`handle` 会原样作为 `options.actor` 传给播放后端，所以两个适配器要约定同一种句柄。
替身是只存在于本机的展示对象，演出结束即移除；演员适配器不改任何归属判断，也不向服务器发请求。

## 动作从哪来（2026-11-27 调研结论）

StarResonanceTools 的成品舞蹈包**不能直接用**：包里的身体动作是那个游戏专用的 ECS 动画块（按它的 152 根骨骼的名字哈希存曲线），
音频是 Wwise bank。能复用的是**素材和方法**：

| 可复用的东西 | 位置 |
|---|---|
| VMD 身体动作：单人 7 个（Anti You、BluePlanet、Catch The Wave、キスキツネ HIME / HINA、Hug、Rabbit Hole），多人 Eleventh×5、Realize×5、Villain×2 | `active\Lua\features\dance\playback\data\library\vmd_solo\VMD`、`vmd_multi\VMD` |
| 镜头 VMD（几十个，和身体动作在同一目录） | 同上，文件名带 `camera` |
| 音乐：MP3 只有 5 首（DreaminChuchu、Frankenstein、DanceP4D、LostInParadise、TameLieOneStep），其余是 Wwise bank，要另找音源 | 同目录的 `Music` |
| VMD 解析、IK 求解、重定向、多人手部接触修正（Go，约 3000 行） | `tools\vmd_to_ecs\`（`retarget.go`、`motion.go`、`group_contact.go`） |
| 镜头数学、片段时钟、演员槽位模型、编舞配方格式 | `active\Lua\features\dance\`（纯 Lua 部分） |

要在本游戏里播放，需要一条新的转换链：**VMD → 重定向到本游戏骨架 → 本框架自己的曲线文件 → 运行时驱动骨骼**。
引擎 2022.3.62f3；游戏用自研的 `Lens.Gameplay.Modules.BigWorld.PlayableAnimator`（基于 Playables）驱动角色，
另有 Animancer（`Lens.Framework.Animancer.*`，154 个类型）、Timeline、Montage；音频走 Wwise。

### 已探明的事实（2026-11-27，游戏内实测；探针在 `probes\scripts\animation\` 和 `probes\scripts\scene\`，结果留在 `probes\results\`）

| 事实 | 出处 |
|---|---|
| 当前操控的角色：`CS.Lens.Gameplay.Modules.BigWorld.EntityManager.ControllingHeroEntity`（`EntityHandle`，先 `:IsValid()`）→ `.entity`（`HeroEntity`）。`MainPlayer` 只是一个不可见的容器实体，不是角色模型 | `scene\02` |
| 位置和朝向：`entity.transform.position`、`entity.transform.rotation.eulerAngles.y`；模型：`entity.model`（`ModelControl`）→ `.gameObject` / `.transform` | `scene\02` |
| 模型根 `pre_<…>(Clone)` 下的同名子对象挂着 `Animator`：**没有 Avatar、没有 Controller、`hasBoundPlayables = true`**，由 `PlayableAnimator` 用 Playables 驱动。所以**不能靠人形 Avatar 自动重定向**，要按骨骼写旋转 | `animation\02` |
| 同一对象上还有 FinalIK（`GrounderIK`、`FullBodyBipedIK`、`AimIK`、`ArmIK`×2）、`MagicaAnimWeight`、`FaceExpression`、`RootMotionController`；根对象上有 `LookAtIK`、`CharacterMovement`、`Rigidbody`。驱动骨骼时这些都会参与，要逐个处理 | `animation\02` |
| 骨架 257 个节点、蒙皮用到 192 根；命名是 `Hips / Spine / Spine1 / LeftUpLeg / LeftLeg / LeftFoot / LeftToeBase …`，外加 `*Twist`、`*Assist`、`*Adjust` 辅助骨和裙摆、头发的布料骨 | `animation\02` |
| 表情是形变：`mesh_head` 33 个（`mouth_a/o/i`、`talk_a/o/i/e/u`、`eyelash_close_l/r`、`eyelash_wink_l/r`…），`mesh_eyebrow` 8 个 | `animation\02` |
| `EntityManager` 有 `GetAllLocalHeroes()`（队伍里的角色）、`CreateUIHeroEntity(CreateUIHeroEntityData, Action<EntityHandle>, ELoadMode, …)` / `ClearUIHeroEntity()`（界面里展示用的角色模型）、`CreatePhotoEntity(…)`；`Entity` 有 `PlayAnimation(string, int)`、`SetVisible(bool)` | `animation\01` |
| `UnityEngine.AssetBundle`、`AudioSource`、`AudioClip`、`AnimationClipPlayable`、`PlayableGraph` 类型都在；`UnityWebRequestMultimedia`、`DownloadHandlerAudioClip`、`AnimationPlayableUtilities` 不在 | `animation\01` |
| **世界空间的 uGUI 画布不会被渲染**（放在第 0 层试过）；屏幕覆盖层可以，所以场景标记用"世界坐标投影到屏幕"的做法 | `scene\03` |
| `Physics.Raycast(origin, direction, distance)` 在 xLua 里会落到不带命中信息的重载上，拿不到命中点；用 `Physics.RaycastAll`。角色自己的胶囊体在第 7 层，地形碰撞体在第 0 层 | `scene\01` |
| 两个相机：`[Main Camera]` 和画游戏界面的 `[UI Camera]`（depth 1）。**`Camera.allCameras` 只列启用中的相机**，关掉的相机要用 `GameObject.Find("[UI Camera]")` 找回来 | `scene\04`，以及一次真实的事故 |
| `Camera.main:WorldToScreenPoint` 可用；场景名 `SceneManager.GetActiveScene().name`（大世界是 `Main`）；`Application.targetFrameRate = -1`、`vSyncCount = 0` | `scene\01`、`scene\04` |

| 队伍里**不在场上**的角色，模型对象还在（同一位置），但所有渲染器都关着，对象在第 13 层；在场的角色在第 7 层，`mesh_exp_*`（表情叠加）平时也是关的 | 实测（演出时队友替身看不见） |
| 把模型对象复制到一个未激活的根下面、销毁全部 `MonoBehaviour`（46 个，要两遍）、`Animator`、`Collider`、`Rigidbody` 之后再激活，得到的是一个渲染正常、没人驱动的骨架；写进骨骼的旋转会保持 | `animation\03` |
| 同一份按骨骼名写的动作，在三个不同角色的骨架上都能用（骨骼命名一致） | 实测（五人演出） |

### 替身和播放（`features\dance\native`，2026-11-27 完成并实测）

角色没有人形 Avatar，而且游戏自己的动画系统每帧都在写骨骼，所以**不在真角色上播**，而是播在**替身**上：

| 模块 | 文件 | 职责 |
|---|---|---|
| `ext.dances.native_actors` | `native_actors.lua` | 演员后端：把队伍成员的模型复制成替身（去掉全部游戏脚本）、放到站位、演完销毁 |
| `ext.dances.native_adapter` | `native_adapter.lua` | 播放后端：每个渲染帧从动作文件取当前时间的姿态，写进替身骨骼的局部旋转 |
| `ext.utils.render_beat` | `system\shared\code\render_beat.lua` | 每个渲染帧回调一次（Unity 的 `Application.onBeforeRender`），只在有人听时挂上 |
| `ext.dances.motion` | `motion.lua` | 动作文件 `.apm` 和表情/镜头轨道 `.apf` / `.apc` 的读取和取样（纯 Lua，可离线测试） |
| `ext.dances.dance_media` | `dance_media.lua` | 歌曲自带的镜头和音乐，跟着领舞者的时钟走（见下文"表情、镜头、音乐"） |

- **替身是纯本地对象**：挂在自己的根 `AP_LuaMod_Standin_<n>` 下，不创建游戏实体、不发请求，销毁根就全部消失。
- **当前角色的那一位**也是替身：替身站在玩家脚下跳，本体暂时隐身，演完再显示。本体不会被移动，也不会被本模块驱动。
  本体在隐身期间照样被游戏驱动，2026-11-27 实测看到隐身的本体播待机动作、拔出武器又露了出来。所以现在：
  - 隐身改用 `Renderer.forceRenderingOff`。游戏不用这个开关，它自己怎么开关 `enabled` 都不受影响，演完把开关关掉，本体就是游戏当时的样子。
  - 每个渲染帧把被清掉的开关补回去，每 0.25 秒重新扫一遍本体，新挂上的武器也会被盖住。
  - 范围是模型；模型挂在实体对象下面时，也包括实体对象本身。状态见 `native_actors.HideStatus()`。
  - 客户端拿不到 `forceRenderingOff` 时退回 `enabled` 的老办法。
  演出中如果玩家走开超过 2 米，演出自动结束（否则本体是隐身状态在走）。
- **现在能上场的**：当前角色的分身（`clone:1`…`clone:5`）和队伍里的其他角色（`hero:<配置号>`）。
  队伍之外的角色需要通过游戏的资源系统加载模型，还没做。
- **布料物理保留**：头发、裙摆、饰带的模拟来自独立的库 MagicaCloth2（每个角色约 6 个布料组件 + 4 个碰撞胶囊），不依赖任何游戏脚本，
  所以去脚本时唯独留下 `MagicaCloth2.*`。实测五个替身同时模拟，帧率 70 左右。强度沿用游戏给该角色的混合权重（看到的是 0.15–0.2）；
  `config\defaults\local_dances.lua` 的 `standin.cloth_weight` 可以改（1 会非常飘），`standin.cloth = false` 关掉物理。
  **检验布料有没有在动不能读骨骼数值**：布料每帧开头会把骨骼还原成静止姿态，模拟结果在渲染前才写入，框架的 tick 读到的永远是静止值，只能看画面。
- **每帧更新**（2026-11-27；`onBeforeRender` 在这个客户端里能接上 Lua 函数已经实测——3 秒 193 帧回调 190 次，见 `docs\photography.md`；
  替身看起来是否流畅还没在游戏里看过）：框架 tick 由加载器驱动，节流 16 毫秒碰上 Windows 15.6 毫秒的计时精度，实际约 30 次/秒，
  而且和渲染帧不同步；姿势只在 tick 里写时，一个姿势要在屏幕上停两三帧，看起来就是"替身帧数很低"。现在姿势改在每个渲染帧写
  （`ext.utils.render_beat`），tick 只负责时钟、地面和结束判断；两次 tick 之间按真实时间往前推（暂停时不动，最多推 0.5 秒）。
  客户端的 xLua 若不能把 Lua 函数变成 `UnityAction`，自动退回 tick 写姿势（每 5 秒重试一次挂接），状态见 `native_adapter.FrameStatus()`。
- **武器**（同日，**尚未在游戏里实测**）：骨架上有武器挂点（`LeftHandWeapon`、`RightHandWeapon`、`HipsWeapon`、`LeftWorldWeapon`、`RightWorldWeapon`，
  下面都没有骨骼）。真角色身上由游戏脚本带着武器走，复制体上武器会停在复制时的位置（"弓飘在旁边"）。替身上挂点下的一切和名字像武器的对象都关掉；
  `standin.weapons = true` 保留。2026-11-27 14:15 用 `probes\scripts\animation\05_model_parts.lua`（只读）看了不在战斗中的
  当前角色：5 个挂点下都是空的，13 个渲染器里没有武器。所以武器只在拔出时（比如一次攻击之后）才挂到挂点下，
  替身就是那时复制的；挂点规则正好覆盖这种情况。拔出武器时的样子还没在游戏里看过。
### 表情、镜头、音乐（2026-11-27 做完，**都还没在游戏里实测**）

歌曲包的声明可以再写三样（`build_library.py` 自动写好）：

```lua
{ id = "main", name = "5 人舞", duration = 107.0, camera = "eleventh.apc", music = "eleventh.apa",
  parts = { { name = "Airi", motion = "airi.apm", face = "airi.apf" }, ... } }
```

| 内容 | 文件 | 运行时 |
|---|---|---|
| **表情** | `motion\<段>.apf`：每帧一组形变权重（0–100），由 MMD 动作里的表情（あ/い/う/え/お、まばたき、ウィンク、笑い、困る、にこり……）换算成本游戏 `mesh_head` / `mesh_eyebrow` 的形变（`talk_a`、`eyelash_close_l`、`eyebrow_sad`……，对照表在 `vmd_extras.py` 的 `FACE_MAP`）| 替身绑定时找到脸上的形变；和姿势同一帧写 `SetBlendShapeWeight`。`standin.face = false` 关掉 |
| **镜头** | `motion\<歌>.apc`：每帧 位置、朝向/俯仰/滚转、视野、是否切镜；单位和舞者一样按腿长比例缩放（MMD 1 单位 ≈ 0.089 米）| 领舞者就位时以它的位置和朝向为舞台原点；每个渲染帧经 `ext.utils.camera_rig` 摆好相机。自由相机开着时不接管 |
| **音乐** | 游戏目录 `Mods\data\features\dance\playback\music\<歌>.apa`：float32 PCM（32 kHz 立体声），**本机数据，不进源码、不发布** | 一次性装进 Unity `AudioClip`（C# 侧 `File.ReadAllBytes` + `Buffer.BlockCopy`，Lua 不逐个样本处理），用我们自己对象上的 `AudioSource` 播放；每个 tick 和舞蹈时钟对一次，差超过 0.12 秒就跳回去；暂停跟着暂停 |

- "舞蹈控制"页有 **舞蹈镜头**、**音乐** 两个开关（选择记在 `runtime/dance_media.json`），列表里每首歌后面写着它带了哪些（表情·镜头·音乐）。
- 多人舞由**第一个就位的舞者**领：它的时钟同时驱动镜头和音乐。
- 镜头坐标的换算照 three.js 的 MMDLoader（MMD 镜头 = 目标点 + 旋转 × 距离），再套用动作转换的"绕 Y 轴转半圈"（MMD 面朝 −z，游戏面朝 +z）。
  抽查 Eleventh 第 0 帧：镜头在舞者正前方 2.95 米、高 1.75 米、回看舞者、视野 11°，和原作的长焦开场一致。
- 已有镜头的歌：BluePlanet、キスキツネ、Eleventh、Realize、Villain（素材库里没有 Hug、Anti You、Rabbit Hole 的镜头）。
  八首都有音乐：素材库的 Wwise 音频包（`.bnk`）里是未压缩的 16 位 PCM，转换时按 0 帧对齐动作 0 帧（素材库的 `catalog.json` 写明没有偏移）。
- **要在游戏里确认的**：Unity 自己的音频在这个客户端里是否可用（游戏走 Wwise 和 CRI，主相机上没有 Unity 的 `AudioListener`，播放时我们自己加一个；
  如果游戏把 Unity 音频整个关掉了，会静音但不报错）；`System.IO.File` 是否可用（不可用时改用 Lua 读文件再交给 `MemoryStream`）；
  表情形变的方向（ウィンク 对 `eyelash_wink_l` 是否左右一致）；镜头高度是否合适。

动作文件 `.apm`：第一行是 JSON 头（`format: "apm1"`、`fps`、`frames`、`bones` 骨骼名表、`root` 和 `root_rest`），后面是定长的二进制帧，
每帧 = 根骨骼位置 3 个 float32 + 每根骨骼一个四元数 4 个 float32。歌曲包在动作声明里写 `motion = "文件名.apm"`（多人舞写在 `parts[i].motion`），
文件放在 `features\dance\songs\<歌>\motion\`。不同身高的角色按髋部高度缩放根位置。

**腰部和裙子**（2026-11-27 实测后修正）：本游戏骨架是 `Hips → LowerBack → Spine`，裙摆的布料骨挂在 `LowerBack` 下面。
原先 `LowerBack` 拿的是 MMD"上半身"的整段旋转，舞者一弯腰、后仰，裙子就跟着上身一起甩起来。
现在 `LowerBack` 跟着骨盆（下半身）走，只取往上身方向 20%（`vmd_to_apm.py` 的 `WAIST_SHARE`），其余弯曲由 `Spine` 承担。全部歌曲已重新生成。

出厂带一个"测试动作"（`songs\test_motion`，由 `tools\motion\make_test_motion.py` 程序生成的 8 秒循环摇摆挥手，**不是舞蹈**），用来验证整条链路。

- **跟随地面**：舞蹈会在几米范围内走动，替身每 4 个 tick 量一次髋部正下方的地面高度并缓动过去（与起始高度相差 2.5 米以上的表面不算地面）。

### 动作转换（`tools\motion\`，2026-11-27 做了第一版）

```powershell
python LuaMod\tools\motion\vmd.py <文件.vmd>                    # 看一个 VMD 里有哪些骨骼、多少帧
python LuaMod\tools\motion\vmd_to_apm.py <文件.vmd> <输出.apm>  # 转成本游戏骨架的动作文件
```

做法：按 30 帧/秒取样每根 MMD 骨骼（贝塞尔插值）→ 在通用 MMD 骨架（`mmd_rig.json`，取自 StarResonanceTools 的 `public_profile.json`）上做正向运动学，
得到每根骨骼在模型空间的旋转 → 把同样的旋转给本游戏对应的骨骼，起点是"和 MMD 静止姿态对齐过的"本游戏姿态
（导出的姿态里，每根骨骼先转到和对应 MMD 骨骼静止时同一个方向）→ 髋部位移按腿长比例缩放（本角色 ÷ MMD ≈ 1.11）。

- **整库一次建好**：`python LuaMod\tools\motion\build_library.py`（可加 `--only id,id`）逐首转换身体、表情、镜头，生成歌曲包、在 `layout.lua` 登记，重复执行不会重复登记。
  加 `--music` 同时把音乐抽到**游戏目录**的 `Mods\data\features\dance\playback\music\`（八首约 280 MB，不放进源码目录：部署脚本每次会整棵复制 `Mods`，而且这些是别人的录音）。
  单独转换：`python LuaMod\tools\motion\vmd_extras.py face|camera|music <源文件> <输出>`。
  歌曲包按人数分两组存放：`songs\solo\<id>`、`songs\group\<id>`（包管理支持这一层，为的是任何目录不超过 8 个子目录）。
- 已转换（2026-11-27）：单人 **Hug、Anti You、BluePlanet、Rabbit Hole、Catch The Wave**（腿由 IK 解出，见下）；多人 **キスキツネ**（2）、**Eleventh**（5）、**Realize**（5）、**Villain**（2）。
  九个条目（含测试动作）都在游戏里起播过；其中 Hug 和 Eleventh 看过多个时间点的画面，姿态和走位正常（截图在 `probes\results\ui\`），其余六首只确认了能加载和播放，没有逐首看过画面。
- **Catch The Wave 的腿是解 IK 得到的**：它给了大腿（`足`）和脚踝（`足首`）、脚的 IK 目标（`足ＩＫ`），却没有膝盖（`ひざ`）。转换器每帧做一次解析的两节骨 IK：从髋关节到 `足ＩＫ` 的距离按余弦定理求膝盖位置，膝盖朝向取有关键帧的大腿所指的前方，脚踝沿用它自己的关键帧。用三首腿和 IK 都有关键帧的歌（Hug、BluePlanet、Eleventh/Airi）对照过：解出来的膝盖和原关键帧平均差 2–3 厘米。素材库里没有它的音乐包，所以没有音乐。
- 多人舞的每个分段自带舞台上的位置，所以编舞要用队形**"动作自带走位"**（所有人从同一点出发）；用别的队形会在自带走位上再叠一层偏移。
- **转了身体 20 根和手指 30 根骨骼**（每个文件 50 根），另有表情、镜头、音乐（见上文，`vmd_extras.py`）。本游戏的手指从小指数起：`Finger01` 小指 … `Finger04` 食指，`Finger05` 拇指。
- **脚只按朝向对齐**：角色穿高跟，脚骨比 MMD 的陡得多，照着斜度对齐会把脚尖翘起来。
- **腿**：有 `足`、`ひざ` 关键帧就直接用；没有膝盖但有 `足ＩＫ` 的，转换器解 IK（上一条）；两样都没有的会被拒绝并说明原因。
- 手臂和手指的"滚转"是按最短弧对齐的，没有逐根核对过，如果看到手腕或手指拧着就是这里。`vmd_to_apm.py --check` 会列出每根骨骼为了对齐转了多少度。
- 每加一首歌：在 `build_library.py` 的 `LIBRARY` 里加一行再运行；或者手工转换 → 建 `songs\<组>\<id>\code\package.lua` 和 `motion\` → 在 `layout.lua` 登记 `ext.dances.<id>_package`。

### 还没做的

1. **只有 IK 的动作**：已支持（Catch The Wave）。脚尖 IK（`つま先ＩＫ`）还没有解，脚踝用的是自己的关键帧。
2. **表情、镜头、音乐**：已做（见上文），待游戏内实测。
3. **队伍之外的角色**：候选是 `CreateUIHeroEntity`（游戏用来展示角色的本地实体），入参结构体还没查。

## 舞台（`features\dance\venue`，菜单"舞蹈 → 舞台"）

解决"找不到合适的地方跳"：只测量和标记，**不移动角色**（要过去就走过去）。

| 模块 | 文件 | 职责 |
|---|---|---|
| `ext.dances.venue_page` | `venue_page.lua` | 页面 |
| `ext.dances.venue` | `venue.lua` | 平整度、找平地、舞台位置存档、引导、站位预览、贴地站位 |
| `ext.dances.world` | `world.lua` | 读游戏：角色位置朝向、场景名、某点的地面高度（只读） |
| `ext.ui.world_markers` | `system\interface\layout\code\world_markers.lua` | 场景标记：把世界坐标投到屏幕覆盖层上；出了屏幕就贴边并带箭头 |

- **脚下平不平**：以角色为中心取 13 个点量地面高度。高低差 ≤ 0.15 米算平整，≤ 0.4 米算基本平整。测量半径跟着选中的编舞的队形走（至少 1.5 米，默认 2 米）。
- **找平地**：从角色向外每 3 米一圈找到 36 米，每帧最多 16 条射线；取最近一圈里最平的一处（高低差 ≤ 0.25 米、与角色高度差 ≤ 8 米），
  给一个引导标记，走到 1.2 米内自动结束。
- **保存这里 / 引导到选中**：位置按场景保存在 `Mods\data\features\dance\playback\state\dance_venues.json`（最多 24 个），以后可以引导回去。
- **指定舞台**：只对**没有当前角色**的编舞生效，整组在该位置按保存时的朝向演出；离开 40 米以上或换了场景就不生效，回到"在你面前演出"。
  有当前角色的编舞永远对齐到玩家脚下。
- **显示站位**：把选中编舞每一位的落脚点标在场景里。
- **贴地**：舞台页启用时，演出的每个替身都站在自己脚下的地面上，而不是统一用玩家的高度（`venue.Placements`）。

"地面高度"取的是该点最高的实心表面，石头、树干也算，所以有障碍物的地方会被判成不平——这正是想要的。
