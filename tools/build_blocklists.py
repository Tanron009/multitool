#!/usr/bin/env python3
"""Turns EasyList's ad-server lists into the plain domain lists the Browser tool bundles.

EasyList (https://easylist.to) is dual-licensed GPLv3+ and CC BY-SA 3.0. Only the domain names are kept here.
Run:  python3 tools/build_blocklists.py   (needs internet; writes into ios/App/Browser/Blocklists)
"""
import re, sys, urllib.request, pathlib

BASE = "https://raw.githubusercontent.com/easylist/easylist/master/"
SOURCES = [
    "easylist/easylist_adservers.txt",
    "easylist/easylist_adservers_popup.txt",
    "easylist_adult/adult_adservers.txt",
    "easylist_adult/adult_adservers_popup.txt",
]
RULE = re.compile(r"^\|\|([a-z0-9][a-z0-9.\-]*)\^(?:\$([a-z0-9,\-~=_.|]+))?$")
OUT = pathlib.Path(__file__).resolve().parent.parent / "ios/App/Browser/Blocklists"

def fetch(path):
    with urllib.request.urlopen(BASE + path, timeout=60) as r:
        return r.read().decode("utf-8", "replace").splitlines()

def main():
    buckets = {"ads-all": set(), "ads-third": set(), "ads-document": set(), "ads-popup": set()}
    skipped = 0
    for src in SOURCES:
        for line in fetch(src):
            line = line.strip()
            if not line or line[0] in "![":
                continue
            m = RULE.match(line)
            if not m:
                skipped += 1
                continue
            domain, opts = m.group(1), m.group(2)
            options = set(opts.split(",")) if opts else set()
            if not options:
                buckets["ads-all"].add(domain)
            elif options == {"third-party"}:
                buckets["ads-third"].add(domain)
            elif "document" in options and options <= {"document", "popup"}:
                buckets["ads-document"].add(domain)
            elif options <= {"popup", "third-party"}:
                buckets["ads-popup"].add(domain)
            else:
                skipped += 1   # rules with other conditions (a single script type, excluded sites ...) are left out
    # A domain that is already blocked everywhere does not need a narrower rule.
    for name in ("ads-third", "ads-document", "ads-popup"):
        buckets[name] -= buckets["ads-all"]
    OUT.mkdir(parents=True, exist_ok=True)
    for name, domains in buckets.items():
        body = "# Ad-server domains from EasyList (GPLv3+ / CC BY-SA 3.0), see tools/build_blocklists.py\n" + "\n".join(sorted(domains)) + "\n"
        (OUT / f"{name}.txt").write_text(body)
        print(f"{name}: {len(domains)}")
    print(f"skipped {skipped} rules with other conditions")

if __name__ == "__main__":
    sys.exit(main())
