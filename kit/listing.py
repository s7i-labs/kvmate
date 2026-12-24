"""The App Store page as files: reads metadata/, checks Apple's limits and writes build/store/metadata/ for asc. Used by kit/store."""
import datetime
import json
import re
import shutil

import apple
import marked

# https://developer.apple.com/help/app-store-connect/reference/platform-version-information/
LIMITS = {"name": 30, "subtitle": 30, "keywords": 100, "promotional-text": 170, "description": 4000, "whats-new": 4000, "review-notes": 4000}
# Apple often refuses other platforms' names, prices in the text and claims nobody can check. Worth a look, not always wrong.
RISKY = ["best", "#1", "number one", "free", "android", "google play", "beta", "coming soon", "guaranteed"]


def read(app):
    """The texts, without what isn't ready."""
    folder = app["root"] / "metadata/source"
    missing = [name for name in LIMITS if not (folder / f"{name}.txt").exists()]
    if missing: raise apple.Stop(f"metadata/source/{missing[0]}.txt is missing", 2)
    return {name: marked.show((folder / f"{name}.txt").read_text(), app["features"], f"{name}.txt").strip() for name in LIMITS}


def size(name, text):
    """Apple counts keywords in bytes and the rest in characters."""
    return len(text.encode() if name == "keywords" else text)


def problems(text):
    """What's wrong, what's still to fill in, and what's worth a look."""
    found, look = [], []
    for name, limit in LIMITS.items():
        if not 0 < size(name, text[name]) <= limit: found.append(f"{name}.txt is {size(name, text[name])} long, and Apple takes 1 to {limit}")
        if name == "review-notes": continue
        look += [f'{name}.txt says "{word}", which Apple often refuses' for word in RISKY
                 if re.search(rf"(?<!\w){re.escape(word)}(?!\w)", text[name], re.I)]
    words = text["keywords"].split(",")
    taken = set(re.findall(r"\w+", f"{text['name']} {text['subtitle']}".lower()))
    found += [f'the keyword "{word}" is there twice, has a space beside it, or is already in the name or subtitle: it wastes room'
              for word in words if words.count(word) > 1 or word.lower() in taken or word != word.strip()]
    return list(dict.fromkeys(found)), [place for name in LIMITS for place in marked.to_fill(text[name], f"{name}.txt")], look


# What the app may ask for, as project.yml or the code has it, and what the review notes then have to mention.
ASKS = {"NSFaceIDUsageDescription": "Face ID", "NSCameraUsageDescription": "camera", "NSPhotoLibrary": "photo", "NSMicrophoneUsageDescription": "microphone",
        "NSLocation": "location", "NSContactsUsageDescription": "contacts", "NSCalendars": "calendar", "NSReminders": "reminders", "NSHealth": "Health",
        "NSSpeechRecognitionUsageDescription": "speech", "NSBluetooth": "Bluetooth", "NSMotionUsageDescription": "motion", "NSUserTracking": "tracking",
        ".requestAuthorization(options:": "notification"}


def unsaid_permissions(app, notes):
    """App Review tries every permission, so the notes have to say when each one is asked for."""
    root = app["root"]
    code = (root / "project.yml").read_text() + "".join(path.read_text() for path in sorted((root / "App").rglob("*.swift")))
    return [f'review-notes.txt doesn\'t say when the app asks for "{word}", which the code does' for key, word in ASKS.items() if key in code and word.lower() not in notes.lower()]


def age_rating(app):
    """The honest answers, raised to 18+ if the owner chose that."""
    answers = json.loads((app["root"] / "metadata/age-rating.json").read_text())
    if app["decisions"].get("adults_only"): answers["ageRatingOverrideV2"] = "EIGHTEEN_PLUS"
    return answers


def same_rating(want, got):
    """Apple gives FREQUENT back as FREQUENT_OR_INTENSE, and INFREQUENT as INFREQUENT_OR_MILD. asc calls that a failure."""
    return got == want or (want in ("FREQUENT", "INFREQUENT") and str(got).startswith(f"{want}_OR_"))


def write(app, text, version):
    """Returns the folder that `asc metadata apply` reads."""
    folder = app["root"] / "build/store/metadata"
    shutil.rmtree(folder, ignore_errors=True)
    address = f"https://{app['domain']}"
    page = {"description": text["description"], "keywords": text["keywords"], "promotionalText": text["promotional-text"],
            "marketingUrl": address, "supportUrl": f"{address}/#support"}
    # Apple doesn't offer "What's New" on an app's first version.
    if app.get("released"): page["whatsNew"] = text["whats-new"]
    files = {
        "app-info/en-US.json": {"name": text["name"], "subtitle": text["subtitle"], "privacyPolicyUrl": f"{address}/privacy"},
        f"version/{version}/en-US.json": page,
        "categories.json": {"primaryCategory": app["category"]},
        "age-rating.json": age_rating(app),
        # The contact's name, phone and email are typed into App Store Connect by the owner, never saved here.
        "review-information.json": {"demoAccountRequired": False, "notes": text["review-notes"]},
    }
    for name, values in files.items():
        path = folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(values, indent=2, ensure_ascii=False) + "\n")
    return folder


def copyright_line(app):
    return f"{datetime.date.today().year} {app['company']}"
