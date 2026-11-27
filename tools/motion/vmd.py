"""Reader for MikuMikuDance motion files (.vmd). Standard library only.

    motion = vmd.load(path)
    motion.model          model name the motion was made with
    motion.bones          { bone name: [BoneKey, ...] sorted by frame }
    motion.morphs         { morph name: [(frame, weight), ...] sorted by frame }
    motion.cameras        [CameraKey, ...] sorted by frame (camera motions only)
    motion.last_frame     last key frame number (30 frames per second)

A BoneKey holds the bone's offset from its rest position (MMD units, 1 unit = 8 cm for the
usual models), its rotation as a quaternion (x, y, z, w) in MMD's left-handed space, and
the four Bezier curves that shape the way to this key (x, y, z, rotation).

usage: python vmd.py <file.vmd>          prints a summary
"""
import collections
import struct
import sys

FPS = 30
BoneKey = collections.namedtuple("BoneKey", "frame position rotation curves")
# target: the point the camera turns round (MMD units); rotation: radians x, y, z;
# distance: from the target along the view (negative = in front); fov: vertical, degrees;
# curves: six Bezier curves (x1, y1, x2, y2) for x, y, z, rotation, distance, fov
CameraKey = collections.namedtuple("CameraKey", "frame distance target rotation curves fov perspective")


class Motion:
    def __init__(self, model, bones, morphs, cameras=()):
        self.model = model
        self.bones = bones
        self.morphs = morphs
        self.cameras = list(cameras)
        frames = [keys[-1].frame for keys in bones.values() if keys]
        frames += [keys[-1][0] for keys in morphs.values() if keys]
        frames += [self.cameras[-1].frame] if self.cameras else []
        self.last_frame = max(frames) if frames else 0

    @property
    def seconds(self):
        return self.last_frame / FPS


def _text(raw):
    raw = raw.split(b"\x00", 1)[0]
    try:
        return raw.decode("shift_jis")
    except UnicodeDecodeError:
        return raw.decode("shift_jis", errors="replace")


def load(path):
    with open(path, "rb") as handle:
        data = handle.read()
    magic = data[:30]
    if not magic.startswith(b"Vocaloid Motion Data"):
        raise ValueError("not a VMD file: " + str(path))
    name_length = 20 if magic.startswith(b"Vocaloid Motion Data 0002") else 10
    offset = 30
    model = _text(data[offset:offset + name_length])
    offset += name_length

    (count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    bones = collections.defaultdict(list)
    for _ in range(count):
        name = _text(data[offset:offset + 15])
        frame, px, py, pz, rx, ry, rz, rw = struct.unpack_from("<I3f4f", data, offset + 15)
        raw = data[offset + 47:offset + 111]
        # the 64 interpolation bytes hold four curves; the first 16 carry all of them:
        # x1 for X,Y,Z,R at 0..3, y1 at 4..7, x2 at 8..11, y2 at 12..15
        curves = tuple((raw[axis] / 127.0, raw[4 + axis] / 127.0, raw[8 + axis] / 127.0, raw[12 + axis] / 127.0)
                       for axis in range(4))
        bones[name].append(BoneKey(frame, (px, py, pz), (rx, ry, rz, rw), curves))
        offset += 111
    for keys in bones.values():
        keys.sort(key=lambda key: key.frame)

    morphs = collections.defaultdict(list)
    if offset + 4 <= len(data):
        (count,) = struct.unpack_from("<I", data, offset)
        offset += 4
        for _ in range(count):
            if offset + 23 > len(data):
                break
            name = _text(data[offset:offset + 15])
            frame, weight = struct.unpack_from("<If", data, offset + 15)
            morphs[name].append((frame, weight))
            offset += 23
        for keys in morphs.values():
            keys.sort()

    cameras = []
    if offset + 4 <= len(data):
        (count,) = struct.unpack_from("<I", data, offset)
        offset += 4
        for _ in range(count):
            if offset + 61 > len(data):
                break
            frame, distance, tx, ty, tz, rx, ry, rz = struct.unpack_from("<I7f", data, offset)
            raw = data[offset + 32:offset + 56]
            # six groups of four bytes: x1, x2, y1, y2 for x, y, z, rotation, distance, fov
            curves = tuple((raw[4 * k] / 127.0, raw[4 * k + 2] / 127.0, raw[4 * k + 1] / 127.0, raw[4 * k + 3] / 127.0)
                           for k in range(6))
            fov, perspective = struct.unpack_from("<IB", data, offset + 56)
            cameras.append(CameraKey(frame, distance, (tx, ty, tz), (rx, ry, rz), curves, fov, perspective == 0))
            offset += 61
        cameras.sort(key=lambda key: key.frame)
    return Motion(model, dict(bones), dict(morphs), cameras)


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    motion = load(sys.argv[1])
    print(f"model: {motion.model}   last frame: {motion.last_frame} ({motion.seconds:.1f} s)")
    print(f"bones: {len(motion.bones)}   morphs: {len(motion.morphs)}   camera keys: {len(motion.cameras)}")
    for name, keys in sorted(motion.bones.items(), key=lambda item: -len(item[1])):
        moved = any(abs(v) > 1e-4 for key in keys for v in key.position)
        print(f"  {name:<12} {len(keys):6d} keys{'  +position' if moved else ''}")
    print("morphs: " + ", ".join(f"{name}({len(keys)})" for name, keys in
                                 sorted(motion.morphs.items(), key=lambda item: -len(item[1]))[:40]))
