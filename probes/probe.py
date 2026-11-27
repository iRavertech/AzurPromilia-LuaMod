"""Submit a probe to the running game and print what it found.

The framework's probe service (Mods/system/services/code/probe.lua) picks the request up
from <Mods>/data/system/services/probe/inbox/request.json, runs it inside the game
(one slice per frame) and writes receipts/<id>.json and results/<id>.json.

    python probe.py status                      what the service is doing
    python probe.py list                        registered tasks
    python probe.py run ui_reachability         run a registered task
    python probe.py run cs_types --args "{\\"types\\": [\\"UnityEngine.Screen\\"]}"
    python probe.py eval scripts/example.lua    run an ad-hoc Lua chunk (gets ctx, args as ...)
    python probe.py eval -e "local ctx = ...; return ctx.Lookup('UnityEngine.Screen') ~= nil"
    python probe.py cancel                      cancel the running probe

options: --mods DIR   Mods folder next to the game exe (default: ../../AzurPromilia_Game/Mods)
         --timeout S  seconds the task may run inside the game (default 30, max 600)
         --wait S     seconds to wait for the game to pick the request up (default 15)
         --out FILE   also save the full result JSON to FILE
Exit code: 0 completed, 2 anything else (rejected / failed / timeout / not picked up).
"""
import argparse
import json
import os
import pathlib
import random
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
DEFAULT_MODS = HERE.parent.parent / "AzurPromilia_Game" / "Mods"
FINAL = {"completed", "failed", "rejected", "cancelled", "timeout", "interrupted"}


def read_json(path: pathlib.Path):
    for _ in range(5):
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            time.sleep(0.03)   # the game may be replacing the file right now
    return None


def write_json(path: pathlib.Path, value) -> None:
    temporary = path.with_name(path.name + f".{os.getpid()}.tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
    os.replace(temporary, path)


def main() -> int:
    parser = argparse.ArgumentParser(description="Run a probe inside the game", add_help=True)
    parser.add_argument("op", choices=["status", "list", "run", "eval", "cancel"])
    parser.add_argument("target", nargs="?", help="task name (run) or Lua file (eval)")
    parser.add_argument("-e", "--source", help="inline Lua for eval")
    parser.add_argument("--args", default=None, help="JSON object passed to the task")
    parser.add_argument("--mods", default=str(DEFAULT_MODS))
    parser.add_argument("--timeout", type=float, default=30)
    parser.add_argument("--wait", type=float, default=15)
    parser.add_argument("--out", default=None)
    options = parser.parse_args()

    queue = pathlib.Path(options.mods) / "data" / "system" / "services" / "probe"
    if not (queue / "inbox").is_dir():
        print(f"probe queue not found: {queue}\n(the framework has not been deployed to this Mods folder)")
        return 2

    if options.op == "cancel":
        write_json(queue / "control" / "cancel.json", {"requested_at": int(time.time())})
        print("cancel requested")
        return 0

    status = read_json(queue / "status.json") if (queue / "status.json").exists() else None
    age = None if not status else time.time() - float(status.get("epoch", 0))
    if age is None or age > 20:
        print("note: the probe service has not reported for a while"
              + ("" if age is None else f" ({age:.0f}s)") + " - is the game running with the framework loaded?")

    request = {"schema_version": 1, "op": options.op, "issued_at": int(time.time()), "timeout": options.timeout,
               "id": time.strftime("p%Y%m%d-%H%M%S-") + f"{random.randrange(16 ** 4):04x}"}
    if options.args:
        request["args"] = json.loads(options.args)
        if not isinstance(request["args"], dict):
            print("--args must be a JSON object")
            return 2
    if options.op == "run":
        if not options.target:
            print("run needs a task name (see: probe.py list)")
            return 2
        request["probe"] = options.target
    elif options.op == "eval":
        if options.source:
            request["source"] = options.source
        elif options.target:
            request["source"] = pathlib.Path(options.target).read_text(encoding="utf-8")
        else:
            print("eval needs a Lua file or -e \"code\"")
            return 2

    inbox = queue / "inbox" / "request.json"
    if inbox.exists():
        print("another request is still waiting in the inbox; try again in a moment")
        return 2
    write_json(inbox, request)

    receipt_path = queue / "receipts" / f"{request['id']}.json"
    deadline = time.time() + options.wait
    receipt = None
    while time.time() < deadline:
        receipt = read_json(receipt_path) if receipt_path.exists() else None
        if receipt:
            break
        time.sleep(0.1)
    if not receipt:
        try:
            inbox.unlink()   # never leave a request behind to run at some later game start
        except OSError:
            pass
        print("the game did not pick the request up (not running, or the framework is not loaded)")
        return 2

    deadline = time.time() + options.timeout + 10
    while receipt.get("state") not in FINAL and time.time() < deadline:
        time.sleep(0.1)
        receipt = read_json(receipt_path) or receipt
    result = read_json(queue / "results" / f"{request['id']}.json") or receipt
    text = json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True)
    if options.out:
        pathlib.Path(options.out).write_text(text, encoding="utf-8")
    try:
        print(text)
    except UnicodeEncodeError:
        sys.stdout.buffer.write(text.encode("utf-8", "replace") + b"\n")
    return 0 if result.get("state") == "completed" else 2


if __name__ == "__main__":
    sys.exit(main())
