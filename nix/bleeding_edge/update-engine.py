#!/usr/bin/env python3
import argparse
import base64
import json
import os
import pathlib
import re
import stat
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
PIN_FILE = ROOT / "nix/bleeding_edge/source-hashes.json"
TABLES = {
    "x64": ROOT / "packages/ardiacore/prebuilt-engines-linux.tsv",
    "arm64": ROOT / "packages/ardiacore/prebuilt-engines-linux-arm64.tsv",
}
KEY_PATTERN = re.compile(r"^[0-9a-f]{40}$")
TAG_PATTERN = re.compile(r"^[A-Za-z0-9._-]+$")
SHA256_PATTERN = re.compile(r"^[0-9a-f]{64}$")
ENGINE_KEY_EXCLUSION = ":(exclude,glob)engine/engine-key.*"
MAX_HISTORY_COMMITS = 200
PREVIOUS_ENGINE_KEYS = 5


class UpdateError(Exception):
    pass


def read_table_row(path, key):
    matches = []
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError as error:
        raise UpdateError(f"could not read {path}: {error}") from error

    for line_number, line in enumerate(lines, 1):
        if not line or line.startswith("#"):
            continue
        fields = line.split("\t")
        if fields[0] != key:
            continue
        if len(fields) not in (3, 4):
            raise UpdateError(
                f"{path}:{line_number}: expected 3 or 4 tab-separated fields"
            )
        selected_key, tag, digest, *built = fields
        archive_key = built[0] if built else selected_key
        if not KEY_PATTERN.fullmatch(selected_key) or not KEY_PATTERN.fullmatch(
            archive_key
        ):
            raise UpdateError(f"{path}:{line_number}: invalid engine key")
        if not TAG_PATTERN.fullmatch(tag):
            raise UpdateError(
                f"{path}:{line_number}: invalid engine release tag")
        if tag.startswith("engine-") and tag != f"engine-{archive_key[:12]}":
            raise UpdateError(
                f"{path}:{line_number}: release tag does not match the archive key"
            )
        if not SHA256_PATTERN.fullmatch(digest):
            raise UpdateError(f"{path}:{line_number}: invalid engine SHA-256")
        matches.append(
            {
                "key": selected_key,
                "archiveKey": archive_key,
                "releaseTag": tag,
                "sha256": "sha256-"
                + base64.b64encode(bytes.fromhex(digest)).decode("ascii"),
            }
        )

    if not matches:
        return None
    if len(matches) != 1:
        raise UpdateError(f"{path}: multiple matching rows for engine key {key}")
    return matches[0]


def checkout_engine_key():
    key_script = ROOT / "engine/engine-key.sh"
    paths = subprocess.run(
        [str(key_script), "--platform", "linux", "--paths"],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.splitlines()
    if not paths:
        raise UpdateError(
            "engine/engine-key.sh returned no Linux engine input paths")
    status = subprocess.run(
        ["git", "-C", str(ROOT), "status", "--porcelain", "--", *paths],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()
    if status:
        raise UpdateError(
            "Linux engine inputs have uncommitted changes; commit or discard them before updating the engine pin"
        )
    return subprocess.run(
        [str(key_script), "--platform", "linux", "HEAD"],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def engine_key_candidates(current_key):
    key_script = ROOT / "engine/engine-key.sh"
    key_paths = subprocess.run(
        [str(key_script), "--platform", "linux", "--paths"],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.splitlines()
    history_paths = [path for path in key_paths if path != ENGINE_KEY_EXCLUSION]
    if not history_paths:
        raise UpdateError("engine/engine-key.sh returned no Linux engine history paths")

    head = subprocess.run(
        ["git", "-C", str(ROOT), "rev-parse", "HEAD"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()
    commits = subprocess.run(
        [
            "git",
            "-C",
            str(ROOT),
            "rev-list",
            f"--max-count={MAX_HISTORY_COMMITS}",
            "HEAD",
            "--",
            *history_paths,
        ],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.splitlines()

    candidates = [current_key]
    seen = {current_key}
    for commit in commits:
        if commit == head:
            continue
        candidate = subprocess.run(
            [str(key_script), "--platform", "linux", commit],
            cwd=ROOT,
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
        if candidate not in seen:
            seen.add(candidate)
            candidates.append(candidate)
            if len(candidates) == PREVIOUS_ENGINE_KEYS + 1:
                break

    shallow = subprocess.run(
        ["git", "-C", str(ROOT), "rev-parse", "--is-shallow-repository"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip() == "true"
    if shallow and len(candidates) < PREVIOUS_ENGINE_KEYS + 1:
        raise UpdateError(
            "the checkout is shallow and contains fewer than five previous Linux engine keys; "
            "fetch more history before updating the engine pin"
        )
    if len(commits) == MAX_HISTORY_COMMITS and len(candidates) < PREVIOUS_ENGINE_KEYS + 1:
        raise UpdateError(
            f"engine-key history search reached its {MAX_HISTORY_COMMITS}-commit limit "
            "before finding five previous distinct keys"
        )
    return candidates


def read_pins():
    try:
        return json.loads(PIN_FILE.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise UpdateError(f"could not read {PIN_FILE}: {error}") from error


def write_pins(pins):
    encoded = json.dumps(pins, indent=2) + "\n"
    fd, temporary_path = tempfile.mkstemp(
        prefix=".source-hashes.", dir=PIN_FILE.parent)
    try:
        mode = stat.S_IMODE(PIN_FILE.stat().st_mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(encoded)
        os.chmod(temporary_path, mode)
        os.replace(temporary_path, PIN_FILE)
    except BaseException:
        try:
            os.unlink(temporary_path)
        except FileNotFoundError:
            pass
        raise


def rows_for_key(key):
    rows = {cpu: read_table_row(path, key) for cpu, path in TABLES.items()}
    if any(row is None for row in rows.values()):
        return None
    first = rows["x64"]
    for cpu, row in rows.items():
        if (row["key"], row["archiveKey"], row["releaseTag"]) != (
            first["key"],
            first["archiveKey"],
            first["releaseTag"],
        ):
            raise UpdateError(
                f"{cpu} engine table row points to a different engine release"
            )
    return rows


def updated_pins(pins, key, candidates):
    if not KEY_PATTERN.fullmatch(key):
        raise UpdateError(f"invalid Linux engine key: {key!r}")
    selected_key = None
    rows = None
    for candidate in candidates:
        rows = rows_for_key(candidate)
        if rows is not None:
            selected_key = candidate
            break
    if selected_key is None:
        searched = ", ".join(candidate[:12] for candidate in candidates)
        raise UpdateError(
            "no published x64 and arm64 engine rows for the current Linux engine key "
            f"or its previous five keys ({searched}); wait for Engine CI to publish "
            "a matching engine and merge its engine-tables PR"
        )
    first = rows["x64"]
    engine = pins.get("engine")
    if not isinstance(engine, dict):
        raise UpdateError("source-hashes.json has no engine object")
    engine.pop("key", None)
    engine.update(
        {
            "upstreamKey": key,
            "archiveKey": first["archiveKey"],
            "releaseTag": first["releaseTag"],
            "sha256": {cpu: row["sha256"] for cpu, row in rows.items()},
        }
    )
    return selected_key


def main():
    parser = argparse.ArgumentParser(
        description="Update the Nix Linux engine pins from the checked-in engine tables."
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="fail if source-hashes.json needs an update without writing it",
    )
    args = parser.parse_args()
    try:
        key = checkout_engine_key()
        candidates = engine_key_candidates(key)
        pins = read_pins()
        original = json.dumps(pins, indent=2) + "\n"
        selected_key = updated_pins(pins, key, candidates)
        if selected_key != key:
            print(
                f"Warning: no published engine for {key[:12]}; "
                f"using the latest available engine from {selected_key[:12]}"
            )
        encoded = json.dumps(pins, indent=2) + "\n"
        if original == encoded:
            print(
                f"Nix engine pins already match {key[:12]} "
                f"using engine archive {pins['engine']['archiveKey'][:12]}"
            )
            return 0
        if args.check:
            print(
                f"Nix engine pins need updating for {key[:12]} "
                f"using engine archive {pins['engine']['archiveKey'][:12]}",
                file=sys.stderr,
            )
            return 1
        write_pins(pins)
        print(
            f"Updated nix/bleeding_edge/source-hashes.json for Linux engine "
            f"{key[:12]} using archive {pins['engine']['archiveKey'][:12]}"
        )
        return 0
    except (OSError, subprocess.CalledProcessError, UpdateError) as error:
        message = (
            error.stderr.strip()
            if isinstance(error, subprocess.CalledProcessError) and error.stderr
            else str(error)
        )
        print(f"update-engine.py: {message}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
