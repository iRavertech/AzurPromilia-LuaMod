"""Convert the VMD dance library into song packages of this framework.

For every song listed below: convert each part with vmd_to_apm (body) and vmd_extras (facial
expressions, and the song's camera work where the library has one), write
Mods\\features\\dance\\songs\\<solo|group>\\<id>\\code\\package.lua and let
tools\\registry\\build_registry.py list it in the generated block of layout.lua (idempotent). A motion the converter cannot handle
(no baked leg rotations) is reported and its song is skipped as a whole.

--music also extracts each song's audio from the library's Wwise banks into the GAME's
Mods\\data\\features\\dance\\playback\\music\\<id>.apa (AzurPromilia_Game next to LuaMod; this
source tree only when there is no game folder). It is local runtime data: the songs are other
people's recordings, so they are never shipped or published with the framework.

usage: python LuaMod\\tools\\motion\\build_library.py [--only id[,id...]] [--music] [--library <folder with vmd_solo / vmd_multi>]
"""
import argparse
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import vmd_to_apm  # noqa: E402
import vmd_extras  # noqa: E402

HERE = pathlib.Path(__file__).resolve().parent
MODS = HERE.parents[1] / "Mods"
SONGS = MODS / "features" / "dance" / "songs"
LAYOUT = MODS / "system" / "storage" / "layout.lua"
# Music goes straight into the game's copy of the framework (the folder the game reads), not
# into this source tree: it is large, and it is other people's recordings - never published.
GAME_MODS = HERE.parents[2] / "AzurPromilia_Game" / "Mods"
MUSIC = (GAME_MODS if GAME_MODS.is_dir() else MODS) / "data" / "features" / "dance" / "playback" / "music"
DEFAULT_LIBRARY = pathlib.Path("library")   # folder with vmd_solo / vmd_multi: pass --library (not part of this repository)

# id, display name, order, [(part name, file under the library)]
LIBRARY = [
    ("hug", "Hug", 10, [("全曲", "vmd_solo/VMD/Hug.vmd")]),
    ("anti_you", "Anti You", 11, [("全曲", "vmd_solo/VMD/Anti You.vmd")]),
    ("blue_planet", "BluePlanet", 12, [("全曲", "vmd_solo/VMD/BluePlanet.vmd")]),
    ("catch_the_wave", "Catch The Wave", 13, [("全曲", "vmd_solo/VMD/Catch The Wave.vmd")]),
    ("rabbit_hole", "Rabbit Hole", 14, [("全曲", "vmd_solo/VMD/Rabbit Hole.vmd")]),
    ("kisskitsune", "キスキツネ", 19, [("HIME", "vmd_solo/VMD/HIMEHINA - キスキツネ - HIME.vmd"),
                                   ("HINA", "vmd_solo/VMD/HIMEHINA - キスキツネ - HINA.vmd")]),
    ("eleventh", "Eleventh", 20, [(name, f"vmd_multi/VMD/Eleventh - {name}.vmd")
                                  for name in ("Airi", "Haruka", "Meiko", "Minori", "Shizuku")]),
    ("realize", "Realize", 21, [(name, f"vmd_multi/VMD/Realize - {name}.vmd")
                                for name in ("Akito", "An", "Kohane", "Miku", "Toya")]),
    ("villain", "Villain", 22, [(name, f"vmd_multi/VMD/Villain - {name}.vmd") for name in ("Mafuyu", "Mizuki")]),
]
# camera work made for the song (the "Normal MMD" version where there are two)
CAMERAS = {
    "blue_planet": "vmd_solo/VMD/[anonripper] BluePlanet - Camera.camera.vmd",
    "catch_the_wave": "vmd_solo/VMD/Catch The Wave - 镜头.vmd",
    "kisskitsune": "vmd_solo/VMD/[official] KissKitsune - kisskitsune_camera.camera.vmd",
    "eleventh": "vmd_solo/VMD/[anonripper] Eleventh - Camera for Normal MMD.camera.vmd",
    "realize": "vmd_solo/VMD/[anonripper] Realize - Camera.camera.vmd",
    "villain": "vmd_solo/VMD/[anonripper] Villain - Camera.camera.vmd",
}
# the song's audio: Wwise banks of the library (16-bit PCM inside), frame zero = motion frame zero
BANKS = {
    "hug": "vmd_solo/Music/PJSK_Hug_shared.bnk",
    "anti_you": "vmd_solo/Music/PJSK_AntiYou_shared.bnk",
    "blue_planet": "vmd_solo/Music/PJSK_blueplanet_20261113.bnk",
    "rabbit_hole": "vmd_solo/Music/PJSK_rabbit_hole_20261113.bnk",
    "kisskitsune": "vmd_solo/Music/Himehina_KissKitsune_Vocal_shared.bnk",
    "eleventh": "vmd_multi/Music/PJSK_Eleventh_shared.bnk",
    "realize": "vmd_multi/Music/PJSK_realize_20261113.bnk",
    "villain": "vmd_multi/Music/PJSK_villain_20261113.bnk",
}


def lua_string(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def write_package(group, song_id, name, order, parts, duration, faces, camera_file, music_file):
    """parts: [(part name, motion file)]; faces: {motion file: face file}; camera_file / music_file or None."""
    has = ["身体", "手指"] + (["表情"] if faces else []) + (["镜头"] if camera_file else []) + (["音乐"] if music_file else [])
    lines = [f"-- {name}: converted from MMD motions of the StarResonanceTools dance library with",
             f"-- LuaMod\\tools\\motion\\build_library.py ({'、'.join(has)}).",
             "-- Generated file - change build_library.py and run it again instead of editing this."]
    if music_file:
        lines.append(f"-- The music is local data (Mods\\data\\features\\dance\\playback\\music\\{music_file}, made with --music).")
    extras = (f", camera = {lua_string(camera_file)}" if camera_file else "") + \
        (f", music = {lua_string(music_file)}" if music_file else "")

    def face_field(file):
        return f", face = {lua_string(faces[file])}" if file in faces else ""
    if len(parts) == 1:
        lines += [f"return {{ id = {lua_string(song_id)}, name = {lua_string(name)}, order = {order},",
                  "  actions = {",
                  f"    {{ id = \"main\", name = \"全曲\", duration = {duration:.1f}, loop = false, "
                  f"motion = {lua_string(parts[0][1])}{face_field(parts[0][1])}{extras} }},",
                  "  } }"]
    else:
        lines += ["-- Every part carries its own place on the stage: use the formation \"动作自带走位\".",
                  f"return {{ id = {lua_string(song_id)}, name = {lua_string(name)}, order = {order},",
                  "  actions = {",
                  f"    {{ id = \"main\", name = \"{len(parts)} 人舞\", duration = {duration:.1f}, loop = false{extras},",
                  "      parts = {"]
        lines += [f"        {{ name = {lua_string(part)}, motion = {lua_string(file)}{face_field(file)} }},"
                  for part, file in parts]
        lines += ["      } },", "  } }"]
    path = SONGS / group / song_id / "code" / "package.lua"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def register(group, song_id):
    """Lets tools/registry/build_registry.py (re)write the generated block of layout.lua, which
    lists every song package found under songs/. True when the package's row is new."""
    key = f'["ext.dances.{song_id}_package"]={{"production","features/dance/songs/{group}/{song_id}/code/package.lua"}}'
    before = LAYOUT.read_text(encoding="utf-8")
    sys.path.insert(0, str(HERE.parent / "registry"))
    import build_registry
    runner = build_registry.Runner()
    manifests = build_registry.load_manifests(runner)
    results, owned = build_registry.build(manifests, build_registry.song_packages())
    problems = build_registry.problems_of(results, owned, manifests)
    if problems:
        raise SystemExit("registry not written:\n  " + "\n  ".join(problems))
    for path, text in results.items():
        if path.read_text(encoding="utf-8") != text:
            path.write_text(text, encoding="utf-8", newline="\n")
    return key not in before


def main():
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--only", default="")
    parser.add_argument("--library", default=str(DEFAULT_LIBRARY))
    parser.add_argument("--music", action="store_true", help="also extract the songs' audio (local data)")
    args = parser.parse_args()
    only = {item for item in args.only.split(",") if item}
    library = pathlib.Path(args.library)
    built, skipped = [], []
    for song_id, name, order, sources in LIBRARY:
        if only and song_id not in only:
            continue
        print(f"== {name} ({song_id})")
        # one folder per kind keeps every folder small (the layout allows eight entries)
        group = "solo" if len(sources) == 1 else "group"
        parts, durations, problem, faces = [], [], None, {}
        for part, relative in sources:
            source = library / relative
            if not source.is_file():
                problem = f"找不到 {source}"
                break
            file_name = (part.lower() if part.isascii() else song_id) + ".apm"
            if len(sources) == 1:
                file_name = song_id + ".apm"
            try:
                header = vmd_to_apm.convert(source, SONGS / group / song_id / "motion" / file_name,
                                            vmd_to_apm.DEFAULT_RIG)
            except SystemExit as refusal:
                problem = str(refusal)
                break
            parts.append((part, file_name))
            durations.append(header["duration"])
            face_name = file_name[:-4] + ".apf"
            if vmd_extras.face(source, SONGS / group / song_id / "motion" / face_name, header["frames"]):
                faces[file_name] = face_name
        if problem:
            print(f"   skipped: {problem}")
            skipped.append((song_id, problem))
            continue
        camera_file = None
        if song_id in CAMERAS and (library / CAMERAS[song_id]).is_file():
            camera_file = song_id + ".apc"
            vmd_extras.camera(library / CAMERAS[song_id], SONGS / group / song_id / "motion" / camera_file)
        music_file = None
        if song_id in BANKS and (library / BANKS[song_id]).is_file():
            music_file = song_id + ".apa"
            if args.music:
                made = vmd_extras.music(library / BANKS[song_id], MUSIC / music_file)
                print(f"   music: {made['duration']:.1f} s, {made['rate']} Hz x {made['channels']}")
        print(f"   face: {len(faces)} of {len(parts)} parts" + (", camera" if camera_file else ""))
        write_package(group, song_id, name, order, parts, max(durations), faces, camera_file, music_file)
        print(f"   package written{', registered in layout.lua' if register(group, song_id) else ''}")
        built.append(song_id)
    print(f"\nbuilt: {', '.join(built) or '-'}")
    for song_id, problem in skipped:
        print(f"skipped {song_id}: {problem}")


if __name__ == "__main__":
    main()
