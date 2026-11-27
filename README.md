# AzurPromilia-LuaMod

蓝色星原：旅谣 的 Lua 模组框架。半成品，写到一半懒得弄了，代码按原样放出来。

## 能做什么

- 游戏里按 `;` 打开一个菜单
- 舞蹈：复制队伍里的角色当替身跳 MMD 舞，支持多人站位、表情、镜头和音乐
- 自由相机：飞行、环绕角色、按保存的机位运镜
- 截图、隐藏游戏界面
- 探针：在游戏里跑一小段诊断代码，结果写成文件

很多东西没在游戏里完整测过，可能有 bug。

## 目录

```
Mods\      Lua 框架本体，会被复制到游戏目录
panel\     启动脚本和游戏外的备用面板
src\       注入用的 DLL 源码
payload\   编译好的 DLL
probes\    探针脚本
tests\     离线测试，不用开游戏
tools\     动作转换（VMD 转 .apm）、菜单预览、注册表生成
docs\      各功能的说明
```

## 怎么用

1. 把这个文件夹放在游戏的 `AzurPromilia_Game` 旁边。
2. 准备注入器 `StarCoreInject.exe`（不在仓库里），把路径设到环境变量 `STARCORE_INJECTOR`。
3. 关掉游戏，以管理员身份运行 `panel\启动游戏模组.bat`，然后启动游戏。
4. 进游戏后按 `;`。

日志在 `AzurPromilia_Game\Mods\` 下的 `luamod.log` 和 `luamod_lua.log`。

改了代码以后：

```powershell
python tools\registry\build_registry.py              # 改过 module.lua 时
python tests\run_tests.py                            # 离线测试
powershell -File panel\start.ps1 -NoInject -NoPanel  # 只复制框架到游戏目录
```

游戏开着时，复制完在菜单"管理 → 运行状态"点"重载模块"。

## 没有放进来的

- 舞蹈动作、表情、镜头和音乐。素材是别人做的 MMD 作品，不能转发。有素材的话可以用 `tools\motion\build_library.py --library <素材文件夹>` 自己转换。仓库里只留了一个程序生成的测试动作。
- 换装和自动探索功能。
- 探针跑出来的游戏数据。动作转换需要的骨架文件 `player_rig_hierarchy.json` 要先在游戏里跑 `probes\scripts\animation\02_player_rig.lua` 生成。

文档是开发时边做边记的，里面会提到这些没放进来的部分。

## 许可证

AGPL-3.0，见 `LICENSE`。
