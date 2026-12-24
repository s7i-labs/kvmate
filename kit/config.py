"""What the scripts in kit/ share. Standard library only.

    from config import CANNOT, FAILED, OK, TIMEOUT, dev_shell, done, load, output, run, stop

    app = load()                       app.toml as a dict, plus app["root"], the repo's folder (a Path)
    dev_shell("xcodegen")              start again inside `nix develop` if a tool is missing
    output("git", "status")            what a command prints; stops the script with exit 2 if it fails
    run(cmd, log, timeout=600)         run with all output in a log file; returns the exit code, or 75 if it ran out of time
                                       echo="scene: " also prints what follows that in the log, as it comes
    stop("what's wrong. The fix.")     print it and exit 2
    done("lane quick", code, ran=8)    print the last line, and return the code for sys.exit
    read_json(text), catalog(data)     for String Catalogs: read one, refusing a key given twice, and write our format

A script in a subfolder, such as kit/release/, first adds this folder:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

OK, FAILED, CANNOT, TIMEOUT = 0, 1, 2, 75
NIX = "/nix/var/nix/profiles/default/bin/nix"


def load(root=None):
    try: import tomllib
    except ImportError: stop("this needs Python 3.11 or later. Run it inside `nix develop`.")
    root = Path(root or os.environ.get("APP_ROOT") or Path(__file__).resolve().parent.parent)
    try: app = tomllib.loads((root / "app.toml").read_text())
    except (OSError, tomllib.TOMLDecodeError) as problem: stop(f"can't read {root / 'app.toml'}: {problem}")
    for part in ("features", "decisions", "lanes"): app.setdefault(part, {})
    return {**app, "root": root}


def stop(message, code=CANNOT):
    print(f"error: {message}", file=sys.stderr, flush=True)
    sys.exit(code)


def dev_shell(*tools):
    """Agents often forget the dev shell, so a script that needs its tools goes there by itself."""
    missing = [tool for tool in tools if not shutil.which(tool)]
    if not missing: return
    root = Path(__file__).resolve().parent.parent
    nix = shutil.which("nix") or (NIX if os.path.exists(NIX) else None)
    if not nix or not (root / "flake.nix").exists() or os.environ.get("KIT_IN_DEV_SHELL"):
        stop(f"{', '.join(missing)} not found. Run this inside `nix develop`.")
    os.environ["KIT_IN_DEV_SHELL"] = "1"
    os.execv(nix, [nix, "develop", str(root), "--command", "python3", *sys.argv])


def output(*cmd, **options):
    try: result = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, **options)
    except FileNotFoundError: stop(f"{cmd[0]} not found.")
    if result.returncode: stop(f"`{' '.join(map(str, cmd[:4]))}` failed: {(result.stderr or result.stdout).strip()[-600:]}")
    return result.stdout


def run(cmd, log, timeout=None, append=False, saying=None, started=None, echo=None, **options):
    """`saying` prints a line every 30 seconds. `started` is called with the process ID, which is also its group."""
    log = Path(log); log.parent.mkdir(parents=True, exist_ok=True)
    env = {**(options.pop("env", None) or os.environ)}
    for name in ("SDKROOT", "DEVELOPER_DIR"):  # Nix's own would lead xcodebuild away from Xcode.
        if env.get(name, "").startswith("/nix/"): del env[name]
    begin, pause, said, rest = time.monotonic(), 1 if echo else 30, 30, ""
    with open(log, "a" if append else "w") as out, open(log, errors="replace") as written:
        written.seek(0, os.SEEK_END)
        def show():
            nonlocal rest
            if not echo: return
            *lines, rest = (rest + written.read()).split("\n")
            for line in lines:
                if echo in line: print("  " + line[line.index(echo):].strip(), flush=True)
        try: process = subprocess.Popen([str(c) for c in cmd], stdout=out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                        start_new_session=True, env=env, **options)
        except FileNotFoundError: stop(f"{cmd[0]} not found.")
        try:
            if started: started(process.pid)
            while True:
                left = None if timeout is None else begin + timeout - time.monotonic()
                try: return process.wait(pause if left is None else max(0, min(pause, left)))
                except subprocess.TimeoutExpired: pass
                finally: show()
                if left is not None and left <= pause: return TIMEOUT
                if saying and time.monotonic() - begin >= said: print(f"  {saying}, {said} s so far", flush=True); said += 30
        finally:
            if process.poll() is None: end_group(process.pid, process)


def end_group(group, process=None):
    """Stops a command and everything it started: politely, then not."""
    for sign in (signal.SIGTERM, signal.SIGKILL):
        try: os.killpg(group, sign)
        except (ProcessLookupError, PermissionError): return
        for _ in range(50):
            if process: process.poll()
            try: os.killpg(group, 0)
            except (ProcessLookupError, PermissionError): return
            time.sleep(0.1)


def done(name, code, waited=0, ran=0, note=""):
    word = {OK: "passed", FAILED: "FAILED", CANNOT: "COULDN'T RUN", TIMEOUT: "TIMED OUT"}.get(code, "FAILED")
    print(f"{name}: {word}{', ' + note if note else ''} (waited {waited:.0f} s, ran {ran:.0f} s, exit {code})", flush=True)
    return code


def read_json(text):
    def once(pairs):
        found = dict(pairs)
        if len(found) != len(pairs): raise ValueError("a key is there twice")
        return found
    return json.loads(text, object_pairs_hook=once)


def catalog(data):
    """A String Catalog the way Xcode writes it, but with every key sorted, so that branches seldom clash."""
    return json.dumps(data, indent=2, separators=(",", " : "), ensure_ascii=False, sort_keys=True)
