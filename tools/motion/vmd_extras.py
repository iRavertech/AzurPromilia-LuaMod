"""Facial expressions, camera work and music for the song packages (next to vmd_to_apm.py).

    face(vmd_path, out_path, frames)         .apf  expression weights for this game's face meshes
    camera(vmd_path, out_path)               .apc  camera poses in the stage's space
    music(bnk_or_wav, out_path, rate)        .apa  float32 PCM for the in-game player

All three share the container of .apm: one JSON header line, then fixed-size little-endian
float32 frames. Frames run at 30 per second like the VMD they come from.

.apf header { format: "apf1", fps, frames, shapes: ["mesh_head/talk_a", ...] }
     frame  one weight per shape, 0..100 (Unity's blend shape scale)
.apc header { format: "apc1", fps, frames, scale }
     frame  x, y, z (metres, the stage's own space: +z is where the dancers face), yaw, pitch,
            roll (degrees, as Transform.eulerAngles), fov (vertical degrees), cut (1 = do not
            blend from the frame before: the camera jumps here)
.apa header { format: "apa1", rate, channels, frames }
     frame  one float32 sample per channel

usage:
  python vmd_extras.py face <motion.vmd> <out.apf>
  python vmd_extras.py camera <camera.vmd> <out.apc>
  python vmd_extras.py music <file.bnk|file.wav> <out.apa> [--rate 32000]
"""
import json
import math
import pathlib
import struct
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import vmd  # noqa: E402
import vmd_to_apm  # noqa: E402

# MMD morph -> this game's blend shapes (mesh/shape). MMD weights are 0..1. Where several
# morphs drive one shape the strongest wins. Morphs with a single key are a model's
# "reset" entries, not animation, and are skipped.
FACE_MAP = {
    "あ": ["mesh_head/talk_a"], "あ2": ["mesh_head/talk_a"],
    "い": ["mesh_head/talk_i"], "い2": ["mesh_head/talk_i"],
    "う": ["mesh_head/talk_u"], "う2": ["mesh_head/talk_u"],
    "え": ["mesh_head/talk_e"], "え2": ["mesh_head/talk_e"],
    "お": ["mesh_head/talk_o"], "お2": ["mesh_head/talk_o"],
    "ワ": ["mesh_head/mouth_big"], "▲": ["mesh_head/mouth_amaze"], "∧": ["mesh_head/mouth_sad"],
    "口角上げ": ["mesh_head/mouth_smile"], "にやり": ["mesh_head/mouth_smile"], "口角下げ": ["mesh_head/mouth_sad"],
    "まばたき": ["mesh_head/eyelash_close_l", "mesh_head/eyelash_close_r"],
    "ウィンク２": ["mesh_head/eyelash_close_l"], "ｳｨﾝｸ２右": ["mesh_head/eyelash_close_r"],
    "ウィンク": ["mesh_head/eyelash_wink_l"], "ウィンク右": ["mesh_head/eyelash_wink_r"],
    "笑い": ["mesh_head/eyelash_wink_l", "mesh_head/eyelash_wink_r"],
    "じと目": ["mesh_head/eyelash_squint"], "びっくり": ["mesh_head/eyelash_up_l", "mesh_head/eyelash_up_r"],
    "困る": ["mesh_eyebrow/eyebrow_sad"], "困る２": ["mesh_eyebrow/eyebrow_sad"],
    "怒り": ["mesh_eyebrow/eyebrow_anger"], "怒り２": ["mesh_eyebrow/eyebrow_anger"],
    "にこり": ["mesh_eyebrow/eyebrow_happy"], "喜ぶ": ["mesh_eyebrow/eyebrow_happy"],
    "真面目": ["mesh_eyebrow/eyebrow_middle_down"],
    "上": ["mesh_eyebrow/eyebrow_up"], "下": ["mesh_eyebrow/eyebrow_down"],
}


def _write(path, header, body):
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(json.dumps(header, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n" + bytes(body))
    return path


# ---- face --------------------------------------------------------------------------------
def _morph_at(keys, frame):
    """MMD morph keys interpolate linearly."""
    if frame <= keys[0][0]:
        return keys[0][1]
    for (f0, w0), (f1, w1) in zip(keys, keys[1:]):
        if f0 <= frame < f1:
            return w0 + (w1 - w0) * (frame - f0) / (f1 - f0)
    return keys[-1][1]


def face(vmd_path, out_path, frames=None):
    """-> header, or None when the motion has no facial animation this game can show."""
    motion = vmd.load(vmd_path)
    frames = frames or motion.last_frame + 1
    used = {name: keys for name, keys in motion.morphs.items() if name in FACE_MAP and len(keys) > 1}
    shapes = sorted({shape for name in used for shape in FACE_MAP[name]})
    if not shapes:
        return None
    column = {shape: index for index, shape in enumerate(shapes)}
    body = bytearray()
    row = [0.0] * len(shapes)
    for frame in range(frames):
        for index in range(len(row)):
            row[index] = 0.0
        for name, keys in used.items():
            weight = max(0.0, min(1.0, _morph_at(keys, frame))) * 100.0
            for shape in FACE_MAP[name]:
                if weight > row[column[shape]]:
                    row[column[shape]] = weight
        body += struct.pack(f"<{len(shapes)}f", *row)
    header = {"format": "apf1", "fps": vmd.FPS, "frames": frames, "shapes": shapes,
              "source": pathlib.Path(vmd_path).name}
    _write(out_path, header, body)
    return header


# ---- camera ------------------------------------------------------------------------------
def _qmul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz)


def _axis(index, angle):
    q = [0.0, 0.0, 0.0, math.cos(angle / 2)]
    q[index] = math.sin(angle / 2)
    return tuple(q)


def _unity_quat(pitch, yaw, roll):
    """Quaternion.Euler(pitch, yaw, roll) in degrees: q = qy * qx * qz."""
    return _qmul(_qmul(_axis(1, math.radians(yaw)), _axis(0, math.radians(pitch))), _axis(2, math.radians(roll)))


def mmd_camera_pose(target, rotation, distance, scale):
    """One MMD camera key -> (x, y, z, yaw, pitch, roll) in the game's stage space.

    The formula is three.js MMDLoader's (MMDParser.leftToRightVmd + buildCameraAnimation),
    which works in a right-handed copy of MMD's space (z negated): the camera sits at
    target + R * (0, 0, -distance) with R = Euler XYZ(rx, ry, -rz) and looks along its -z.
    That right-handed space becomes this game's by mirroring x - the same half turn about y
    that vmd_to_apm.py gives the dancers (MMD faces -z, the game +z)."""
    t3 = (target[0], target[1], -target[2])
    q3 = _qmul(_qmul(_axis(0, rotation[0]), _axis(1, rotation[1])), _axis(2, -rotation[2]))
    offset = vmd_to_apm.rotate(q3, (0.0, 0.0, -distance))
    p3 = tuple(a + b for a, b in zip(t3, offset))
    f3 = vmd_to_apm.rotate(q3, (0.0, 0.0, -1.0))
    u3 = vmd_to_apm.rotate(q3, (0.0, 1.0, 0.0))
    mirror = lambda v: (-v[0], v[1], v[2])  # noqa: E731
    p, f, u = mirror(p3), mirror(f3), mirror(u3)
    yaw = math.degrees(math.atan2(f[0], f[2]))
    pitch = math.degrees(math.atan2(-f[1], math.hypot(f[0], f[2])))
    level_up = vmd_to_apm.rotate(_unity_quat(pitch, yaw, 0.0), (0.0, 1.0, 0.0))
    cross = (level_up[1] * u[2] - level_up[2] * u[1], level_up[2] * u[0] - level_up[0] * u[2],
             level_up[0] * u[1] - level_up[1] * u[0])
    roll = math.degrees(math.atan2(sum(a * b for a, b in zip(cross, f)), sum(a * b for a, b in zip(level_up, u))))
    # the sign of a roll depends on handedness: keep the one that reproduces the up vector
    for candidate in (roll, -roll):
        check = vmd_to_apm.rotate(_unity_quat(pitch, yaw, candidate), (0.0, 1.0, 0.0))
        if sum((a - b) ** 2 for a, b in zip(check, u)) < 1e-6:
            roll = candidate
            break
    else:
        raise ValueError("camera roll could not be reproduced")
    return p[0] * scale, p[1] * scale, p[2] * scale, yaw, pitch, roll


def stage_scale():
    """MMD units -> metres the way the dancers are scaled (unit size times the leg ratio)."""
    game_nodes, game_index, _, game_position = vmd_to_apm.load_game_rig(vmd_to_apm.DEFAULT_RIG)
    _, mmd_index, mmd_position, unit = vmd_to_apm.load_mmd_rig()
    leg = lambda pos, index, a, b: math.dist(pos[index[a]], pos[index[b]])  # noqa: E731
    game_leg = leg(game_position, game_index, "LeftUpLeg", "LeftLeg") + leg(game_position, game_index, "LeftLeg", "LeftFoot")
    mmd_leg = leg(mmd_position, mmd_index, "左足", "左ひざ") + leg(mmd_position, mmd_index, "左ひざ", "左足首")
    return unit * game_leg / mmd_leg


def camera(vmd_path, out_path, frames=None):
    motion = vmd.load(vmd_path)
    keys = motion.cameras
    if not keys:
        raise SystemExit(f"{vmd_path}: no camera keys")
    if not all(key.perspective for key in keys):
        raise SystemExit(f"{vmd_path}: has orthographic parts, not supported")
    scale = stage_scale()
    frames = frames or keys[-1].frame + 1
    body = bytearray()
    index = 0
    for frame in range(frames):
        while index + 1 < len(keys) and keys[index + 1].frame <= frame:
            index += 1
        a = keys[index]
        cut = 1.0 if (frame == a.frame and index > 0 and a.frame - keys[index - 1].frame <= 1) else 0.0
        if index + 1 >= len(keys) or frame <= a.frame:
            target, rotation, distance, fov = a.target, a.rotation, a.distance, float(a.fov)
        else:
            b = keys[index + 1]
            if b.frame - a.frame <= 1:          # a cut: hold until the jump
                target, rotation, distance, fov = a.target, a.rotation, a.distance, float(a.fov)
            else:
                s = (frame - a.frame) / (b.frame - a.frame)
                e = [vmd_to_apm.bezier(b.curves[k], s) for k in range(6)]
                target = tuple(a.target[k] + (b.target[k] - a.target[k]) * e[k] for k in range(3))
                rotation = tuple(a.rotation[k] + (b.rotation[k] - a.rotation[k]) * e[3] for k in range(3))
                distance = a.distance + (b.distance - a.distance) * e[4]
                fov = a.fov + (b.fov - a.fov) * e[5]
        x, y, z, yaw, pitch, roll = mmd_camera_pose(target, rotation, distance, scale)
        body += struct.pack("<8f", x, y, z, yaw, pitch, roll, fov, cut)
    header = {"format": "apc1", "fps": vmd.FPS, "frames": frames, "scale": scale, "source": pathlib.Path(vmd_path).name}
    _write(out_path, header, body)
    return header


# ---- music -------------------------------------------------------------------------------
def _riff_pcm(data):
    """A RIFF WAVE (plain or WAVE_FORMAT_EXTENSIBLE, 16-bit PCM) -> (rate, channels, int16 bytes)."""
    if data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise SystemExit("not a RIFF WAVE stream")
    at, fmt, pcm = 12, None, None
    while at + 8 <= len(data):
        tag = data[at:at + 4]
        (size,) = struct.unpack_from("<I", data, at + 4)
        if tag == b"fmt ":
            fmt = struct.unpack_from("<HHIIHH", data, at + 8)
        elif tag == b"data":
            pcm = data[at + 8:at + 8 + size]
        at += 8 + size + (size & 1)
    if not fmt or pcm is None:
        raise SystemExit("WAVE without fmt or data")
    tag, channels, rate, _, _, bits = fmt
    if tag not in (1, 0xFFFE) or bits != 16:
        raise SystemExit(f"only 16-bit PCM is supported (format {tag:#x}, {bits} bits) - Wwise Vorbis needs decoding first")
    return rate, channels, pcm


def _bank_stream(data):
    """The largest embedded media of a Wwise .bnk (its DIDX/DATA sections)."""
    at, sections = 0, {}
    while at + 8 <= len(data):
        tag = data[at:at + 4].decode("latin1")
        (size,) = struct.unpack_from("<I", data, at + 4)
        sections[tag] = (at + 8, size)
        at += 8 + size
    if "DIDX" not in sections or "DATA" not in sections:
        raise SystemExit("bank without embedded media")
    index_at, index_size = sections["DIDX"]
    data_at, _ = sections["DATA"]
    entries = [struct.unpack_from("<III", data, index_at + 12 * k) for k in range(index_size // 12)]
    _, offset, size = max(entries, key=lambda entry: entry[2])
    return data[data_at + offset:data_at + offset + size]


def music(source, out_path, rate=32000):
    import numpy  # only the music step needs it
    raw = pathlib.Path(source).read_bytes()
    stream = _bank_stream(raw) if raw[:4] == b"BKHD" else raw
    source_rate, channels, pcm = _riff_pcm(stream)
    samples = numpy.frombuffer(pcm, dtype="<i2").astype(numpy.float32) / 32768.0
    samples = samples[: len(samples) // channels * channels].reshape(-1, channels)
    if rate and rate != source_rate:
        count = int(round(len(samples) * rate / source_rate))
        position = numpy.arange(count) * (source_rate / rate)
        samples = numpy.stack([numpy.interp(position, numpy.arange(len(samples)), samples[:, c]) for c in range(channels)],
                              axis=1).astype(numpy.float32)
    else:
        rate = source_rate
    header = {"format": "apa1", "rate": rate, "channels": channels, "frames": len(samples),
              "duration": len(samples) / rate, "source": pathlib.Path(source).name}
    _write(out_path, header, samples.astype("<f4").tobytes())
    return header


def main():
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    if len(sys.argv) < 4 or sys.argv[1] not in ("face", "camera", "music"):
        raise SystemExit(__doc__)
    kind, source, out = sys.argv[1:4]
    if kind == "face":
        print(face(source, out) or "no facial animation this game can show")
    elif kind == "camera":
        print(camera(source, out))
    else:
        rate = int(sys.argv[sys.argv.index("--rate") + 1]) if "--rate" in sys.argv else 32000
        print(music(source, out, rate))


if __name__ == "__main__":
    main()
