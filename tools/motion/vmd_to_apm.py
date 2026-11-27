"""Convert an MMD motion (.vmd) into this framework's motion file (.apm) for the game's skeleton.

What it does
  1. samples every VMD bone at 30 fps (Bezier interpolation, as MMD does);
  2. runs forward kinematics on a generic MMD skeleton (mmd_rig.json) to get each bone's
     rotation in model space - MMD bones have no rest rotation, so this is simply the
     product of the keyed rotations down the chain;
  3. gives every mapped bone of the game's skeleton that same rotation, measured from a
     rest pose that is lined up with MMD's: the exported pose of the game character
     (probes\\results\\animation\\player_rig_hierarchy.json) with each bone swung so that
     it points the way the matching MMD bone points at rest;
  4. moves the hips by the MMD centre's travel, scaled by leg length.
  The waist (LowerBack, which carries the skirt) follows the pelvis, not the upper body:
  see WAIST_SHARE.

Legs
  - normally taken from the keyed leg rotations (足 / ひざ / 足首);
  - a motion that keys the foot IK targets (足ＩＫ) but not the knees gets its legs solved
    here, frame by frame: an analytic two-bone IK from the hip to the 足ＩＫ target, the knee
    turned the way the keyed thigh (足) points, the ankle keeping its own keyed rotation on
    top (see solve_leg). Neither keyed: refused.

Limits (stated, not hidden)
  - facial morphs and the camera: tools\\motion\\vmd_extras.py.
  - the game's helper bones (twist, assist) are not driven.

usage: python vmd_to_apm.py <in.vmd> <out.apm> [--rig hierarchy.json]
       python vmd_to_apm.py --check          how well the two rest poses line up, bone by bone
"""
import argparse
import json
import math
import pathlib
import struct
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import vmd  # noqa: E402

HERE = pathlib.Path(__file__).resolve().parent
DEFAULT_RIG = HERE.parents[1] / "probes" / "results" / "animation" / "player_rig_hierarchy.json"

# game bone <- MMD bone, and the child that tells which way each of them points at rest
MAP = [
    # game bone,      MMD bone,   game child,        MMD child
    ("Hips",          "下半身",    "Spine1",          "上半身2"),
    ("LowerBack",     "上半身",    "Spine",           "上半身2"),
    ("Spine",         "上半身",    "Spine1",          "上半身2"),
    ("Spine1",        "上半身2",   "Neck",            "首"),
    ("Neck",          "首",        "Head",            "頭"),
    ("Head",          "頭",        None,              None),
    ("LeftShoulder",  "左肩",      "LeftArm",         "左腕"),
    ("LeftArm",       "左腕",      "LeftForeArm",     "左ひじ"),
    ("LeftForeArm",   "左ひじ",    "LeftHand",        "左手首"),
    ("LeftHand",      "左手首",    "LeftHandFinger03_01", "左中指１"),
    ("RightShoulder", "右肩",      "RightArm",        "右腕"),
    ("RightArm",      "右腕",      "RightForeArm",    "右ひじ"),
    ("RightForeArm",  "右ひじ",    "RightHand",       "右手首"),
    ("RightHand",     "右手首",    "RightHandFinger03_01", "右中指１"),
    ("LeftUpLeg",     "左足",      "LeftLeg",         "左ひざ"),
    ("LeftLeg",       "左ひざ",    "LeftFoot",        "左足首"),
    ("LeftFoot",      "左足首",    "LeftToeBase",     "左つま先"),
    ("RightUpLeg",    "右足",      "RightLeg",        "右ひざ"),
    ("RightLeg",      "右ひざ",    "RightFoot",       "右足首"),
    ("RightFoot",     "右足首",    "RightToeBase",    "右つま先"),
]
# Fingers. The game numbers them from the little finger: Finger01 = little ... Finger04 =
# index, Finger05 = thumb (checked against the exported rig: Finger05 leaves the palm
# sideways, Finger04 is on the forward side like MMD's 人指). The last joint has no child
# to point at and takes over the correction of the joint before it.
for side, mmd_side in (("Left", "左"), ("Right", "右")):
    for number, finger, joints in ((5, "親指", "０１２"), (4, "人指", "１２３"), (3, "中指", "１２３"),
                                   (2, "薬指", "１２３"), (1, "小指", "１２３")):
        for joint in range(3):
            game = f"{side}HandFinger0{number}_0{joint + 1}"
            source = f"{mmd_side}{finger}{joints[joint]}"
            if joint < 2:
                MAP.append((game, source, f"{side}HandFinger0{number}_0{joint + 2}",
                            f"{mmd_side}{finger}{joints[joint + 1]}"))
            else:
                MAP.append((game, source, None, f"{side}HandFinger0{number}_0{joint}"))
# The waist. The game's skirt bones hang under LowerBack (Hips -> LowerBack -> Spine), so
# LowerBack has to move with the pelvis: given the whole upper-body bend (上半身) it would
# swing the skirt up with every lean (seen in game 2026-11-27). It takes the lower body's
# rotation and only this share of the way towards the upper body; Spine carries the rest.
WAIST_SHARE = 0.2
LEG_BONES = ("左足", "左ひざ", "右足", "右ひざ")
IK_TARGETS = ("左足ＩＫ", "右足ＩＫ")


# ---- quaternions (x, y, z, w); mul(a, b) applies b first ------------------------------
def mul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw,
            aw * bw - ax * bx - ay * by - az * bz)


def inv(q):
    return (-q[0], -q[1], -q[2], q[3])


def norm(q):
    length = math.sqrt(sum(v * v for v in q)) or 1.0
    return tuple(v / length for v in q)


def rotate(q, v):
    x, y, z = v
    qx, qy, qz, qw = q
    # v + 2 * cross(q.xyz, cross(q.xyz, v) + w * v)
    cx, cy, cz = qy * z - qz * y + qw * x, qz * x - qx * z + qw * y, qx * y - qy * x + qw * z
    return (x + 2 * (qy * cz - qz * cy), y + 2 * (qz * cx - qx * cz), z + 2 * (qx * cy - qy * cx))


def slerp(a, b, t):
    dot = sum(x * y for x, y in zip(a, b))
    if dot < 0:
        b, dot = tuple(-v for v in b), -dot
    if dot > 0.9995:
        return norm(tuple(x + (y - x) * t for x, y in zip(a, b)))
    theta = math.acos(max(-1.0, min(1.0, dot)))
    sa, sb = math.sin((1 - t) * theta), math.sin(t * theta)
    s = math.sin(theta)
    return tuple((x * sa + y * sb) / s for x, y in zip(a, b))


def unit(v):
    length = math.sqrt(sum(c * c for c in v))
    return tuple(c / length for c in v) if length > 1e-9 else None


def from_to(a, b):
    """Shortest rotation taking direction a onto direction b."""
    dot = max(-1.0, min(1.0, sum(x * y for x, y in zip(a, b))))
    if dot > 0.999999:
        return (0.0, 0.0, 0.0, 1.0)
    if dot < -0.999999:
        axis = unit((0.0, -a[2], a[1])) or (0.0, 0.0, 1.0)
        return (axis[0], axis[1], axis[2], 0.0)
    cross = (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
    return norm((cross[0], cross[1], cross[2], 1.0 + dot))


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def dot(a, b):
    return sum(x * y for x, y in zip(a, b))


def frame_quat(a, b):
    """Rotation whose x', y', z' axes are the orthonormal frame (a, b, a x b) - as a quaternion."""
    c = cross(a, b)
    m00, m01, m02 = a[0], b[0], c[0]
    m10, m11, m12 = a[1], b[1], c[1]
    m20, m21, m22 = a[2], b[2], c[2]
    trace = m00 + m11 + m22
    if trace > 0:
        k = math.sqrt(trace + 1.0) * 2
        q = ((m21 - m12) / k, (m02 - m20) / k, (m10 - m01) / k, k / 4)
    elif m00 > m11 and m00 > m22:
        k = math.sqrt(1.0 + m00 - m11 - m22) * 2
        q = (k / 4, (m01 + m10) / k, (m02 + m20) / k, (m21 - m12) / k)
    elif m11 > m22:
        k = math.sqrt(1.0 + m11 - m00 - m22) * 2
        q = ((m01 + m10) / k, k / 4, (m12 + m21) / k, (m02 - m20) / k)
    else:
        k = math.sqrt(1.0 + m22 - m00 - m11) * 2
        q = ((m02 + m20) / k, (m12 + m21) / k, k / 4, (m10 - m01) / k)
    return norm(q)


def aim(rest_direction, direction, rest_pole, pole):
    """Rotation taking rest_direction onto direction, with rest_pole turned as near to pole as can be."""
    a0 = unit(rest_direction)
    b0 = unit(tuple(x - a0[i] * dot(rest_pole, a0) for i, x in enumerate(rest_pole)))
    a1 = unit(direction)
    b1 = unit(tuple(x - a1[i] * dot(pole, a1) for i, x in enumerate(pole))) or b0
    return mul(frame_quat(a1, b1), inv(frame_quat(a0, b0)))


def solve_leg(hip, target, thigh_rest, shin_rest, thigh_keyed):
    """Two-bone IK in model space (MMD bones have no rest rotation: world rotation = the
    rotation from the rest pose). hip: the hip joint; target: the 足ＩＫ position; thigh_rest /
    shin_rest: rest offsets hip->knee and knee->ankle; thigh_keyed: the keyed world rotation of
    the thigh, which says which way the knee points. -> thigh and shin world rotations."""
    l1, l2 = math.sqrt(dot(thigh_rest, thigh_rest)), math.sqrt(dot(shin_rest, shin_rest))
    reach = tuple(t - h for t, h in zip(target, hip))
    d = math.sqrt(dot(reach, reach))
    d = max(abs(l1 - l2) + 1e-4, min(l1 + l2 - 1e-4, d))
    u = unit(reach) or unit(thigh_rest)
    pole = rotate(thigh_keyed, (0.0, 0.0, 1.0))          # the knee goes forward, the way the thigh faces
    v = unit(tuple(x - u[i] * dot(pole, u) for i, x in enumerate(pole))) or unit(cross(u, (1.0, 0.0, 0.0)))
    cos_a = max(-1.0, min(1.0, (l1 * l1 + d * d - l2 * l2) / (2 * l1 * d)))
    sin_a = math.sqrt(1.0 - cos_a * cos_a)
    knee = tuple(hip[i] + u[i] * l1 * cos_a + v[i] * l1 * sin_a for i in range(3))
    ankle = tuple(hip[i] + u[i] * d for i in range(3))
    forward = (0.0, 0.0, 1.0)
    thigh = aim(thigh_rest, tuple(k - h for k, h in zip(knee, hip)), forward, v)
    shin = aim(shin_rest, tuple(a - k for a, k in zip(ankle, knee)), forward, v)
    return thigh, shin, knee, ankle


# ---- MMD interpolation ----------------------------------------------------------------
def bezier(curve, s):
    x1, y1, x2, y2 = curve
    if (x1, y1, x2, y2) == (20 / 127.0, 20 / 127.0, 107 / 127.0, 107 / 127.0) or (x1 == y1 and x2 == y2):
        return s
    low, high = 0.0, 1.0
    for _ in range(18):
        t = (low + high) / 2
        x = 3 * (1 - t) ** 2 * t * x1 + 3 * (1 - t) * t * t * x2 + t ** 3
        if x < s:
            low = t
        else:
            high = t
    t = (low + high) / 2
    return 3 * (1 - t) ** 2 * t * y1 + 3 * (1 - t) * t * t * y2 + t ** 3


def to_unity_rotation(q):
    return (-q[0], q[1], -q[2], q[3])          # half a turn about Y: MMD faces -Z, the game +Z


def sample_bone(keys, frames, unit_scale):
    """-> per frame (position offset in metres, rotation), both in Unity model space."""
    result = []
    index = 0
    for frame in range(frames):
        while index + 1 < len(keys) and keys[index + 1].frame <= frame:
            index += 1
        current = keys[index]
        if frame <= current.frame or index + 1 >= len(keys):
            position, rotation = current.position, current.rotation
        else:
            following = keys[index + 1]
            s = (frame - current.frame) / (following.frame - current.frame)
            position = tuple(a + (b - a) * bezier(following.curves[axis], s)
                             for axis, (a, b) in enumerate(zip(current.position, following.position)))
            rotation = slerp(current.rotation, following.rotation, bezier(following.curves[3], s))
        result.append(((-position[0] * unit_scale, position[1] * unit_scale, -position[2] * unit_scale),
                       to_unity_rotation(norm(rotation))))
    return result


# ---- skeletons ------------------------------------------------------------------------
def load_game_rig(path):
    nodes = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))["nodes"]
    index_of = {}
    for index, node in enumerate(nodes):
        index_of.setdefault(node["name"], index)
    rotation, position = [None] * len(nodes), [None] * len(nodes)
    for index, node in enumerate(nodes):
        parent = node["parent"] - 1
        if parent < 0:                       # the model root carries the world placement
            rotation[index], position[index] = (0.0, 0.0, 0.0, 1.0), (0.0, 0.0, 0.0)
        else:
            rotation[index] = mul(rotation[parent], tuple(node["r"]))
            offset = rotate(rotation[parent], tuple(node["p"]))
            position[index] = tuple(a + b for a, b in zip(position[parent], offset))
    return nodes, index_of, rotation, position


def load_mmd_rig():
    data = json.loads((HERE / "mmd_rig.json").read_text(encoding="utf-8"))
    bones = data["bones"]
    index_of = {bone["name"]: index for index, bone in enumerate(bones)}
    position = [None] * len(bones)
    for index, bone in enumerate(bones):
        parent = bone["parent"]
        position[index] = tuple(bone["p"]) if parent < 0 else tuple(a + b for a, b in zip(position[parent], bone["p"]))
    return bones, index_of, position, data["unit"]


def convert(vmd_path, apm_path, rig_path):
    motion = vmd.load(vmd_path)
    frames = motion.last_frame + 1
    game_nodes, game_index, game_rotation, game_position = load_game_rig(rig_path)
    mmd_bones, mmd_index, mmd_position, unit_scale = load_mmd_rig()

    keyed_legs = [name for name in LEG_BONES if len(motion.bones.get(name, ())) > 4]
    solve_ik = len(keyed_legs) < len(LEG_BONES)
    if solve_ik and not all(len(motion.bones.get(name, ())) > 4 for name in IK_TARGETS):
        raise SystemExit("这个动作既没有烘焙腿部旋转，也没有足ＩＫ目标，腿没法还原："
                         + ", ".join(sorted(set(LEG_BONES) - set(keyed_legs))))
    if solve_ik:
        print("  legs: solving the foot IK (no keyed knees)", file=sys.stderr)

    # 1. sampled tracks for every MMD bone of the generic skeleton that the motion keys
    identity = ((0.0, 0.0, 0.0), (0.0, 0.0, 0.0, 1.0))
    tracks = {}
    for name in mmd_index:
        keys = motion.bones.get(name)
        if keys:
            tracks[name] = sample_bone(keys, frames, unit_scale)

    # 2. the rest pose of the game skeleton, lined up with MMD's
    aligned, targets = {}, []
    for game_name, mmd_name, game_child, mmd_child in MAP:
        if game_name not in game_index or mmd_name not in mmd_index:
            print(f"  skipped {game_name} <- {mmd_name}: bone missing", file=sys.stderr)
            continue
        correction = (0.0, 0.0, 0.0, 1.0)
        if game_child in game_index and mmd_child in mmd_index:
            game_direction = unit(tuple(a - b for a, b in zip(game_position[game_index[game_child]],
                                                              game_position[game_index[game_name]])))
            mmd_direction = unit(tuple(a - b for a, b in zip(mmd_position[mmd_index[mmd_child]],
                                                             mmd_position[mmd_index[mmd_name]])))
            if game_name.endswith("Foot") and game_direction and mmd_direction:
                # Feet line up by heading only. Both characters stand flat in their rest
                # pose, but this one wears heels: its foot bone points far more steeply
                # down than MMD's, and matching that slope would tip the toes up.
                game_direction = unit((game_direction[0], 0.0, game_direction[2]))
                mmd_direction = unit((mmd_direction[0], 0.0, mmd_direction[2]))
            if game_direction and mmd_direction:
                correction = from_to(game_direction, mmd_direction)
        elif game_name == "Head" and "Neck" in aligned:
            correction = aligned["Neck"][1]
        elif game_child is None and mmd_child in aligned:
            correction = aligned[mmd_child][1]       # a chain's last joint: same as the joint before
        aligned[game_name] = (mul(correction, game_rotation[game_index[game_name]]), correction)
        targets.append((game_name, mmd_name))

    # 3. per frame: MMD forward kinematics, then the game's local rotations
    hips_rest = tuple(game_nodes[game_index["Hips"]]["p"])
    leg = lambda rig_position, index, a, b: math.dist(rig_position[index[a]], rig_position[index[b]])  # noqa: E731
    game_leg = (leg(game_position, game_index, "LeftUpLeg", "LeftLeg") + leg(game_position, game_index, "LeftLeg", "LeftFoot"))
    mmd_leg = (leg(mmd_position, mmd_index, "左足", "左ひざ") + leg(mmd_position, mmd_index, "左ひざ", "左足首"))
    travel_scale = game_leg / mmd_leg
    hips_parent = game_rotation[game_nodes[game_index["Hips"]]["parent"] - 1]
    hips_source = mmd_index["下半身"]

    body = bytearray()
    for frame in range(frames):
        world = [None] * len(mmd_bones)
        place = [None] * len(mmd_bones)
        for index, bone in enumerate(mmd_bones):
            offset, local = tracks[bone["name"]][frame] if bone["name"] in tracks else identity
            parent = bone["parent"]
            rest = tuple(bone["p"])
            step = tuple(a + b for a, b in zip(rest, offset))
            if parent < 0:
                world[index], place[index] = local, step
            else:
                world[index] = mul(world[parent], local)
                place[index] = tuple(a + b for a, b in zip(place[parent], rotate(world[parent], step)))
        if solve_ik:
            for side in ("左", "右"):
                hip_i, knee_i = mmd_index[side + "足"], mmd_index[side + "ひざ"]
                ankle_i, toe_i, ik_i = mmd_index[side + "足首"], mmd_index[side + "つま先"], mmd_index[side + "足ＩＫ"]
                thigh, shin, knee, ankle = solve_leg(place[hip_i], place[ik_i], tuple(mmd_bones[knee_i]["p"]),
                                                     tuple(mmd_bones[ankle_i]["p"]), world[hip_i])
                world[hip_i], world[knee_i], place[knee_i], place[ankle_i] = thigh, shin, knee, ankle
                ankle_local = tracks[side + "足首"][frame][1] if side + "足首" in tracks else identity[1]
                world[ankle_i] = mul(shin, ankle_local)
                toe_local = tracks[side + "つま先"][frame][1] if side + "つま先" in tracks else identity[1]
                world[toe_i] = mul(world[ankle_i], toe_local)
                place[toe_i] = tuple(a + b for a, b in zip(ankle, rotate(world[ankle_i], tuple(mmd_bones[toe_i]["p"]))))
        # how far the hips are from where they rest (a leaning centre swings them too)
        travel = [a - b for a, b in zip(place[hips_source], mmd_position[hips_source])]
        game_world = {}
        rotations = []
        for game_name, mmd_name in targets:
            source = world[mmd_index[mmd_name]]
            if game_name == "LowerBack":
                source = slerp(world[hips_source], source, WAIST_SHARE)
            game_world[game_name] = mul(source, aligned[game_name][0])
        for game_name, _ in targets:
            node = game_nodes[game_index[game_name]]
            parent_name = game_nodes[node["parent"] - 1]["name"]
            parent_world = game_world.get(parent_name, game_rotation[node["parent"] - 1])
            rotations.append(norm(mul(inv(parent_world), game_world[game_name])))
        moved = rotate(inv(hips_parent), tuple(v * travel_scale for v in travel))
        body += struct.pack("<3f", hips_rest[0] + moved[0], hips_rest[1] + moved[1], hips_rest[2] + moved[2])
        for rotation in rotations:
            body += struct.pack("<4f", *rotation)

    header = {"format": "apm1", "fps": vmd.FPS, "frames": frames, "duration": frames / vmd.FPS,
              "bones": [name for name, _ in targets], "root": "Hips", "root_rest": list(hips_rest),
              "source": pathlib.Path(vmd_path).name, "source_model": motion.model, "legs": "ik" if solve_ik else "keyed"}
    apm_path = pathlib.Path(apm_path)
    apm_path.parent.mkdir(parents=True, exist_ok=True)
    apm_path.write_bytes(json.dumps(header, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n" + bytes(body))
    print(f"{apm_path}: {frames} frames ({frames / vmd.FPS:.1f} s), {len(targets)} bones, "
          f"{apm_path.stat().st_size} bytes, travel scale {travel_scale:.3f}")
    return header


def check(rig_path):
    """With every MMD bone at rest, each mapped game bone has to point the way its MMD bone does."""
    game_nodes, game_index, game_rotation, game_position = load_game_rig(rig_path)
    _, mmd_index, mmd_position, _ = load_mmd_rig()
    worst = 0.0
    for game_name, mmd_name, game_child, mmd_child in MAP:
        if game_child is None or game_name not in game_index or game_child not in game_index:
            continue
        if mmd_name not in mmd_index or mmd_child not in mmd_index:
            continue
        before = unit(tuple(a - b for a, b in zip(game_position[game_index[game_child]],
                                                  game_position[game_index[game_name]])))
        wanted = unit(tuple(a - b for a, b in zip(mmd_position[mmd_index[mmd_child]], mmd_position[mmd_index[mmd_name]])))
        correction = from_to(before, wanted)
        after = rotate(correction, before)
        swing = math.degrees(math.acos(max(-1.0, min(1.0, sum(a * b for a, b in zip(before, wanted))))))
        error = math.degrees(math.acos(max(-1.0, min(1.0, sum(a * b for a, b in zip(after, wanted))))))
        worst = max(worst, error)
        print(f"  {game_name:<22} <- {mmd_name:<6} swung {swing:6.1f} deg to line up, residual {error:.3f} deg")
    print(f"worst residual: {worst:.4f} deg")
    return worst


def main():
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("vmd", nargs="?")
    parser.add_argument("apm", nargs="?")
    parser.add_argument("--rig", default=str(DEFAULT_RIG))
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.check:
        raise SystemExit(0 if check(args.rig) < 0.01 else 1)
    if not args.vmd or not args.apm:
        parser.error("需要输入的 .vmd 和输出的 .apm")
    convert(args.vmd, args.apm, args.rig)


if __name__ == "__main__":
    main()
