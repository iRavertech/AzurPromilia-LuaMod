# 模块清单与注册表生成

一个功能目录（`Mods\features\<领域>\<功能>\`）用一份 `module.lua` 声明自己的模块、页面和默认勾选。
`build_registry.py` 把它写进四张注册表里的 `-- >>> features … -- <<< features` 区块：

| 注册表 | 区块里是什么 |
|---|---|
| `Mods\system\storage\layout.lua` | 每个模块 ID → 文件；外加 `features\dance\songs\**\code\package.lua` 找到的每个歌曲包 |
| `Mods\system\loading\config\lua_catalog.lua` | 加载元数据：`requires`、`runtime_requires`、`ui_requires`、可勾选与名字 |
| `Mods\system\interface\f1\code\feature_registry.lua` | 页面定义（名字、标题、说明、哪些模块启用时出现） |
| `Mods\system\config\config\defaults\selection.lua` | 首次启动的默认勾选 |

区块外的条目不归它管：框架自己的模块，以及 `automation\tools\install.py` 写入的自动探索条目。
页面放在菜单哪一栏（`navigation`）和顺序（`base_order`）仍然手写；工具只检查每个页面都放进去了。
游戏只读注册表，清单文件在游戏里从不加载。

```powershell
python LuaMod\tools\registry\build_registry.py            # 按清单重写区块
python LuaMod\tools\registry\build_registry.py --check    # 只检查，区块过期就退出码 1
python LuaMod\tools\registry\build_registry.py --snapshot out.json   # 导出四张表的实际内容（重构前后对比用）
```

`python LuaMod\tests\run_tests.py` 的静态检查也会跑 `--check` 的同一套逻辑。
`tools\motion\build_library.py` 生成歌曲包后会调用它，新歌自动登记。

## `module.lua` 的字段

纯数据，用空环境加载：不能 `require`，不能读全局。

```lua
return {
  area = "dance",                       -- 所属领域（导航分类的 id）
  notes = { "写进 lua_catalog.lua 的注释行" },
  modules = {
    { id = "ext.dances.venue_page",     -- 模块 ID
      file = "code/venue_page.lua",     -- 相对这个功能目录
      requires = { "ext.dances.venue", "ext.ui.feature_menu" },   -- 先于它加载
      runtime_requires = { },           -- 必须启用，用到时才加载
      ui_requires = { },                -- 必须启用，打开页面时才加载
      selectable = true, label = "舞台",  -- 出现在"Lua 启用管理"里
      default = true },                 -- 首次启动默认勾选
  },
  pages = {
    { id = "venue", label = "舞台", caption = "舞台", summary = "……",
      requires_any = { "ext.dances.venue_page" },   -- 其中任一模块启用时页面出现
      renderer = "actions", argument_layout = "actions" },  -- 可省，默认就是 actions
  },
}
```

工具会拒绝：未知字段、文件不存在、同一个模块 ID 或页面在两份清单里出现、`requires` 指向没登记的模块、
页面没有放进 `navigation` / `base_order`、区块外又手写了同一个模块或页面。

## 为什么这样做

以前加一个功能要同步改四个文件，最容易漏的就是其中一处。做法借鉴 Better-Endfield 的每模块清单
（`<module>.module.ini`），但保持游戏里的加载路径不变：清单只在生成时读，生成结果和原来的表逐项相同
（2026-11-27 首次迁移时用 `--snapshot` 对比过，四张表的实际内容一致）。
