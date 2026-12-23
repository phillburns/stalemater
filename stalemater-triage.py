#!/usr/bin/env python3
"""StaleMater triage: sort a Chromium browser's saved logins into piles.

Reads ONLY metadata columns from the browser's Login Data database
(origin_url, username_value, date_created, date_last_used,
date_password_modified, times_used, blacklisted_by_user).

It NEVER selects password_value. No password is read, decrypted or
printed at any point. That is the core safety promise of this tool.

Outputs (into --out-dir):
  stalemater-triage.csv        every login, with its pile
  stalemater-archive-list.csv  Site, Username for Dead + No use recorded
  stalemater-keep-list.csv     Site, Username for Alive + Recent +
                               Probably an app + Stale

Usage:
  python stalemater-triage.py --profile-dir "C:\\Users\\you\\AppData\\Local\\Google\\Chrome\\User Data\\Default"
  python stalemater-triage.py --chrome-db "D:\\path\\Login Data For Account"
"""

import argparse
import csv
import os
import shutil
import sqlite3
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from urllib.parse import urlparse

# The only columns this tool will ever read. password_value is not here.
COLUMNS = (
    "origin_url, username_value, date_created, date_last_used, "
    "date_password_modified, times_used, blacklisted_by_user"
)

WEBKIT_EPOCH_OFFSET = 11644473600  # seconds between 1601-01-01 and 1970-01-01

PILE_ORDER = [
    "Alive",
    "Recent",
    "Probably an app",
    "Stale",
    "Dead",
    "No use recorded",
    "Never-save",
]
ARCHIVE_PILES = {"Dead", "No use recorded"}
KEEP_PILES = {"Alive", "Recent", "Probably an app", "Stale"}


def webkit_to_date(value):
    """Convert a Chrome WebKit timestamp (microseconds since 1601) to a date.

    Returns None for 0/NULL, which Chrome uses for 'never'.
    """
    if not value:
        return None
    try:
        unix_seconds = value / 1000000 - WEBKIT_EPOCH_OFFSET
        return datetime.fromtimestamp(unix_seconds, tz=timezone.utc).date()
    except (OverflowError, OSError, ValueError):
        return None


def site_key(origin_url):
    """Host from a URL, lowercased, with a leading www. stripped."""
    if not origin_url:
        return ""
    host = urlparse(origin_url).hostname
    if not host:
        # Some entries (for example app logins) have no parseable host.
        host = origin_url.split("/")[0].split(":")[0]
    host = host.strip().lower()
    if host.startswith("www."):
        host = host[4:]
    return host


def read_logins(db_path):
    """Read the metadata rows from one Login Data file.

    The file is copied to a temp file first because the live database is
    locked while the browser is running. The copy is always deleted.
    """
    fd, tmp_path = tempfile.mkstemp(prefix="stalemater-", suffix=".db")
    os.close(fd)
    try:
        shutil.copyfile(db_path, tmp_path)
        conn = sqlite3.connect("file:%s?mode=ro" % tmp_path, uri=True)
        try:
            rows = conn.execute("SELECT %s FROM logins" % COLUMNS).fetchall()
        finally:
            conn.close()
        return rows
    finally:
        try:
            os.remove(tmp_path)
        except OSError:
            pass


def classify(row, today):
    """Return (pile, last_used_date, password_changed_date)."""
    (_url, _user, created_raw, last_used_raw, pw_changed_raw,
     _times, blacklisted) = row
    created = webkit_to_date(created_raw)
    last_used = webkit_to_date(last_used_raw)
    pw_changed = webkit_to_date(pw_changed_raw)

    if blacklisted:
        return "Never-save", last_used, pw_changed

    if last_used is not None:
        age = (today - last_used).days
        if age <= 90:
            return "Alive", last_used, pw_changed
        if age <= 365:
            return "Recent", last_used, pw_changed
    else:
        age = None

    # Probably an app: not used in Chrome for over a year (or never), but
    # the password changed recently and after the login was first saved.
    # That pattern usually means the login lives on in a phone app or
    # another browser, not that it is dead.
    if (last_used is None or age > 365) and pw_changed is not None:
        pw_age = (today - pw_changed).days
        if pw_age <= 365 and created is not None and pw_changed > created:
            return "Probably an app", last_used, pw_changed

    if last_used is None:
        return "No use recorded", last_used, pw_changed
    if age <= 730:
        return "Stale", last_used, pw_changed
    return "Dead", last_used, pw_changed


def fmt(d):
    return d.isoformat() if d else ""


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="StaleMater triage: sort Chromium logins into piles "
                    "using metadata only. Never reads password values.")
    parser.add_argument("--profile-dir",
                        help="Chromium profile folder containing "
                             "'Login Data' and/or 'Login Data For Account'")
    parser.add_argument("--chrome-db",
                        help="Path to a single Login Data file to read")
    parser.add_argument("--out-dir", default=".",
                        help="Where to write the CSVs (default: current folder)")
    args = parser.parse_args(argv)

    db_paths = []
    if args.chrome_db:
        db_paths = [args.chrome_db]
    elif args.profile_dir:
        for name in ("Login Data", "Login Data For Account"):
            candidate = os.path.join(args.profile_dir, name)
            if os.path.isfile(candidate):
                db_paths.append(candidate)
        if not db_paths:
            print("No 'Login Data' or 'Login Data For Account' file found in: %s"
                  % args.profile_dir, file=sys.stderr)
            return 1
    else:
        parser.error("give either --profile-dir or --chrome-db")

    for path in db_paths:
        if not os.path.isfile(path):
            print("File not found: %s" % path, file=sys.stderr)
            return 1

    # Merge rows from every database found, deduped on (site, username).
    # When a login appears in both stores, keep the row with the most
    # recent last-used date, as that is the most informative.
    merged = {}
    for path in db_paths:
        try:
            rows = read_logins(path)
        except sqlite3.Error as exc:
            print("Could not read %s: %s" % (path, exc), file=sys.stderr)
            return 1
        for row in rows:
            site = site_key(row[0])
            user = (row[1] or "").strip()
            if not site:
                continue
            key = (site, user.lower())
            existing = merged.get(key)
            if existing is None:
                merged[key] = row
            else:
                new_used = webkit_to_date(row[3])
                old_used = webkit_to_date(existing[3])
                if new_used is not None and (old_used is None or new_used > old_used):
                    merged[key] = row

    today = datetime.now(timezone.utc).date()

    records = []
    for (site, _user_key), row in merged.items():
        pile, last_used, pw_changed = classify(row, today)
        records.append({
            "Site": site,
            "Username": (row[1] or "").strip(),
            "Pile": pile,
            "LastUsed": fmt(last_used),
            "PasswordChanged": fmt(pw_changed),
            "TimesUsed": row[5] if row[5] is not None else "",
        })
    records.sort(key=lambda r: (PILE_ORDER.index(r["Pile"]), r["Site"], r["Username"]))

    os.makedirs(args.out_dir, exist_ok=True)

    triage_path = os.path.join(args.out_dir, "stalemater-triage.csv")
    with open(triage_path, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(
            f, fieldnames=["Site", "Username", "Pile", "LastUsed",
                           "PasswordChanged", "TimesUsed"])
        writer.writeheader()
        writer.writerows(records)

    def write_list(filename, piles):
        path = os.path.join(args.out_dir, filename)
        rows = [r for r in records if r["Pile"] in piles]
        rows.sort(key=lambda r: (r["Site"], r["Username"]))
        with open(path, "w", newline="", encoding="utf-8") as f:
            writer = csv.writer(f)
            writer.writerow(["Site", "Username"])
            for r in rows:
                writer.writerow([r["Site"], r["Username"]])
        return len(rows)

    archive_count = write_list("stalemater-archive-list.csv", ARCHIVE_PILES)
    keep_count = write_list("stalemater-keep-list.csv", KEEP_PILES)

    counts = {pile: 0 for pile in PILE_ORDER}
    for r in records:
        counts[r["Pile"]] += 1

    print("StaleMater triage: %d logins read" % len(records))
    for pile in PILE_ORDER:
        print("  %-16s %d" % (pile, counts[pile]))
    print("")
    print("Wrote %s" % triage_path)
    print("Wrote %s (%d logins)"
          % (os.path.join(args.out_dir, "stalemater-archive-list.csv"), archive_count))
    print("Wrote %s (%d logins)"
          % (os.path.join(args.out_dir, "stalemater-keep-list.csv"), keep_count))
    print("")
    print("Next: review stalemater-triage.csv, then run stalemater-archive.ps1")
    print("(dry run first) to archive the Dead and No use recorded piles.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
