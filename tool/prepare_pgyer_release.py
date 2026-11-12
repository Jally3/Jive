#!/usr/bin/env python3
"""Prepare one APK and its static update manifest, without publishing either."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from urllib.parse import urlsplit


def prepare(args):
    apk = args.apk.resolve(strict=True)
    api_key = None
    if args.api_key_env:
        api_key = os.environ.get(args.api_key_env, "")
        if not api_key or len(api_key) > 256 or re.search(r"[\x00-\x20\x7f]", api_key):
            raise ValueError("API key environment variable is missing or invalid")
    if not re.fullmatch(r"[a-fA-F0-9]{32}", args.build_key):
        raise ValueError("build-key must identify one fixed Pgyer build")
    if not re.fullmatch(r"\d+(?:\.\d+)*(?:-[0-9A-Za-z.-]+)?", args.version):
        raise ValueError("version must be a version name without a build suffix")
    url = urlsplit(args.apk_url)
    name = f"jive-{args.version}.apk"
    if (url.scheme != "https" or not url.hostname or url.username or url.password
            or url.query or url.fragment or not url.path.endswith("/" + name)
            or "/api/updates/" in url.path):
        raise ValueError("apk-url must be a permanent HTTPS URL ending in /" + name)
    if args.output.exists():
        raise ValueError("output already exists; use a new directory")
    size = apk.stat().st_size
    if not 0 < size <= 512 * 1024 * 1024:
        raise ValueError("APK size must be within 512 MiB")
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
               or Path.home() / "Library/Android/sdk")
    candidates = sorted((sdk / "build-tools").glob("*/aapt"), reverse=True)
    aapt = args.aapt or (str(candidates[0]) if candidates else "aapt")
    badging = subprocess.check_output([aapt, "dump", "badging", str(apk)], text=True)
    package = re.search(r"^package: name='([^']+)'.*?versionName='([^']+)'", badging, re.M)
    if not package or package.groups() != ("com.jive.app.jive", args.version):
        raise ValueError("APK package/version does not match com.jive.app.jive / " + args.version)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=".jive-update-", dir=args.output.parent))
    try:
        final_apk = staging / name
        shutil.copyfile(apk, final_apk)
        with final_apk.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        manifest = {
            "schemaVersion": 1, "platform": "android",
            "latestVersionName": args.version, "downloadMode": "pgyerPage",
            "downloadPageUrl": f"https://www.pgyer.com/{args.build_key}",
            "apkUrl": args.apk_url, "apkSizeBytes": final_apk.stat().st_size,
            "apkSha256": digest, "updatePromptEnabled": args.enable_prompt,
            "releaseNotes": args.note,
        }
        if api_key:
            manifest["_api_key"] = api_key
        manifest_file = staging / "version.json"
        manifest_file.write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        manifest_hash = hashlib.sha256(manifest_file.read_bytes()).hexdigest()
        (staging / "SHA256SUMS").write_text(
            f"{digest}  {name}\n{manifest_hash}  version.json\n", encoding="utf-8")
        staging.rename(args.output)
    finally:
        if staging.exists():
            shutil.rmtree(staging)
    print(f"Prepared {args.output} ({manifest['apkSizeBytes']} bytes, sha256={digest})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", required=True, type=Path, help="exact APK uploaded to Pgyer")
    parser.add_argument("--version", required=True)
    parser.add_argument("--build-key", required=True)
    parser.add_argument("--apk-url", required=True, help="permanent legacy-client APK URL")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--aapt", help="Android SDK aapt executable")
    parser.add_argument("--api-key-env", help="read the account API key from this environment variable into the public manifest")
    parser.add_argument("--note", action="append", default=[])
    parser.add_argument("--enable-prompt", action="store_true", help="enable after release verification")
    args = parser.parse_args()
    try:
        prepare(args)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Cannot prepare update: {error}\n")


if __name__ == "__main__":
    main()
