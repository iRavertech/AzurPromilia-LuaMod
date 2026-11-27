# LuaMod — 蓝色星原：旅谣 的 Lua 模组框架

这个目录只有两部分：**加载器**（把 Lua 送进游戏）和**框架**（进了游戏之后的一切）。

```
LuaMod\
  panel\启动游戏模组.bat   ← 日常启动入口：部署框架 → 启动面板 → 等待注入
  Mods\                    ← 框架：受管 Lua 根（system\ 系统层，features\ 功能，data\ 运行状态）
  panel\                   ← 游戏外面板（备用界面）和启动脚本
  probes\                  ← 探针工具、探针开发规范、探针脚本
  tests\                   ← 离线测试（不需要开游戏）
  tools\motion\            ← 动作转换：VMD → 本游戏骨架的 .apm，外加表情、镜头、音乐（见 docs\dance.md）
  tools\ui\                ← 菜单离线预览：用游戏同一份排版代码把窗口画成图片
  tools\registry\          ← 模块清单 → 注册表区块的生成器（见 tools\registry\README.md）
  FRAMEWORK.md             ← 框架说明：架构、界面、探针、游戏自带的调试界面
  docs\                    ← 各功能的说明，入口 docs\INDEX.md

  启动注入.bat / inject.ps1 ← 加载器的启动器：只负责注入
  payload\StarCore.dll     ← 注入的载荷
  src\                     ← 载荷源码和构建脚本
```

## 启动

1. 关掉游戏。
2. 以管理员身份运行 `panel\启动游戏模组.bat`，窗口会停在那里等游戏出现。
3. 启动游戏。进游戏后按 **`;`** 打开菜单。

它依次做三件事：把 `Mods\` 复制到 `AzurPromilia_Game\Mods\`、在后台启动面板、调用 `inject.ps1`。
顶层的 `启动注入.bat` 只做第三件事，不会部署框架。

日志在 `AzurPromilia_Game\Mods\`：`luamod.log`（加载器）、`luamod_lua.log`（框架）。

## 改了代码之后

```powershell
python LuaMod\tools\registry\build_registry.py                    # 改过 module.lua 时：重写注册表区块
python LuaMod\tests\run_tests.py                                  # 离线测试
python LuaMod\tests\run_tests.py --static                         # 只做静态检查（语法、模块 ID、探针文件头、注册表），不到一秒
powershell -File LuaMod\panel\start.ps1 -NoInject -NoPanel        # 只部署，不注入
```

游戏开着的话，部署后在菜单"管理 → 运行状态"点"重载模块"即可生效。

## 文档

- `FRAMEWORK.md`：框架本身的说明。
- `docs\INDEX.md`：按模块的文档索引（舞蹈、便捷工具……），以及模块清单、游戏接口契约这些横向约定。
- `probes\PROBE_RULES.md`：在游戏里跑诊断代码之前必读。

## 这份公开版本

半成品，按原样公开，许可证 AGPL-3.0（见 `LICENSE`）。和作者本机的工作目录相比，这里没有：

- 换装台和换装相关的探针（`features\appearance`、`probes\scripts\wardrobe`）；
- 自动探索（`features\automation`、`probes\scripts\automation`）；
- 转换好的舞蹈动作、表情、镜头和音乐：它们取材于别人的 MMD 作品，没有再分发的授权。
  `tools\motion\build_library.py --library <素材库>` 可以在本地重新生成；只保留了程序生成的"测试动作"；
- 探针结果（`probes\results`，游戏数据的导出）。动作转换要用的骨架导出 `player_rig_hierarchy.json`
  需要先在游戏里用 `probes\scripts\animation\02_player_rig.lua` 生成；
- 注入器 `StarCoreInject.exe` 不在仓库里，`inject.ps1 -Injector <路径>` 指定（或设环境变量 `STARCORE_INJECTOR`）。

文档里提到上面这些内容的地方保持原样，作为开发记录。
