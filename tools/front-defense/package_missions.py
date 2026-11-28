"""Build DCS missions with the defensive director appended to their active Lua resource."""

import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
from zipfile import ZipFile


RESOURCE = "l10n/DEFAULT/mapResource"
BEGIN = b"-- BEGIN Foothold Front Defense (packaged module)"
END = b"-- END Foothold Front Defense (packaged module)"


def module_suffix(path):
    parts = [path / name for name in ("air.lua", "ground.lua", "core.lua")] if path.is_dir() else [path]
    chunks = []
    for part in parts:
        # A byte-order mark is legal only at the beginning of a Lua file.
        text = part.read_bytes().decode("utf-8-sig")
        chunk = text.encode("utf-8")
        if not chunk.strip() or BEGIN in chunk or END in chunk:
            raise ValueError(f"Empty module or reserved packaging marker in {part}")
        chunks.append(chunk)
    source = b"\n".join(chunks)
    # The existing DCS Lua 5.1 chunk is very close to the 200-active-local
    # ceiling. Give the modules their own function scope without adding a local
    # to the outer chunk. This still permits access to Foothold's local helpers.
    return b"\n\n" + BEGIN + b"\ndo (function()\n" + source + b"\nend)() end\n" + END + b"\n"


def read_hooks(path):
    if not path:
        return []
    hooks = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(hooks, list):
        raise ValueError("Expected a JSON list of hooks")
    for idx, hook in enumerate(hooks, 1):
        if (not isinstance(hook, dict) or not isinstance(hook.get("old"), str)
                or not hook["old"] or not isinstance(hook.get("new"), str)
                or type(hook.get("count")) is not int or hook["count"] < 1
                or "\r" in hook["old"] or "\r" in hook["new"]):
            raise ValueError(f"Hook {idx} must contain LF-only old/new strings and a positive count")
    return hooks


def apply_hooks(source, hooks):
    ensure_unpatched(source)
    if not hooks:
        return source
    newline = b"\r\n" if b"\r\n" in source else b"\n"
    for idx, hook in enumerate(hooks, 1):
        old = hook["old"].encode("utf-8").replace(b"\n", newline)
        new = hook["new"].encode("utf-8").replace(b"\n", newline)
        count = source.count(old)
        if count != hook["count"]:
            raise ValueError(f"Hook {idx}: expected {hook['count']} match(es), found {count}")
        source = source.replace(old, new)
    return source


def active_commander(archive):
    names = archive.namelist()
    if len(names) != len(set(names)):
        raise ValueError("Duplicate archive entry name")
    resources = re.findall(
        rb'\["([^"]+)"\]\s*=\s*"([^"/]*zoneCommander[^"/]*\.lua)"',
        archive.read(RESOURCE),
        re.IGNORECASE,
    )
    mission = archive.read("mission")
    active = []
    for key, filename in resources:
        # DCS serializes the actual invocation inside a quoted Lua string.
        lookup = b'a_do_script_file(getValueResourceByKey(\\"' + key + b'\\"))'
        if lookup in mission:
            entry = "l10n/DEFAULT/" + filename.decode("utf-8")
            if entry not in names:
                raise ValueError(f"Active resource missing from archive: {entry}")
            active.append(entry)
    if len(set(active)) != 1:
        raise ValueError(f"Expected exactly one active zone commander, found {active}")
    return active[0]


def ensure_unpatched(source):
    if BEGIN in source or END in source:
        raise ValueError("Already patched. Select the original campaign files as input.")


def verify_archive(original_path, built_path, target, suffix, hooks):
    with ZipFile(original_path) as original, ZipFile(built_path) as built:
        if built.namelist() != original.namelist() or built.comment != original.comment:
            raise ValueError("Output archive inventory or comment changed")
        if active_commander(built) != target:
            raise ValueError("The output mission points to a different commander")
        # Reading complete entries also checks ZIP CRCs. Compare the actual data
        # to the original, independently of the CRCs recorded by the writer.
        for entry in original.infolist():
            if entry.filename == target:
                if built.read(target) != apply_hooks(original.read(target), hooks) + suffix:
                    raise ValueError(f"Patched entry failed exact comparison: {target}")
                continue
            with original.open(entry) as first, built.open(entry.filename) as second:
                while True:
                    block = first.read(1024 * 1024)
                    if block != second.read(1024 * 1024):
                        raise ValueError(f"Changed archive member: {entry.filename}")
                    if not block:
                        break


def temp_output(output):
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=output.parent, suffix=".tmp", delete=False) as temp:
        return Path(temp.name)


def build_mission(original_path, output, suffix, hooks):
    if output.resolve() == original_path.resolve():
        raise ValueError("Input and output must differ")
    temp = temp_output(output)
    try:
        with ZipFile(original_path) as original, ZipFile(temp, "w") as built:
            target = active_commander(original)
            hooked_lua = apply_hooks(original.read(target), hooks)
            built.comment = original.comment
            for entry in original.infolist():
                info = copy.copy(entry)
                with built.open(info, "w") as writer:
                    if entry.filename == target:
                        writer.write(hooked_lua)
                        writer.write(suffix)
                    else:
                        with original.open(entry) as reader:
                            shutil.copyfileobj(reader, writer, 1024 * 1024)
        verify_archive(original_path, temp, target, suffix, hooks)
        os.replace(temp, output)
        print(f"{output.name}: verified {target}")
    finally:
        temp.unlink(missing_ok=True)


def build_common(source, output, suffix, hooks):
    if source.resolve() == output.resolve():
        raise ValueError("Input and output common script must differ")
    data = apply_hooks(source.read_bytes(), hooks)
    temp = temp_output(output)
    try:
        temp.write_bytes(data + suffix)
        if temp.read_bytes() != data + suffix:
            raise ValueError(f"Common script did not verify: {output}")
        os.replace(temp, output)
    finally:
        temp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", required=True, type=Path, help="Directory of original .miz files")
    parser.add_argument("--output-dir", required=True, type=Path, help="Separate directory for built .miz files")
    parser.add_argument("--defense", required=True, type=Path,
                        help="Standalone defense Lua module or directory with air.lua, ground.lua and core.lua")
    parser.add_argument("--hooks", type=Path, help="Optional JSON list of exact-match Lua code substitutions")
    parser.add_argument("--common-script", type=Path, help="Optional standalone upstream zoneCommanderv2.lua")
    parser.add_argument("--output-common", type=Path, help="Path for the updated standalone common script")
    args = parser.parse_args()
    if bool(args.common_script) != bool(args.output_common):
        parser.error("--common-script and --output-common must be supplied together")
    if args.source_dir.resolve() == args.output_dir.resolve():
        parser.error("Use different input and output directories")
    missions = sorted(args.source_dir.glob("*.miz"))
    if not missions:
        parser.error("No .miz files found in the source directory")
    suffix = module_suffix(args.defense)
    hooks = read_hooks(args.hooks)
    # Validate every source before publishing any mission. A newer map may
    # embed a different commander even if all the other maps still match.
    for mission in missions:
        with ZipFile(mission) as original:
            apply_hooks(original.read(active_commander(original)), hooks)
    if args.common_script:
        if args.common_script.resolve() == args.output_common.resolve():
            parser.error("Input and output common script must differ")
        apply_hooks(args.common_script.read_bytes(), hooks)
    for mission in missions:
        build_mission(mission, args.output_dir / mission.name, suffix, hooks)
    if args.common_script:
        build_common(args.common_script, args.output_common, suffix, hooks)
    print(f"{len(missions)} missions verified. Module suffix SHA-256: {hashlib.sha256(suffix).hexdigest()}")


if __name__ == "__main__":
    main()
