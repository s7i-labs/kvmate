"""What kit/release, kit/store and kit/doctor share: asking Apple through asc, the lock, the website and the log."""
import datetime
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path

import config
import marked

EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"}
RELEASED = {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION", "REMOVED_FROM_SALE", "DEVELOPER_REMOVED_FROM_SALE"}
IN_REVIEW = {"WAITING_FOR_REVIEW", "IN_REVIEW"}
UNLOCK = "The Mac is locked, so Xcode can't sign. Unlock it, leave it open and plugged in, run `caffeinate -di &`, then try again."


class Stop(Exception):
    """Ends the command. 1: the answer is no. 2: it couldn't run. 75: it took too long."""

    def __init__(self, message, code=1):
        super().__init__(message)
        self.code = code


def run(*command, timeout=60, **options):
    """Exit code and everything it printed. 127: there's no such command. 124: it didn't answer in time."""
    try:
        done = subprocess.run([str(part) for part in command], capture_output=True, text=True, errors="replace",
                              timeout=timeout, stdin=options.pop("stdin", subprocess.DEVNULL), **options)
        return done.returncode, done.stdout, done.stderr
    except FileNotFoundError: return 127, "", f"{command[0]}: not found"
    except subprocess.TimeoutExpired: return 124, "", f"{command[0]} didn't answer in {timeout} s"


def command(name):
    """Another script in kit/, as a module."""
    loader = importlib.machinery.SourceFileLoader(f"kit_{name}", str(Path(__file__).with_name(name)))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


def git(root, *arguments):
    code, out, error = run("git", "-C", root, *arguments)
    if code: raise Stop(f"git {arguments[0]}: {error.strip()}", 2)
    return out.strip()


def locked():
    """Doesn't prompt. None: can't tell."""
    code, out, _ = run("ioreg", "-n", "Root", "-d1", timeout=10)
    answer = re.search(r'"IOConsoleLocked" = (Yes|No)', out)
    return answer[1] == "Yes" if answer else None


class NoApp(Stop):
    """The owner hasn't made the app's record at Apple yet."""


class Asc:
    """App Store Connect, for this app. Reading is always allowed. Changing needs `go`, or it's only printed."""

    def __init__(self, app, go=False):
        self.config, self.go = app, go
        self.cache = app["root"] / "build/ids.json"

    def call(self, *arguments, timeout=180, changes=False):
        # asc itself refuses to change anything, except for `change` below with --go.
        environment = {key: value for key, value in os.environ.items() if key != "ASC_READ_ONLY"} | ({} if changes and self.go else {"ASC_READ_ONLY": "1"})
        return run("asc", "--profile", self.config["asc_profile"], *arguments, "--output", "json", timeout=timeout, env=environment)

    def read(self, *arguments):
        code, out, error = self.call(*arguments)
        if code == 127: raise Stop("asc isn't here. Run this inside the dev shell: nix develop", 2)
        try: value = json.loads(out)
        except ValueError: value = None
        if code or value is None:
            raise Stop(f"asc {' '.join(arguments[:2])}: {last(error or out)}\nIf it's the sign-in, kit/doctor says how to fix it.", 2)
        return value

    def change(self, *arguments, timeout=900):
        print(("  asc " if self.go else "  would run: asc ") + " ".join(short(part) for part in arguments))
        if not self.go: return None
        code, out, error = self.call(*arguments, timeout=timeout, changes=True)
        if code: raise Stop(f"asc {' '.join(arguments[:2])} failed: {last(error or out)}")
        try: return json.loads(out)
        except ValueError: return {}

    def app(self):
        """Apple's number for the app, from its bundle ID."""
        bundle = self.config["bundle_id"]
        known = json.loads(self.cache.read_text()) if self.cache.exists() else {}
        if bundle not in known:
            found = self.read("apps", "list", "--bundle-id", bundle)["data"]
            if len(found) != 1:
                raise NoApp(f"App Store Connect has {len(found)} apps with the bundle ID {bundle}. The owner makes the app there first.", 2)
            known[bundle] = found[0]["id"]
            self.cache.parent.mkdir(exist_ok=True)
            self.cache.write_text(json.dumps(known) + "\n")
        return known[bundle]

    def builds(self, version=None):
        """All builds, or the ones of a version that haven't expired."""
        only = ["--version", version, "--exclude-expired"] if version else []
        return [{"id": item["id"], "number": number(item["attributes"]["version"]), "state": item["attributes"]["processingState"],
                 "uploaded": item["attributes"].get("uploadedDate") or ""}
                for item in self.read("builds", "list", "--app", self.app(), *only, "--processing-state", "all", "--paginate")["data"]]

    def uploads(self):
        return [{"id": item["id"], "number": number(item["attributes"]["cfBundleVersion"]),
                 "state": (item["attributes"].get("state") or {}).get("state")}
                for item in self.read("builds", "uploads", "list", "--app", self.app(), "--paginate")["data"]]

    def version(self, name):
        """The App Store page for this version, or None."""
        found = [item for item in self.read("versions", "list", "--app", self.app(), "--version", name)["data"]]
        if not found: return None
        # `versions list` is flat in some releases of asc and nested in others.
        facts = {**found[0], **found[0].get("attributes", {})}
        return {"id": facts["id"], "state": facts.get("appVersionState") or facts.get("state") or facts.get("appStoreState")}

    def is_released(self):
        """Whether any version of the app has been on sale."""
        states = {item["attributes"].get(key) for item in self.read("versions", "list", "--app", self.app(), "--paginate")["data"] for key in ("appVersionState", "appStoreState")}
        return bool(states & RELEASED)

    def attached(self, version_id):
        """The build on a version's page, or None."""
        answer = self.read("versions", "view", "--version-id", version_id, "--include-build")["data"]
        return ((answer.get("relationships", {}).get("build") or {}).get("data") or {}).get("id")

    def submissions(self):
        """The ones Apple still has open."""
        found = self.read("review", "submissions-list", "--app", self.app())["data"]
        return [{"id": item["id"], "state": item["attributes"]["state"]} for item in found if item["attributes"]["state"] != "COMPLETE"]


def number(text):
    return int(text) if re.fullmatch(r"\d+", text or "") else 0


def short(text):
    text = " ".join(str(text).split())
    text = text if len(text) <= 70 else text[:67] + "..."
    return f'"{text}"' if " " in text else text


def last(text):
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    errors = [line for line in lines if line.lower().startswith("error")]
    return (errors or lines or ["no message"])[-1][:300]


def marketing_version(root):
    found = re.search(r"""MARKETING_VERSION:\s*["']?([\d.]+)""", (root / "project.yml").read_text())
    if not found: raise Stop("project.yml has no MARKETING_VERSION", 2)
    return found[1]


def live_site(domain):
    """What the published website says it is: a version, "" when it's something else, None when nothing answers."""
    request = urllib.request.Request(f"https://{domain}/version.txt", headers={"User-Agent": "kit", "Cache-Control": "no-cache"})
    try:
        with urllib.request.urlopen(request, timeout=10) as answer: text = answer.read(200).decode(errors="replace").strip()
    except urllib.error.HTTPError: return ""
    except OSError: return None
    return text if re.fullmatch(r"[0-9a-f]{16}", text) else ""


def log(root, line):
    """Adds a line at the end of the Log in docs/STATE.md."""
    path = root / "docs/STATE.md"
    text = path.read_text().rstrip("\n") if path.exists() else "# State\n\n## Log"
    if not re.search(r"^## Log\s*$", text, re.M): text += "\n\n## Log"
    before, heading, after = re.split(r"^(## Log[ \t]*)$", text, maxsplit=1, flags=re.M)
    section, *rest = re.split(r"(?=^## )", after, maxsplit=1, flags=re.M)
    entry = f"- {datetime.datetime.now():%Y-%m-%d %H:%M}: {' '.join(line.split())}"
    text = before + heading + "\n" + "\n".join(filter(None, [section.strip("\n"), entry])) + "\n"
    path.parent.mkdir(exist_ok=True)
    path.write_text(text + ("\n" + rest[0] + "\n" if rest else ""))


def main(work, name):
    """Runs a command's work. Problems print without a traceback, and the last line is the kit's usual one."""
    started = time.monotonic()
    try: note, code = work() or "", config.OK
    except (Stop, marked.Problem) as problem:
        print(f"PROBLEM: {problem}")
        note, code = "", getattr(problem, "code", config.FAILED)
    except KeyboardInterrupt: note, code = "stopped", config.CANNOT
    raise SystemExit(config.done(name, code, ran=time.monotonic() - started, note=note))
