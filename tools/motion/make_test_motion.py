"""Generate the procedural test motion (not a dance: a looping sway with both arms waving).

It exists to exercise the whole playback chain - stand-ins, the motion file format, the
choreography - before real dances are converted. The pose is built on the skeleton that
the probe `probes\\scripts\\animation\\02_player_rig.lua` exported.

usage: python LuaMod\\tools\\motion\\make_test_motion.py
"""
import json
import math
import pathlib
import struct

HERE = pathlib.Path(__file__).resolve()
LUAMOD = HERE.parents[2]
RIG = LUAMOD / "probes" / "results" / "animation" / "player_rig_hierarchy.json"
OUT = LUAMOD / "Mods" / "features" / "dance" / "songs" / "test_motion" / "motion" / "sway.apm"

FPS = 30
SECONDS = 8.0
BONES = ["Hips", "LowerBack", "Spine", "Spine1", "Neck", "Head",
         "LeftShoulder", "LeftArm", "LeftForeArm", "LeftHand",
         "RightShoulder", "RightArm", "RightForeArm", "RightHand",
         "LeftUpLeg", "LeftLeg", "LeftFoot", "LeftToeBase",
         "RightUpLeg", "RightLeg", "RightFoot", "RightToeBase"]


# ---- quaternions as (x, y, z, w); q * v rotates v; a * b applies b first -------------
def mul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw,
            aw * bw - ax * bx - ay * by - az * bz)


def inv(q):
    return (-q[0], -q[1], -q[2], q[3])


def axis(ax, degrees):
    half = math.radians(degrees) / 2
    s = math.sin(half)
    return (ax[0] * s, ax[1] * s, ax[2] * s, math.cos(half))


def norm(q):
    length = math.sqrt(sum(v * v for v in q))
    return tuple(v / length for v in q)


X, Y, Z = (1, 0, 0), (0, 1, 0), (0, 0, 1)   # model space: right, up, forward


def load_rig():
    nodes = json.loads(RIG.read_text(encoding="utf-8"))["nodes"]
    by_name = {}
    for index, node in enumerate(nodes):
        by_name.setdefault(node["name"], index)
    world = [None] * len(nodes)
    for index, node in enumerate(nodes):          # breadth first: parents come first
        local = tuple(node["r"])
        parent = node["parent"] - 1
        # the model root carries the character's facing in the world: treated as identity
        world[index] = (0.0, 0.0, 0.0, 1.0) if parent < 0 else mul(world[parent], local)
    return nodes, by_name, world


def pose_at(t, nodes, by_name, world):
    phase = 2 * math.pi * t / SECONDS
    sway = math.sin(4 * phase)                    # 2 s period
    bob = 0.5 - 0.5 * math.cos(8 * phase)         # 1 s period, 0..1
    knee = 13.0 * bob
    thigh_length, shin_length = 0.422, 0.418
    drop = (thigh_length + shin_length) * (1 - math.cos(math.radians(knee)))
    # model-space rotation each bone adds to its rest pose (carried along by its parents)
    deltas = {
        "Hips": mul(axis(Y, 6 * math.sin(2 * phase)), axis(Z, 4 * sway)),
        "LowerBack": axis(Z, -3 * sway),
        "Spine": axis(Z, -3 * sway),
        "Spine1": axis(Y, 8 * math.sin(2 * phase)),
        "Neck": axis(Z, 3 * math.sin(4 * phase + 0.5)),
        "Head": mul(axis(Z, 5 * math.sin(4 * phase + 0.5)), axis(X, 4 * math.cos(8 * phase))),
        # arms: up and down sideways, the two sides half a period apart
        "LeftArm": axis(Z, -(70 + 45 * math.sin(4 * phase))),
        "RightArm": axis(Z, (70 + 45 * math.sin(4 * phase + math.pi))),
        "LeftForeArm": axis(Z, -(15 + 25 * bob)),
        "RightForeArm": axis(Z, (15 + 25 * bob)),
        "LeftHand": axis(Z, -12 * math.sin(16 * phase)),
        "RightHand": axis(Z, 12 * math.sin(16 * phase)),
        # knees follow the bob so the feet stay on the ground
        "LeftUpLeg": axis(X, -knee), "RightUpLeg": axis(X, -knee),
        "LeftLeg": axis(X, 2 * knee), "RightLeg": axis(X, 2 * knee),
        "LeftFoot": axis(X, -knee), "RightFoot": axis(X, -knee),
    }
    rotations = []
    for name in BONES:
        index = by_name[name]
        node = nodes[index]
        local = tuple(node["r"])
        delta = deltas.get(name)
        if delta is not None:
            parent_world = world[node["parent"] - 1]
            # local' = parent_world^-1 * delta * parent_world * local
            local = mul(mul(mul(inv(parent_world), delta), parent_world), local)
        rotations.append(norm(local))
    rest = nodes[by_name["Hips"]]["p"]
    position = (rest[0] + 0.02 * sway, rest[1] - drop, rest[2])
    return position, rotations


def main():
    nodes, by_name, world = load_rig()
    missing = [name for name in BONES if name not in by_name]
    if missing:
        raise SystemExit(f"bones missing from the exported rig: {missing}")
    frames = int(round(SECONDS * FPS))
    header = {"format": "apm1", "fps": FPS, "frames": frames, "duration": SECONDS, "bones": BONES,
              "root": "Hips", "root_rest": nodes[by_name["Hips"]]["p"],
              "source": "procedural test motion (make_test_motion.py)"}
    body = bytearray()
    for frame in range(frames):
        position, rotations = pose_at(frame / FPS, nodes, by_name, world)
        body += struct.pack("<3f", *position)
        for rotation in rotations:
            body += struct.pack("<4f", *rotation)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(json.dumps(header, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n" + bytes(body))
    print(f"{OUT}  {frames} frames, {len(BONES)} bones, {OUT.stat().st_size} bytes")


if __name__ == "__main__":
    main()
