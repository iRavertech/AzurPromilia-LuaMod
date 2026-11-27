# 便捷工具（`features\utilities\toolkit`，菜单"拍摄 → 便捷工具"）

> 从 `FRAMEWORK.md` 第四节拆出（2026-11-27）。框架本身见 `FRAMEWORK.md`，索引见 `docs\INDEX.md`。

只影响本机画面的小功能，模块 `ext.tools.toolkit`：

- **截图**：普通、干净（隐藏游戏界面）、干净 2 倍分辨率。截图时本菜单和场景标记自动隐藏。文件在 `Mods\data\screenshots\`。
- **隐藏 / 显示游戏界面**：开关 `[UI Camera]`，不动任何页面状态；卸载模块时自动恢复。
- **帧率**读数（取引擎的帧计数，不是本框架 tick 的频率）。
