"""Draws the in-game menu window offline, from the same layout code the game uses.

ext.ui.menu_layout turns a menu snapshot into draw commands; this script runs it in the game's
own xlua.dll (like tests\\run_tests.py) for a few example pages and paints the commands
with Pillow, so a layout change can be looked at without starting the game. The colours are
the layout's; the game's overlay renders text with its own font, so glyph widths differ a
little.

usage: python LuaMod\\tools\\ui\\preview_menu.py [out_folder]     (default: LuaMod\\tools\\ui\\preview)
"""
import json
import pathlib
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
LUAMOD = HERE.parents[1]
sys.path.insert(0, str(LUAMOD / "tests"))
import run_tests  # noqa: E402

FONT = pathlib.Path(r"C:\Windows\Fonts\msyh.ttc")

# Example pages, shaped like the real ones (see the modules' Describe functions).
NAV = [
    {"id": "system", "label": "管理", "pages": [{"id": "system_status", "label": "运行状态"}, {"id": "lua_manager", "label": "Lua 启用管理"}]},
    {"id": "photography", "label": "拍摄", "pages": [{"id": "free_camera", "label": "自由相机"}, {"id": "toolkit", "label": "便捷工具"}]},
    {"id": "dance", "label": "舞蹈", "pages": [{"id": "dance", "label": "舞蹈控制"}, {"id": "choreography", "label": "编舞"}, {"id": "venue", "label": "舞台"}]},
    {"id": "advanced", "label": "高级与诊断", "pages": [{"id": "probe", "label": "探针"}]},
]
PAGES = {
    "free_camera": {
        "caption": "自由相机", "summary": "让镜头离开角色自由飞行、环绕角色、按保存的机位运镜。只动画面，角色不动。",
        "status": ["自由相机：开 · 飞行 · 速度 5 米/秒",
                   "位置 (273.4, 151.2, -436.8) · 朝向 165° 俯仰 12° 滚转 0° · 视野 60°",
                   "游戏操作已暂停：按键只移动镜头，角色不动",
                   "W/S/A/D 移动 · E/Q 升降 · Shift 快 · Ctrl 慢",
                   "方向键或按住右键转视角 · Z/C 滚转 · X 摆正 · [ ] 缩放"],
        "actions": [
            {"id": "toggle", "label": "自由相机：开", "group": "镜头", "active": True},
            {"id": "mode_fly", "label": "飞行", "group": "镜头", "active": True},
            {"id": "mode_orbit", "label": "环绕角色", "group": "镜头"},
            {"id": "speed", "label": "速度 5", "group": "镜头"},
            {"id": "reset_view", "label": "视野复位", "group": "镜头"},
            {"id": "snap", "label": "回到角色视角", "group": "镜头"},
            {"id": "save", "label": "保存机位", "group": "机位"},
            {"id": "goto", "label": "飞到选中", "group": "机位"},
            {"id": "delete", "label": "删除选中", "group": "机位"},
            {"id": "path", "label": "按机位运镜", "group": "机位"},
            {"id": "segment", "label": "每段 3 秒", "group": "机位"},
            {"id": "ui", "label": "隐藏游戏界面", "group": "画面"},
        ],
        "items": [{"id": "1", "label": "机位 1", "detail": "273.4, 151.2, -436.8 · 视野 60°"},
                  {"id": "2", "label": "机位 2", "detail": "268.0, 150.1, -431.5 · 视野 35°", "selected": True},
                  {"id": "3", "label": "机位 3", "detail": "262.7, 152.9, -440.2 · 视野 50°"}],
        "item_action": "select",
    },
    "dance": {
        "caption": "舞蹈", "summary": "选舞、播放和停止。",
        "status": ["状态：播放中", "已选：Eleventh / 5 人舞", "播放后端：可用",
                   "舞蹈镜头：开 · 音乐：开 · 镜头已接管画面 · 音乐播放中"],
        "actions": [
            {"id": "toggle", "label": "停止", "group": "播放"}, {"id": "previous", "label": "上一个", "group": "播放"},
            {"id": "next", "label": "下一个", "group": "播放"},
            {"id": "camera", "label": "舞蹈镜头：开", "group": "伴随", "active": True},
            {"id": "music", "label": "音乐：开", "group": "伴随", "active": True},
        ],
        "items": [{"id": "hug", "label": "Hug / 全曲", "detail": "表情·音乐"},
                  {"id": "blue", "label": "BluePlanet / 全曲", "detail": "表情·镜头·音乐"},
                  {"id": "eleventh", "label": "Eleventh / 5 人舞", "detail": "表情·镜头·音乐", "selected": True},
                  {"id": "realize", "label": "Realize / 5 人舞", "detail": "表情·镜头·音乐"},
                  {"id": "test", "label": "测试动作 / 摇摆挥手"}],
        "item_action": "select",
    },
}

LUA = r"""
local layout = assert(loadfile(MODS .. "/system/interface/layout/code/menu_layout.lua"))()
local out = assert(io.open(OUT, "wb"))
local function q(s) return (tostring(s):gsub("[\t\n]", " ")) end
for _, case in ipairs(CASES) do
  local built = layout.Build(case.snapshot, { page = case.page, title = "LuaMod 2.0.0", hint = "按 ; 关闭",
    message = case.message, message_ok = true, pointer = case.pointer })
  out:write("#", case.page, "\t", layout.Width, "\t", layout.Height, "\n")
  for _, c in ipairs(built.commands) do
    local col = c.color
    out:write(c.kind, "\t", c.x, "\t", c.y, "\t", c.w, "\t", c.h, "\t", col[1], "\t", col[2], "\t", col[3], "\t", col[4], "\t",
      c.radius or 0, "\t", q(c.text or ""), "\t", c.size or 0, "\t", c.align or "", "\n")
  end
end
out:close()
"""


def lua_value(value):
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, list):
        return "{" + ",".join(lua_value(v) for v in value) + "}"
    return "{" + ",".join(f"[{json.dumps(k)}]={lua_value(v)}" for k, v in value.items()) + "}"


def main():
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    from PIL import Image, ImageDraw, ImageFont
    out_folder = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else HERE / "preview"
    out_folder.mkdir(parents=True, exist_ok=True)
    cases = []
    for page_id, page in PAGES.items():
        categories = []
        for group in NAV:
            pages = []
            for entry in group["pages"]:
                full = dict(entry, caption=entry["label"], status=[], actions=[], items=[])
                if entry["id"] == page_id:
                    full.update(page)
                pages.append(full)
            categories.append({"id": group["id"], "label": group["label"], "pages": pages})
        cases.append({"page": page_id, "snapshot": {"categories": categories},
                      "message": "✔ 已保存机位 2" if page_id == "free_camera" else None})
    with tempfile.TemporaryDirectory() as temporary:
        dump = pathlib.Path(temporary) / "commands.tsv"
        dll = next((run_tests.PLUGINS / n for n in ("xlua_orig.dll", "xlua.dll") if (run_tests.PLUGINS / n).exists()), None)
        if dll is None:
            raise SystemExit(f"xlua.dll not found under {run_tests.PLUGINS}")
        lua = run_tests.Lua(dll)
        source = (f"MODS = {json.dumps(str(run_tests.MODS).replace(chr(92), '/'))}\n"
                  f"OUT = {json.dumps(str(dump).replace(chr(92), '/'))}\nCASES = {lua_value(cases)}\n" + LUA)
        error = lua.run(source, "=preview")
        if error:
            raise SystemExit(error)
        lines = dump.read_text(encoding="utf-8").splitlines()
    fonts = {}

    def font(size):
        if size not in fonts:
            fonts[size] = ImageFont.truetype(str(FONT), size)
        return fonts[size]
    image = draw = None
    written = []

    def finish(name):
        path = out_folder / f"menu_{name}.png"
        image.save(path)
        written.append(path)
    name = None
    for line in lines:
        if line.startswith("#"):
            if image is not None:
                finish(name)
            name, w, h = line[1:].split("\t")
            pad = 24
            image = Image.new("RGB", (int(float(w)) + 2 * pad, int(float(h)) + 2 * pad), (40, 70, 60))
            draw = ImageDraw.Draw(image, "RGBA")
            origin = pad
            continue
        kind, x, y, w, h, r, g, b, a, radius, text, size, align = line.split("\t")
        x, y, w, h = (float(v) + origin for v in (x, y)), None, float(w), float(h)
        x, y = list(x)
        color = tuple(int(round(float(v) * 255)) for v in (r, g, b, a))
        if kind == "rect":
            if color[3] == 0:
                continue
            draw.rounded_rectangle([x, y, x + w, y + h], radius=float(radius), fill=color)
        else:
            f = font(int(float(size)))
            box = draw.textbbox((0, 0), text, font=f)
            tw, th = box[2] - box[0], box[3] - box[1]
            tx = x if align == "left" else (x + w - tw if align == "right" else x + (w - tw) / 2)
            draw.text((tx, y + (h - th) / 2 - box[1]), text, font=f, fill=color)
    if image is not None:
        finish(name)
    for path in written:
        print(path)


if __name__ == "__main__":
    main()
