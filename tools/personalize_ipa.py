#!/usr/bin/env python3
"""Adds the owner's private values to a BLANK unsigned IPA built by the public workflow.

    personalize_ipa.py BLANK.ipa VALUES.env REFERENCE.ipa OUT.ipa

VALUES.env holds BACKEND_HOST, APP_TOKEN and APP_BUNDLE_ID (one KEY=value per line). It is kept privately and is
never part of this repository. REFERENCE.ipa is an earlier working personal IPA, used to check that the app id is
exactly the same as the installed app's (a different id installs as a second, empty app).

Edits only these keys, in the main app AND in PlugIns/ShareExtension.appex:
  BackendHost, AppToken, CFBundleIdentifier (extension: app id + ".share")
Everything else in the zip (entry order, names, file permissions) is copied unchanged. Secrets are never printed.
Run with:  python3 -I tools/personalize_ipa.py ...
"""
import plistlib
import sys
import zipfile

APP_PLIST = "Payload/RecipeShare.app/Info.plist"
EXT_PLIST = "Payload/RecipeShare.app/PlugIns/ShareExtension.appex/Info.plist"
BLANK_ID = "com.example.multitool"


def fail(message):
    print("STOP: " + message)
    sys.exit(1)


def load_plist(data):
    return plistlib.loads(data), (plistlib.FMT_BINARY if data.startswith(b"bplist") else plistlib.FMT_XML)


def read_values(path):
    values = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                key, value = line.split("=", 1)
                values[key.strip()] = value.strip()
    for key in ("BACKEND_HOST", "APP_TOKEN", "APP_BUNDLE_ID"):
        if not values.get(key):
            fail(f"{key} is missing from the values file.")
    if "://" in values["BACKEND_HOST"] or "/" in values["BACKEND_HOST"]:
        fail("BACKEND_HOST must be the bare host (no https:// and no path).")
    return values


def main():
    if len(sys.argv) != 5:
        fail(__doc__)
    blank_path, values_path, reference_path, out_path = sys.argv[1:]
    values = read_values(values_path)
    app_id = values["APP_BUNDLE_ID"]
    ext_id = app_id + ".share"

    # 1. The app id must be exactly the one in the earlier working IPA.
    with zipfile.ZipFile(reference_path) as ref:
        ref_app, _ = load_plist(ref.read(APP_PLIST))
        ref_ext, _ = load_plist(ref.read(EXT_PLIST))
    if ref_app["CFBundleIdentifier"] != app_id or ref_ext["CFBundleIdentifier"] != ext_id:
        fail("The app id in the values file is NOT the same as in the earlier working IPA. Not building: it would install as a separate app.")

    # 2. The blank IPA must really be blank.
    with zipfile.ZipFile(blank_path) as blank:
        entries = blank.infolist()
        original = {info.filename: blank.read(info.filename) for info in entries if not info.is_dir()}
    for name, expected in ((APP_PLIST, BLANK_ID), (EXT_PLIST, BLANK_ID + ".share")):
        if name not in original:
            fail(f"{name} is not in the blank IPA.")
        plist, _ = load_plist(original[name])
        if plist.get("CFBundleIdentifier") != expected:
            fail(f"{name} does not have the blank app id; this is not a blank build.")
        if not str(plist.get("BackendHost", "")).startswith("REPLACE") or not str(plist.get("AppToken", "")).startswith("REPLACE"):
            fail(f"{name} does not carry the blank placeholders; this is not a blank build.")

    # 3. Edit only the two Info.plist files.
    edited = dict(original)
    for name, bundle_id in ((APP_PLIST, app_id), (EXT_PLIST, ext_id)):
        plist, fmt = load_plist(original[name])
        plist["BackendHost"] = values["BACKEND_HOST"]
        plist["AppToken"] = values["APP_TOKEN"]
        plist["CFBundleIdentifier"] = bundle_id
        edited[name] = plistlib.dumps(plist, fmt=fmt, sort_keys=False)

    # 4. Zip it back: same entry order and names, same permissions, same compression.
    with zipfile.ZipFile(out_path, "w") as out:
        for info in entries:
            copy = zipfile.ZipInfo(info.filename, info.date_time)
            copy.external_attr = info.external_attr
            copy.create_system = info.create_system
            copy.compress_type = info.compress_type
            copy.comment = info.comment
            copy.extra = b""
            out.writestr(copy, b"" if info.is_dir() else edited[info.filename])

    # 5. Check the result.
    problems = []
    with zipfile.ZipFile(blank_path) as blank, zipfile.ZipFile(out_path) as done:
        if [i.filename for i in blank.infolist()] != [i.filename for i in done.infolist()]:
            problems.append("entry names/order changed")
        if [i.external_attr for i in blank.infolist()] != [i.external_attr for i in done.infolist()]:
            problems.append("file permissions changed")
        changed = [i.filename for i in done.infolist() if not i.is_dir() and done.read(i.filename) != original[i.filename]]
        if sorted(changed) != sorted([APP_PLIST, EXT_PLIST]):
            problems.append("files other than the two Info.plist files changed")
        hits = {key: [] for key in values}
        leftovers = []
        for info in done.infolist():
            if info.is_dir():
                continue
            data = done.read(info.filename)
            for key, value in values.items():
                if value.encode() in data:
                    hits[key].append(info.filename)
            if b"com.example.multitool" in data or b"REPLACE_WITH_" in data:
                leftovers.append(info.filename)
        for key, files in hits.items():
            expected = [APP_PLIST, EXT_PLIST]
            if sorted(files) != sorted(expected):
                problems.append(f"{key} found in unexpected places: {sorted(set(files) ^ set(expected))}")
        if leftovers:
            problems.append(f"blank placeholders still present in: {leftovers}")
        main, _ = load_plist(done.read(APP_PLIST))
        ext, _ = load_plist(done.read(EXT_PLIST))
        if main["CFBundleIdentifier"] != ref_app["CFBundleIdentifier"] or ext["CFBundleIdentifier"] != ref_ext["CFBundleIdentifier"]:
            problems.append("app id differs from the earlier working IPA")

    if problems:
        print("PROBLEMS:")
        for problem in problems:
            print(" - " + problem)
        sys.exit(1)
    print("OK")
    print(f" entries: {len(entries)} (same names, order and permissions as the blank IPA)")
    print(" changed files: main Info.plist and ShareExtension Info.plist only")
    print(" app id: same as the earlier working IPA (main app and extension = app id + .share)")
    print(" BackendHost / AppToken / app id: present in exactly those two files, nowhere else")
    print(" no blank placeholders left")


if __name__ == "__main__":
    main()
