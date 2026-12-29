#!/usr/bin/env python3
"""Show the name KeeWarden in the string catalogs.

The code keeps the text keys of KeeForge, so changes from there merge without
conflicts. Only the values the user sees change. Run it after every merge:

    python3 scripts/keewarden-names.py          write the catalogs
    python3 scripts/keewarden-names.py --check  only say whether something is missing
"""
import json
import pathlib
import re
import sys

OLD, NEW = "KeeForge", "KeeWarden"
# Files of the original project keep its name.
KEEP = {"KeeForge KDBX recovery tool", "Original Project: KeeForge"}
ROOT = pathlib.Path(__file__).resolve().parent.parent
CATALOGS = [
    "KeeForge/Resources/Localizable.xcstrings",
    "KeeForge/Resources/InfoPlist.xcstrings",
    "AutoFillExtension/Localizable.xcstrings",
    "AutoFillExtension/InfoPlist.xcstrings",
]


def dump(value, level=0):
    """The way Xcode writes a catalog."""
    pad = "  " * level
    if isinstance(value, dict):
        if not value:
            return "{\n\n" + pad + "}"
        rows = [f"{pad}  {json.dumps(k, ensure_ascii=False)} : {dump(v, level + 1)}" for k, v in value.items()]
        return "{\n" + ",\n".join(rows) + "\n" + pad + "}"
    if isinstance(value, list):
        if not value:
            return "[\n\n" + pad + "]"
        return "[\n" + ",\n".join(f"{pad}  {dump(v, level + 1)}" for v in value) + "\n" + pad + "]"
    return json.dumps(value, ensure_ascii=False)


def rename(value):
    if isinstance(value, dict):
        return {k: v.replace(OLD, NEW) if k == "value" and isinstance(v, str) else rename(v) for k, v in value.items()}
    return value


def english(key):
    """The key with the new name; several placeholders are numbered, as Xcode does."""
    text = key.replace(OLD, NEW)
    pattern = re.compile(r"%(?!%|\d+\$)(?=[a-z@])")
    if len(pattern.findall(text)) > 1:
        numbers = iter(range(1, 100))
        text = pattern.sub(lambda _: f"%{next(numbers)}$", text)
    return text


def convert(catalog):
    for key, entry in catalog["strings"].items():
        if key in KEEP:
            continue
        texts = rename(entry.get("localizations", {}))
        # Without an English value the key itself is shown.
        if OLD in key and "en" not in texts:
            texts["en"] = {"stringUnit": {"state": "translated", "value": english(key)}}
            texts = dict(sorted(texts.items()))
        if texts:
            entry["localizations"] = texts
    return catalog


def main():
    check = "--check" in sys.argv[1:]
    stale = []
    for name in CATALOGS:
        path = ROOT / name
        before = path.read_text(encoding="utf-8")
        after = dump(convert(json.loads(before)))
        if after != before:
            stale.append(name)
            if not check:
                path.write_text(after, encoding="utf-8")
    print("\n".join(stale) if stale else "Nothing to change")
    return 1 if check and stale else 0


if __name__ == "__main__":
    sys.exit(main())
