# LuaMod 文档索引

框架本身（启动链路、目录、加载与重载、界面、探针、游戏自带调试界面）在 `FRAMEWORK.md`；
各功能的说明按模块放在这里。目录总览和启动方法见 `README.md`。

| 模块 | 说明 | 代码 | 清单 |
|---|---|---|---|
| 框架：加载、生命周期、服务 | `FRAMEWORK.md` 第一节 | `Mods\system\` | 手写（`layout.lua`、`lua_catalog.lua` 区块外） |
| 界面：游戏内窗口、游戏外面板 | `FRAMEWORK.md` 第二节 | `Mods\system\interface\`、`panel\` | 手写 |
| 探针 | `FRAMEWORK.md` 第三节、`probes\PROBE_RULES.md` | `Mods\system\services\code\probe.lua`、`probes\` | — |
| 舞蹈：播放、编舞、替身、动作转换、舞台 | `docs\dance.md` | `Mods\features\dance\`、`tools\motion\` | `features\dance\*\module.lua` |
| 拍摄：自由相机 | `docs\photography.md` | `Mods\features\photography\free_camera\`、`Mods\system\shared\code\camera_*.lua` | `features\photography\free_camera\module.lua` |
| 便捷工具（菜单里在"拍摄"下） | `docs\toolkit.md` | `Mods\features\utilities\toolkit\` | `features\utilities\toolkit\module.lua` |
| 菜单离线预览 | `tools\ui\preview_menu.py`：用游戏同一份排版代码画出窗口，不开游戏也能看排版 | — | — |
| 游戏自带的调试界面、换装两套系统 | `FRAMEWORK.md` 第五节 | — | — |
| 换装台 | `probes\scripts\wardrobe\FINDINGS.md` | `Mods\features\appearance\wardrobe\` | 手写（另一会话维护） |
| 自动探索 | `E:\BlueStar\AzurPromilia\automation\README.md` | `Mods\features\automation\` | `automation\tools\install.py` 写入 |

## 横向的约定

- **模块清单与注册表**：`tools\registry\README.md`。功能目录里的 `module.lua` 是唯一来源，
  `build_registry.py` 把它写进四张注册表的 `-- >>> features` 区块；离线测试检查两边一致。
- **游戏接口契约**：`Mods\system\services\code\contracts.lua` 就是接口清单本身（类型路径、成员、谁在用、
  在哪核实过）。运行中哪些可用，看"运行状态"页。
- **角色接管租约**：`Mods\system\services\code\leases.lua`。隐藏本体、驱动姿势之前先拿租约；
  主相机也用它（`ext.utils.camera_rig`：自由相机和舞蹈镜头同一时间只有一个能接管）。
- **暂停游戏操作**：`Mods\system\services\code\input_block.lua`。菜单和自由相机都要让游戏暂时不响应键鼠，
  各自以自己的名义"按住"，最后一个松手时才还给游戏。
- **菜单页面的按钮**：可以带 `group`（同组按钮排在一起，左边有组名）和 `active`（开着的开关高亮），
  见 `Mods\system\interface\f1\code\feature_menu.lua` 文件头。
- **事实的来源**：游戏内实测的结论写在对应模块的说明里，注明日期和探针脚本；探针结果在 `probes\results\<主题>\`。

## 参考过的项目

- StarResonanceTools：受管 Lua 根、加载器、菜单、探针服务的原型。
- Better-Endfield（https://github.com/Dr-hydra/Better-Endfield ，AGPL-3.0-only，参考提交 c33ec5e）：
  借鉴了模块清单、按能力的接口契约、姿势租约、按模块组织文档这几个设计。没有复制它的代码；
  以后如果直接移植它的代码，要在 `THIRD_PARTY_NOTICES.md` 登记来源，含这些代码的版本须以 AGPL-3.0 发布。
