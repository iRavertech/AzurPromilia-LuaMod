# LuaMod 框架说明（`Mods\`、`panel\`、`tests\`）

`Mods\` 下的受管 Lua 根、游戏外面板 `panel\` 和离线测试 `tests\` 的说明。
目录总览和启动方法见 `README.md`；按模块的文档索引见 `docs\INDEX.md`。

---

## 一、系统级架构（受管 Lua 根，移植自 StarResonanceTools）

Lua 侧和 StarResonanceTools 的 Lua 根 同构：根部只有 `system`、`features`、
`ext_preload.lua`（外加加载器要求的 `main.lua` 垫片、旧脚本目录 `mods\`、运行状态 `data\`）。

### 启动链路

```
注入器  ->  Mods\main.lua  ->  ext_preload.lua（受管引导，全局唯一所有者）
  1. 发布帧节拍 UpdateBeat / LateUpdateBeat，接管 LUAMOD_TICK
  2. 安装旧 LUAMOD API（Mods\mods\*.lua 继续可用；即使下面几步失败也可用）
  3. 读 system\storage\layout.lua -> 路径服务 -> 校验必需模块齐全
  4. 在 package.searchers[2] 安装自有搜索器（只接管 ext.* / config.*）
  5. 启动服务宿主（日志、勾选队列） -> ext.loader 事务式加载"核心 + 已勾选模块"
```

**时机约束（踩过的坑）**：加载器是在 `CS` 全局一出现就跑 `main.lua` 的，而那一刻游戏的 `new LuaEnv()`
还没执行完（调用栈是 `LuaEnv..ctor → DoString("Init")`），xLua 的生成包装还没登记。这时访问任何
`CS.<类型>`，xLua 会走被裁剪的反射路径并把这个残缺绑定记一辈子，游戏自己的 Lua 再用该类型就是空的
（实测表现：游戏卡顿、WASD 失灵）。所以冷启动时第 1–4 步只跑纯 Lua，第 5 步延后 90 个加载器 tick
（约 1.5 秒）再执行；重载一个已经跑起来的实例则立即加载。`Mods\mods\*.lua` 里的旧脚本同样在构造函数里
执行，**加载时不能碰 `CS.*`**，要用 `LUAMOD.cs_ready()` 把关。

### 目录与模块 ID

| 位置 | 内容 |
|---|---|
| `system\bootstrap` | `ext.loader`（事务式重载/回滚/降级）、`ext.entry`、旧 API 兼容层 |
| `system\storage` | `layout.lua`（模块 ID → 物理路径的唯一映射）、`ext.utils.paths`、`ext.services.storage` |
| `system\lifecycle` | 受管监听器 / 槽位 / 实例作用域（`ext.foundation.lifecycle.*`） |
| `system\loading` | `ext.activation.selection`（勾选、持久化、队列）、依赖解析、`lua_catalog.lua` |
| `system\services` | `ext.services.host / logs / clock / reload_scope`；`contracts`（游戏接口登记）、`leases`（角色与相机的接管租约）、`input_block`（暂停游戏操作，多个功能共用） |
| `system\shared` | `ext.utils.lifecycle`（钩子与清理归属）、`keyboard`、`beat`、`render_beat`（每渲染帧回调）、`camera_rig` / `camera_math`（接管主相机）、`json` |
| `system\interface` | `ext.ui.feature_registry`（页面与导航登记）、`ext.ui.feature_menu`（与渲染无关的菜单）、管理页面、`ext.ui.remote_panel`（面板桥）、运行参数 |
| `system\config` | `ext.utils.config`、默认勾选 |
| `features\<领域>\<功能>\code` | 功能模块；状态写到 `data\features\<领域>\<功能>\state` |
| `features\<领域>\<功能>\module.lua` | 这个功能的模块清单（纯数据，只给 `tools\registry\build_registry.py` 读，游戏里不加载） |

规则沿用源项目：`ext.*` / `config.*` 是稳定接口，物理位置只在 `layout.lua` 里改；每个目录最多 8 个
直属子目录；模块改了什么（替换函数、监听器、资源）都登记到 `ext.utils.lifecycle`，卸载时逐项确认。

### 与源项目的差异

| 源项目（tolua） | 本项目（xLua + 注入） |
|---|---|
| `UpdateBeat`（引擎提供） | 引导自建同名节拍，由加载器的 `LUAMOD_TICK` 驱动，接口一致 |
| `cjson` | 客户端没有，自带 `ext.utils.json`（纯 Lua） |
| `System.IO.Directory` 建目录 | 纯 Lua 不能建目录：状态目录随包带 `.keep`；缺目录时返回错误而不是崩 |
| F4 同根重载 | 面板"运行状态"页的"重载模块"；加载器的 F8 = 完整重载（连引导一起） |
| F1 菜单（游戏内 uGUI 窗口，F1 打开） | 菜单逻辑 `ext.ui.feature_menu` + 游戏内 uGUI 窗口，按 `;` 打开；另有游戏外面板作备用 |
| `lua_root.txt` + 多根切换 | 单根，就是 `LUA_MOD_DIR` |
| 授权、云端更新、心跳、probe 队列 | 未移植 |

### 加一个功能模块（2026-11-27 起用模块清单）

1. 文件放 `features\<领域>\<功能>\code\xxx.lua`，在同一功能目录的 `module.lua` 里声明：模块 ID、文件、
   `requires`、是否可勾选和名字、是否默认勾选，有页面的再声明页面（字段见 `tools\registry\README.md`）。
2. 运行 `python LuaMod\tools\registry\build_registry.py`：它把清单写进 `layout.lua`、`lua_catalog.lua`、
   `feature_registry.lua` 和默认勾选里各自的 `-- >>> features` 区块。区块外的条目（框架自己的、automation 的
   `install.py` 管的）不动。页面放在菜单哪一栏（`navigation`、`base_order`）仍手写，工具只检查有没有漏。
   离线测试会比对区块和清单，忘了运行就报错。
3. 模块里用 `lifecycle.InstallHook / AddCleanup`、`ext.foundation.lifecycle.listener` 登记自己改动的东西。
   一个函数同一时间只归一个模块替换：另一个模块已经替换过的函数，`InstallHook` 直接拒绝并说出是谁
   （`lifecycle.HookHolder(表, 键)` 可以先问）；模块直接改写函数表、事后才被发现撞车的，记一条警告。
4. 需要界面：模块里 `require("ext.ui.feature_menu").RegisterPage(页面, { Describe = ..., Invoke = ... }, 模块ID)`
   （清单里把 `ext.ui.feature_menu` 写进 `requires`）。面板会自动多出这一页。需要可保存的开关时在 `options.lua` 登记。
5. 用到游戏自己的类型（`CS.Lens…` 之类）：先在 `system\services\code\contracts.lua` 登记成一条契约
   （类型路径、要用的成员、谁在用、在哪核实过），模块里 `contracts.Resolve("名字")` / `Require` 取用。
   接口没了只停用用到它的功能，原因显示在"运行状态"页。登记表里只放已经用探针核实过的，未核实的写明。
6. 要接管一个角色显示的东西（隐藏本体、驱动姿势）：先 `ext.services.leases.Acquire(角色, 模块ID)` 拿租约，
   别的模块拿着时就让出并说明原因；卸载时 `ReleaseAll(模块ID)`。

### 启用 / 停用、重载、日志

- 在面板"管理 → Lua 启用管理"里双击条目即可启用/停用（前置自动带上，失败自动回滚）。
  勾选保存在 `Mods\data\system\config\settings\lua_enabled.json`。
- 模块加载失败 → 回滚到上一份可用勾选；清理失败 → 进入 `degraded`，保留未清理项，修好后重载重试。
- 日志：`Mods\luamod_lua.log`（可直接 tail 的文本）和 `Mods\data\system\services\logs\<日期>.jsonl`（结构化，保留 7 天）。
  启动诊断：`Mods\data\system\services\state\loader_startup.json` / `services_startup.json`。
- 自带功能 `ext.diagnostics.environment`（默认关，面板里叫"运行环境探测"）：只读地检查 xLua 能访问哪些类型、
  输入和原生桥，结果写 `Mods\data\features\utilities\diagnostics\state\environment_report.json`。
  要做游戏内窗口层，先看这份报告。

### 离线测试

```powershell
python LuaMod\tests\run_tests.py
```

把游戏的 `xlua.dll` 当普通 Lua 5.3 库加载进 Python 进程（不启动、不注入游戏），在临时目录的副本上跑：
语法与布局一致性检查；冷启动（含"等待期间不得访问 CS"）、旧 API、启用/停用、重载、加载失败回滚、
清理失败恢复、舞蹈入口、菜单与面板桥、探针服务、游戏内窗口（布局、命中、双击、开关）、游戏接口契约、
彻底卸载等 400 多项断言；注册表区块与模块清单是否一致；
面板脚本的无窗口自测；
以及一次"按出厂默认勾选、不带任何夹具"的冷启动冒烟。
`CS` 是桩，所以**游戏内的 CS 访问、xLua 类型可达性不在覆盖范围内**。

---

## 二、界面（用分号键 `;` 显示/隐藏）

游戏的 F 键基本都被原生功能占了，所以操作入口是鼠标操作的菜单，按 **`;`** 开关。菜单逻辑只有一份
（`ext.ui.feature_menu`：有哪些页面、每页显示什么、能点什么），有两个渲染器同时跟随同一个显示开关：

### 游戏内窗口（主要）

直接用游戏自己的 uGUI 画在游戏画面里（`ext.ui.ingame_menu` + `ext.ui.menu_layout` + `ext.ui.ugui`）。

- 按 `;` 出现在画面左上，再按一次或点右上角 × 关闭。打开期间自动解锁并显示鼠标，关闭时还原。
- 左边点页面切换；按钮单击执行；**列表项双击执行**（第一下变色表示选中，0.5 秒内再点一下才执行）；
  列表长了用滚轮。底部一行显示上一次操作的结果。
- 页面和面板完全一样：运行状态、Lua 启用管理、舞蹈控制、探针、运行环境探测。
- 触发重载的操作（比如启用一个模块）会让窗口闪一下再回到原来的页面，属于正常现象。

实现上分三层：`menu_layout` 是纯计算（菜单快照 → 绘制指令 + 点击区域，可离线测试），`ugui` 是唯一接触
`UnityEngine` 的文件，`ingame_menu` 负责开关、鼠标命中和调用菜单。点击不用委托回调，而是每帧读鼠标位置自己做命中。

在这个客户端里实测得到、已经写进代码的几件事（探针脚本在 `probes\scripts\ui\`）：

- uGUI 的创建、组件、属性全部可用；旧版 `UI.Text` 配系统字体"微软雅黑"能正常显示中文，TMP 配游戏自带字体也行。
- **鼠标指针**（2026-11-27 修正）：在大世界里游戏每帧都会把指针重新锁住，直接改 `Cursor.lockState` 留不住（表现就是"要按住 Alt 才能动鼠标"）。
  现在走游戏自己的开关 `CS.Lens.Framework.Managers.InputManager.SetCameraFollowMouse(false)`（按住 Alt 走的就是它）：3 帧内指针自由、镜头不再跟鼠标，
  关菜单时调回 `true`，游戏自己重新锁定。打开菜单时指针本来就是自由的（开着游戏页面）则什么都不切。
- **按键和点击**（同日修正）：本框架的 tick 不是每个渲染帧都跑，而 `GetKeyDown` / `GetMouseButtonDown` 只在按下的那一帧为真，所以以前大部分按键被漏掉，
  看起来像"`;` 反应很慢"。现在用"按住状态的变化"判断（`keyboard.Edge()`、`ugui.Pointer`），一次按下恰好触发一次。
- **tick 保活**（2026-11-27）：加载器只在游戏调用框架所在的 Lua 状态时推 tick，而游戏并不总在调用。当天两次出现 tick 停了好几分钟、
  游戏照常运行的情况（`;` 没反应，探针服务也不回应），两次都发生在最后一个每帧回调撤掉之后。
  - 现在面板桥（`ext.ui.remote_panel`）常驻挂一个空的每帧回调（`ext.utils.render_beat`），让 Unity 每帧都进一次这个 Lua 状态。
  - 加载器若仍超过 0.5 秒、并且连续 20 帧没推 tick，就由这个回调代跑（每秒最多 30 次），加载器恢复后交还；进出都记一行日志。
  - 代跑要靠启动脚本 `ext_preload.lua` 里 tick 的防重入保护（`tick_guard`），这个保护**要重启游戏才生效**。
  - 状态见 `remote_panel.TickStatus()`。
- **点击不传给游戏**（2026-11-27，**尚未在游戏里实测**）：以前在菜单上点按钮，游戏同时把这一下当成攻击。现在鼠标停在窗口上时，
  用游戏自己给内部窗口用的开关 `InputManager.ForbidInput(true, 原因, 当前输入表)` 暂停游戏操作，移出窗口或关菜单时解除。
  这个开关按"原因"分别计数，本框架只用游戏运行时不会用到的 `RuntimeDebugWindow`（游戏的运行时调试窗口），解除时只解自己的；
  解除后这个原因若还在，再调游戏的 `ForceCleanForbidInput(原因)` 清掉；模块卸载时无条件再清一次。
  `config\defaults\panel.lua` 的 `block_game_input`：`"hover"`（默认，只在鼠标在窗口上时）、`"open"`（菜单开着就一直暂停，包括走路）、`"off"`。
  核实用的探针：`probes\scripts\input\04_forbid_input.lua`（不带参数只读；`apply=true` 关 3 秒再恢复）。
- **首次呼出**（同日）：窗口在模块加载 1.5 秒后就在后台建好并隐藏，以后只切换显隐，实测呼出在 1 帧内完成（以前第一次要现建画布、字体和约 150 个对象）。
  刷新时逐个复用对象，只写变化的属性；只向当前页面要内容。
- **圆角**：运行时生成一张圆角贴图做九宫格（`Texture2D` + `Sprite.Create` 可用），窗口、卡片、按钮、选中条都用它；生成失败就退回直角。
- `Input.mousePosition` 可用。
- 渲染是线性色彩空间，且**不会**替叠加层转换顶点色，所以颜色要先转成线性值再给。
- 叠加层在暗部只有少数几个可显示的亮度（0、63、82、93、102、108、122、129、137 / 255），
  中间的值会按通道跳到相邻一级，深色因此发黑、偏色。配色全部选在这些台阶上，面板一律不透明。

还没验证的：真实鼠标点击的手感（今天的验证都是脚本驱动的，没有人实际点过新界面）、打开菜单时点击会不会同时传给游戏（攻击）。

### 游戏外面板（备用，`panel\`）

一个**游戏外的置顶小窗口**，内容和游戏内窗口相同，适合放在第二块屏幕上或调试时用。

- **怎么开**：用 `panel\启动游戏模组.bat` 启动（管理员、开游戏之前）。它做三件事：把 `LuaMod\Mods` 部署到
  游戏目录 → 在后台启动面板（初始隐藏）→ 调用加载器自己的 `LuaMod\inject.ps1` 等待注入。
  进游戏后按 **`;`** 显示面板，再按一次隐藏。托盘里有图标，右键可"显示面板 / 退出"。
- **注意**：顶层的 `启动注入.bat` 只负责注入，**不部署框架、也不启动面板**。只用它的话，游戏里跑的是上次部署的
  框架（游戏内窗口照常能用），只是没有这个外部面板。面板没开时可以手动双击 `panel\打开面板.bat`；
  改了 `LuaMod\Mods` 之后只想部署不想注入，用 `panel\start.ps1 -NoInject -NoPanel`。
- **按键在哪检测**：`;` 是游戏里的框架读的（`UnityEngine.Input`），只在游戏窗口有焦点时生效，
  不注册全局热键，不影响在别的程序里打分号。面板自己有焦点时按 `;` 也会隐藏。
  改键：`Mods\system\interface\panels\config\defaults\panel.lua` 的 `toggle_key`（Unity `KeyCode` 名字）。
- **有什么**：左边是分类和页面，右边是该页的状态、按钮和列表（列表项双击执行）。
  - 管理 → 运行状态：框架阶段、模块健康状态、"重载模块"。
  - 管理 → Lua 启用管理：双击启用/停用功能模块。
  - 舞蹈 → 舞蹈控制：选舞、播放/停止（启用了舞蹈入口才出现）。
  - 高级与诊断 → 运行环境探测（启用后出现）。
- **关闭窗口**：游戏在运行时点 × 只是隐藏；要真正退出用托盘菜单。游戏退出两分钟后，后台启动的面板会自己退出。

### 局限

- 它是盖在游戏上面的独立窗口，不是画在游戏里的。**独占全屏**模式下它会被游戏挡住，请用窗口化或无边框窗口。
- 游戏把鼠标锁在视角控制上时，要先用游戏自己的方式呼出鼠标（多数游戏是按住 Alt）才能点面板。
- 在游戏的聊天框里打分号也会触发显示/隐藏（游戏内读键分不出是不是在打字）。
- 点击到生效有 0.1–0.3 秒延迟（文件轮询）。

### 原理

客户端没有 socket 库，纯 Lua 也画不了界面，所以两边通过 `Mods\data\system\interface\panel\` 下两个小文件通信：

| 文件 | 方向 | 内容 |
|---|---|---|
| `state.json` | 游戏 → 面板 | 菜单快照（分类/页面/状态/按钮/列表）、`visible`、心跳、上一条指令的结果 |
| `command.json` | 面板 → 游戏 | 一次点击 `{id, page, action, argument, issued_at}`；游戏读到即删，超过 10 秒的指令作废 |

面板只负责画和转发，所有逻辑都在 `ext.ui.feature_menu` 后面的各功能模块里；将来做游戏内窗口时复用同一套
`Describe / Invoke`，功能模块不用改。`panel.ps1` 必须保持 **UTF-8 带 BOM**（Windows PowerShell 5.1 的要求）。

---

## 三、探针（`ext.services.probe` + `probes\probe.py`）

用来**在游戏里跑一小段诊断代码并拿回结果**，回答"这个类型能不能用""这个管理器里有什么"这类只有运行时才知道的问题。
结构照搬源项目的 probe 服务：请求队列 → 认领 → 协程分帧执行 → 回执与结果。

```powershell
python LuaMod\probes\probe.py status                    # 服务状态
python LuaMod\probes\probe.py list                      # 已登记的探针
python LuaMod\probes\probe.py run ui_reachability       # 运行已登记探针
python LuaMod\probes\probe.py eval LuaMod\probes\scripts\example.lua   # 临时脚本
python LuaMod\probes\probe.py eval -e "local ctx = ...; return ctx.Lookup('UnityEngine.Screen') ~= nil"
python LuaMod\probes\probe.py cancel                    # 取消正在运行的探针
```

游戏要开着并且框架已加载；结果直接打印，同时留在 `Mods\data\system\services\probe\results\<id>.json`（保留最近 200 个）。
面板"高级与诊断 → 探针"页也能看状态、双击运行已登记探针。

- **已登记探针**（`features\utilities\diagnostics\probes\*.lua`，登记表 `config\defaults\probes.lua`，每次请求现读，加探针不用重载）：
  `ui_reachability`（做游戏内界面需要的类型和静态成员）、`cs_types`（任意类型清单）、`lua_environment`（游戏 Lua 环境的全局和已加载包）。三个都是只读的。
- **探针怎么写**：文件返回 `function(ctx, args) ... return 值 end`；临时脚本则是一个 chunk，用 `local ctx, args = ...` 取参数。
  `ctx.Log` 记日志、`ctx.Yield / Frames / Wait` 分帧、`ctx.Lookup("UnityEngine.X")` 安全查类型、`ctx.Try` 捕获错误、
  `ctx.OnCleanup` 登记收尾（无论怎么结束都会执行）、`ctx.ExportJson` 额外导出、`ctx.Native` 原生桥。
- **保护措施**：一次只跑一个；单帧超过两千万条指令直接判失败（死循环不会卡死游戏）；默认 30 秒超时；
  重载会取消正在跑的探针并留下 `cancelled` 回执；上次没跑完的请求标记为 `interrupted`，绝不重放；
  超过 120 秒的旧请求作废；同一个 id 不会执行两次。探针在运行时，排队中的模块勾选变更会等它结束。

### 已探明的事实（2026-11-26，游戏内实测）

- `ui_reachability`：53 个类型全部可达，包括 `GameObject / RectTransform / Canvas / UI.Text / UI.Image / UI.Button /
  TMPro.TextMeshProUGUI / EventSystem / Cursor / GUI`；`typeof` 可用。
- 静态成员可读：`Screen` 2560×1600、`Screen.fullScreen = true`、Unity `2022.3.62f3`、`Input.mousePosition` 可用、
  `Cursor.lockState = Locked` 且不可见、`EventSystem.current` 用的是 `InputSystemUIInputModule`。
- 结论：**游戏内用 uGUI 画界面可行**，随后用 `probes\scripts\ui\` 下的 `write_objects / text_mouse_cursor / color_calibration`
  验证了创建对象、文字、鼠标、光标和颜色，游戏内窗口就是据此做的（见第二节）。`ui\menu_shot.lua` 可以让游戏截一张菜单的图。

**写探针之前先读 `probes\PROBE_RULES.md`（探针开发规范）**：位置与命名、副作用分级（只读 / 临时可逆 / 禁止）、
分帧与上限、写法约定、提交前自查。`tests\run_tests.py` 会检查探针文件头和可编译性。

---

## 四、功能说明（已移到 `docs\`）

各功能的说明按模块放在 `docs\` 下，入口是 `docs\INDEX.md`：

- 舞蹈（播放、编舞、替身、动作转换、舞台）：`docs\dance.md`
- 便捷工具（截图、隐藏界面、帧率）：`docs\toolkit.md`

---

## 五、游戏自带的调试界面（2026-11-27 探测，客户端 1.0.0.30 / 1.0.1.1）

结论：**代码和框架都在客户端里，但玩家这一版（Release）没有任何调试窗口被实例化，也没有热键能呼出来。**

一句话：**写的人手很全，是给研发/QA 的一整套工具；但发到玩家手上的这一版把它们拆得只剩骨架——窗口类在，宿主对象一个都没实例化，GM 命令台整条链路在运行时根本不存在。**

### 静态证据（不进游戏就能看到）

`AzurPromilia_Data\globalgamemanagers.assets` 是 MonoScript 名表（`类名 / 命名空间 / 程序集` 三元组，共 16,257 条），
里面有 495 个名字带 debug/gm/console/cheat 的脚本，其中 `Azur.Gameplay.GM.*` 一个命名空间就 167 个类。

运行时按类名逐个查（`native.class`，能区分"编进来了"和"只在名表里"）：

| 层 | 类 | 运行时在不在 |
|---|---|---|
| GM 命令台 | `Azur.Gameplay.GM.GMCommandExecutor`、`GMToolManager`、`GMCommandExecutor_Character/_Lua/_World`、`AzurGMEnterPageUI`、`GMCommandDataRegistry` | **全部 not found（被裁掉）** |
| 运行时调试窗口 | `Lens.Tools.RuntimeDebug.Systems.RuntimeDebugSystem`、`RuntimeDebugActionHelper` | 在 |
| 同上（窗口本体） | `Lens.Tools.RuntimeDebug.DebugInput`、`RuntimeDebugWindowBase`、`RuntimeDebugWindowSettings` | **not found（窗口 UI 那层被裁掉）** |
| 大世界可视化调试 | `VisualizeDebugSystem`、`DebugSystemPanel`、`AOIDebugPanel`、`WorldAssetLoadDebugPanel`、`VisualizeDebugSetting` | 在 |
| 大世界调试页 | `Lens.Gameplay.Modules.BigWorld.UI.DebugPanel`、`DebugFormationPanel`、`DebugSkillBtn` | 在 |
| 同上被裁 | `DebugSystemPanel`(BigWorld)、`DebugBattle`、`BattleDebugLuaUtility`、`Manager.DebugManager`、`Lens.Gameplay.UI.PageFps` | not found |
| 战斗调试 | `Lens.Gameplay.Modules.BigWorld.DebugCmdManager`、`BattleDebugAction` | 在 |
| 渲染叠加 | `Lens.Gameplay.Tools.RuntimeDebug.RuntimeDebugOverlay` | 在（`s_instance = nil`） |

`level0`（启动场景）里有隐藏入口的整套控件名：`DebugEnter`、`DebugEnterToggle`、`DebugBundleEnterButton`、
`DebugBundleEnterTips`、`EntryTypeSelect`、`PlatformSelect`、`EnvList`、`CustomBundleHostInputField`，
配合文案 `Enter Game - Debug Bundle` / `[Debug] EntryType` / `[Debug] Platform` / `Select Server Environment`，
可选值 `master / alpha / beta_ce / beta_pv / beta_uwa / release / beta_release / beta_bw`（环境）、
`chs / en / jp / cht / kr`（语言）、`windows / android / ios / ps5 / harmony`（平台），
另有 `Enable TLS`、`EnableKcp`、`ShaderLogEnable`、`HotUpdateToggle`、`SimulatorEnableToggle`、`BranchSelect`。
这是**进"调试包/指定服务器环境"的入口**，不是游戏内调试台。

### 运行时实测（探针 `probes\scripts\debug\`）

- `debug_layer_inventory`（L0）：`Debug.isDebugBuild = false`、`developerConsoleEnabled = false`、`Application.isEditor = false`。
  URP 的 `UnityEngine.Rendering.DebugManager` 类型存在，但 `displayRuntimeUI = false`（渲染调试器没起来）。
- 实例全空：`VisualizeDebugSystem.m_instance = nil`、`RuntimeDebugOverlay.s_instance = nil`、
  `RuntimeDebugSystem.runtimeDebugUI / settings = nil`；`VisualizeDebugSystem.Debug_Panel_PREFAB_PATH`
  常量是 `UI/Pages/debugSystemPanel.prefab`（面板本体在这个包里，只是没人拉起来）。
- `scene_debug_objects`（L0）：遍历 63,390 个已加载 GameObject（含未激活），名字里带 debug/gm/console/cheat 的
  只有 `pre_Base_GMjRjlMX...` 这种资源代号——**没有任何调试窗口对象**。

### Lua 侧那 22 个动作到底干什么

模块 `debug`、`debug.debugActions`、`debug.index`、`debug.luaExternalDebugger`、
`debug.registerRuntimeDebugActions` 在启动时就加载了，动作注册进 `RuntimeDebugActionHelper` 的缓存，
等着有窗口来画。用 `string.dump` 读字节码常量可以看出每个动作的实现：

| 动作 | 实际做的事 |
|---|---|
| `SendGMCommand` | 按空格/分隔符切命令串，组 `CSProtoGMCommand`，经 `L_Net.sendMessage` 发给服务端；参数不合法只打印 `[SendGMCommand] invalid command`。**校验在服务端**，客户端说了不算 |
| `exeLuaScriptString` | `load(脚本字符串)()`——在游戏 Lua 环境里执行任意代码（调试窗口的"执行 Lua"框） |
| `showLogConsole` | 切 `UnityEngine.Debug.developerConsoleVisible`，但外面套了 `isDebugBuild` 判断，Release 里等于空操作 |
| `setUIVisible` / `getUIVisible` | 整个 `[UI Root]` 的 `SetActive`，用来排查 UI 遮挡 |
| `changeModelObjShow` | 在父节点下 `GetComponentsInChildren(Renderer)` 全量开关，隐藏模型 |
| `changeLightObjShow` | 同上，对象是 `Light` |
| `changeEffectObjShow` | 同上，对象是 `ParticleSystem` |
| `changeGuideActive` | 切 `G_GuideManager.isActivateGuide`，即关掉新手引导 |
| `setLanguage_debug` | `C_I18NManager.SetLanguage` + `C_I18NConst` 解析语言标记，运行时切语言 |
| `startWebRuntimeInspector` | 起 **Proxima** 运行期 Web 检查器：随机端口 + `randomPW9` 随机口令、可选 HTTPS、连接 UI 与状态 UI，浏览器连上去能看 GameObject/组件、跑命令 |
| `stopWebRuntimeInspector` | 停掉上面那个，弹一条 `notice_ProximaInspector_04` |
| 其余 10 项是布尔 | `isModelOpen` / `isLightOpen` / `isEffectOpen` / `isUIOpen` / `isShowLogConsole` / `isDamageText` / `refreshPet` / `enableMapPointTeleport` / `isOpenUwaLauncher` / `isUpdateAutoOpenPageActivitySevenDaySign`，都是对应 Toggle 的当前值 |

### 大世界可视化调试（`Lens.Gameplay.Tools.VisualizeDebugTool`）

编进来了、没实例化，但成员很完整：

- `VisualizeDebugSystem`：`SetActive`、`Register`、`RegisterRuntimeDebug`（把自己注册进 RuntimeDebugSystem）、
  `ManualUpdate`、`CheckDirty`、`AOIPanel` / `AssetPanel` / `AssetLoadInfoPanel` / `DPSRecordPanel` / `InputPanel` /
  `MovieCapturePanel` / `RogueDebugPanel` 的取用接口、`GetDebugSystemPanel`、`GetTextProvider`。
- `DebugSystemPanel`：分页容器，字段就是各页——`aoiDebugPanel`、`assetPanel`、`assetLoadInfoPanel`、
  `dpsRecordPanel`、`infoInputDebugPanel`、`movieCapturePanel`、`rogueDebugPanel`、`PreviewPanel`、`dragMenu`，
  外加 `IsHUDActive` / `SetHUDActive`（HUD 开关）和 `SwitchCategory`。
- `AOIDebugPanel`：AOI 范围与加载块、NPC/敌人/物品实时计数、生物与阴影 LOD 距离、动画与行为树开关、
  帧率、并行加载块数、`OnAOIUnloadAllBlock`（一键卸块）、`OnUseLua`。
- `WorldAssetLoadDebugPanel`：按预设批量加载实体压测，`OnParallelCountInputFieldValueChanged` 调并行数。
- `DebugPanel`（BigWorld）：实体列表 → 详情 → 动画帧步进/回放（`UpdateAnimationInfo`、`ShowAnimationNode`）、
  `ChangeGameSpeed` 改时间缩放、`DebugSkillBtn` 直接放技能（`skillID`/`cd`/`chargetCnt`）。
- `DebugFormationPanel`：拿 `tableFile`/`weaponTable` 直接改编队数据。
- `AOIGroupedDebugHelper`：`GetAOIRangeVisualization`、`GetPerformanceReport`、`ValidateGroupConfig`。

### 战斗调试 `DebugCmdManager`（一直在，xLua 与原生桥都能调）

- `SetDaddyMode` / `BecomeDaddy` / `IsDaddy` / `RemoveFromDaddy`（源码里就叫"爹模式"）、
  `SetIsInfiniteCooldown`、`SetEntityCoolDownScaler`、`Cmd`。
- 22 个屏蔽开关字段：`blockHeroEffect`、`blockHeroSkillEffect`、`blockHeroElementEffect`、`blockHeroBulletEffect`、
  `blockMonsterSkillEffect`、`blockMonsterElementEffect`、`blockMonsterBulletEffect`、`blockPetSkillEffect`、
  `blockPetElementEffect`、`blockPetBulletEffect`、`blockKiboEffect`、`blockEnvironmentEffect`、`blockDamagePerformance`、
  `blockSkillSound`、`blockSkillTimelineBehavior`、`blockTimelineCutin`、`blockBattleUI`、`blockSystemUI`、
  `blockBattleMovementLod`、`blockCliffProtect`，另有 `showAllUnlockedModules`、`transferTargetPrint`。

### 引擎/性能类外挂工具（这些是独立 dll，都在包里）

`RuntimeInspector.dll`、`Proxima.dll` + `proxima-websocket-sharp.dll`（`Proxima.ProximaInspector` 运行时可达，
有 `Run`/`Stop`/`Port`/`Password`/`UseHttps`/`RegisterCommands`/`TryInvoke`）、`OverdrawForURP.dll`（overdraw 可视化）、
`AVProMovieCapture` + `Unity.Recorder`（录屏/录制）、`Unity.MemoryProfiler`、`AssetPerfCheck.Runtime.dll`、
`Poco.dll`（U3D 自动化测试）、`GBG.PlayableGraphMonitor`、`StreamixDebugWindowIds`
（流式加载调试窗分组：Hub/Control/CullingFunnel/LodEvaluator/VisibilityResolver/Capacity/Pipeline/Events/Logs/Perf/Diagnostic）。

### 所以

- 游戏自带的"能改东西"的面板在这版里**不能用**：GM 命令台的类根本不在运行时镜像里；
  `DebugEnter` 那套是启动场景里进调试包的入口，跟游戏内调试台不是一回事。
- 唯一"活着"的调试能力是数据面：`RuntimeDebugActionHelper` 的动作缓存、`DebugCmdManager` 的开关、
  `VisualizeDebugSystem` 的实现体——都要么没 UI，要么没实例。
- 想让它真的出现在画面上，得自己造宿主：`VisualizeDebugSystem` 有 `Debug_Panel_PREFAB_PATH`（现成预制体路径）+
  `SetActive`/`GetInstance`，是三条路里最省的一条；`RuntimeDebugSystem` 则缺 `InitUI` 依赖的窗口预制体。
  这两条都属功能模块（L2），不能拿探针试。

### 换装是两套系统，别混（2026-11-27 修正）

玩家自己的角色和其他角色（英雄/队友/NPC）走的不是同一条链，改错地方不会有效果：

| | 玩家角色的衣柜 | 其他角色的时装 |
|---|---|---|
| 管理对象 | `Lens.Gameplay.Managers.Avatar.AvatarManager`（`generator`，UMA 风格 `DynamicCharacterAvatar` / `WardrobeRecipe`）+ `Azur.Gameplay.PlayerModule.AvatarManager` | 每个世界实体的 `Lens.Gameplay.Modules.BigWorld.AvatarSystem`（`m_AvatarController` / `m_Entity`） |
| 外观数据 | `PlayerModule.AvatarData`（`SetClothesId` / `SetWardrobeId` / `SetClothColor` / `SetSilkValue`） | `TeamHeroData{ templateId, grade, clothingId, heroSkinId, weaponSkinId }`，时装表 `TDHeroClothing` |
| 数据表 | `TDClothingItem`（分部件：衣服/头发/丝袜/眼材质/占位）、`TDClothingOccupy` / `Stocking` / `Tab` / `Formula`、`TDPlayerAvatar`、`TDWardrobe*` | `TDHeroClothing`（`hero` + `clothingid` + `isUnlock` + `weaponSlots`）、武器皮 `WeaponSkinHelper` |
| 解算器 | `CostumeChangeManager.ClothesControl` / `AvatarPart` / `BiologyAvatar` | 同一套（两边共用底座） |
| 正规入口 | `PageCustomClothes` / `PageClothesPresetSave`，落库 | `PageHeroClothing`（`EquipClothing` → `SendEquipRequest`） |
| 调试入口 | 无（`apply_clothes` 是我们自己加的） | `BattleSimulator`：`BattleSimulatorManager.SetBattleSimulationInfo` + `battleTeam`，槽位 `CellSlotHeroClothing` / `CellSlotHeroSkin` / `CellSlotWeaponSkin`，条目 `CellHeroClothingItem.SetId(clothingId)` / `CellHeroSkinItem.SetId(heroSkinId)` |
| 技能联动 | 无 | `HeroSkinHelper.IsSkinnedSkill` / `ComputeSkinSkillId`（有的皮肤会换技能） |

`N.apply_clothes(id)` 打的是左列（`Lens.Gameplay.Managers.Avatar.AvatarManager.Instance.generator.AvatarData.SetClothesId`），
**只对玩家自己生效**；当时（01:08）实测 `generator` 为 nil，这条链路只在捏人/衣柜场景里活着。
`BattleSimulatorManager.m_instance` 同样是 nil，战斗模拟器没在跑，`PageSimulatorBattle` 页面类在但没实例。
