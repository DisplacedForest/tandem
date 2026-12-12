#!/usr/bin/env python3
import argparse
import importlib.util
import os
import re
import sys

ROOTS = [
    "apps/vera-mac/Sources/Vera",
]
CALL = re.compile(r"(?<![A-Za-z0-9_])system(?:Name|Image)\s*:")
OPENING = re.compile(r"\\#*\(")


def load_tokenizer():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "name-ratchet.py")
    spec = importlib.util.spec_from_file_location("name_ratchet", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.Tokenizer


Tokenizer = load_tokenizer()


def interpolated(tokenizer, text, start, end):
    found = []
    pounds = 0
    while start + pounds < end and text[start + pounds] == "#":
        pounds += 1
    at = start
    while True:
        opening = OPENING.search(text, at, end)
        if not opening:
            return found
        slashes = 0
        while opening.start() - slashes - 1 >= start and text[opening.start() - slashes - 1] == "\\":
            slashes += 1
        if opening.end() - opening.start() - 2 != pounds or (pounds == 0 and slashes % 2 == 1):
            at = opening.end()
            continue
        depth = 1
        cursor = opening.end()
        while cursor < end and depth:
            nested = tokenizer.skip(cursor)
            if nested is not None and nested > cursor:
                if text[cursor] in "\"#":
                    found.extend(interpolated(tokenizer, text, cursor, min(nested, end)))
                cursor = nested
                continue
            match = CALL.match(text, cursor)
            if match:
                found.append(text.count("\n", 0, cursor) + 1)
                cursor = match.end()
                continue
            if text[cursor] == "(":
                depth += 1
            elif text[cursor] == ")":
                depth -= 1
            cursor += 1
        at = cursor


def call_lines(text):
    tokenizer = Tokenizer(text)
    lines = []
    i = 0
    while i < len(text):
        end = tokenizer.skip(i)
        if end is not None:
            if text[i] in "\"#":
                lines.extend(interpolated(Tokenizer(text), text, i, end))
            i = end
            continue
        match = CALL.match(text, i)
        if match:
            lines.append(text.count("\n", 0, i) + 1)
            i = match.end()
        else:
            i += 1
    return sorted(lines)


def scan(root):
    found = {}
    for source_root in ROOTS:
        base = os.path.join(root, source_root)
        for folder, _, names in os.walk(base):
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(folder, name)
                relative = os.path.relpath(path, root).replace(os.sep, "/")
                with open(path, encoding="utf-8", errors="replace") as handle:
                    text = handle.read()
                lines = call_lines(text)
                if lines:
                    found[relative] = lines
    return found


def read_baseline(path):
    counts = {}
    if not os.path.exists(path):
        return counts
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            count, _, relative = line.partition(" ")
            counts[relative] = int(count)
    return counts


def write_baseline(path, found):
    lines = ["%d %s\n" % (len(found[key]), key) for key in sorted(found)]
    with open(path, "w", encoding="utf-8") as handle:
        handle.writelines(lines)


def report(key, found, baseline):
    numbers = ", ".join(str(n) for n in found[key])
    print("%s: %d system symbol call sites, baseline allows %d (lines %s)" % (key, len(found[key]), baseline.get(key, 0), numbers))


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(
        description="Counts systemName: and systemImage: call sites in code (not in string literals or comments) per Swift file "
        "and compares them with a baseline."
    )
    parser.add_argument("--root", default=os.path.dirname(here))
    parser.add_argument("--baseline")
    parser.add_argument("--update", action="store_true")
    args = parser.parse_args()
    root = os.path.abspath(args.root)
    baseline_path = args.baseline or os.path.join(root, "scripts", "symbol-ratchet-baseline.txt")
    found = scan(root)
    if not args.update and not os.path.exists(baseline_path):
        print("symbol-ratchet: the baseline file is missing: %s" % baseline_path)
        return 1
    baseline = read_baseline(baseline_path)

    raised = [key for key in sorted(found) if len(found[key]) > baseline.get(key, 0)]
    lowered = [key for key in sorted(set(found) | set(baseline)) if len(found.get(key, [])) < baseline.get(key, 0)]

    if args.update:
        if raised and os.path.exists(baseline_path):
            for key in raised:
                report(key, found, baseline)
            print("symbol-ratchet: refusing to raise the baseline. Use the shared icon view instead of a system symbol.")
            return 1
        write_baseline(baseline_path, found)
        print("symbol-ratchet: baseline updated")
        return 0

    if raised:
        for key in raised:
            report(key, found, baseline)
        print("symbol-ratchet: app icons come from the shared icon view, not a system symbol.")
        return 1
    if lowered:
        for key in lowered:
            print("%s: %d system symbol call sites, baseline has %d" % (key, len(found.get(key, [])), baseline[key]))
        print("symbol-ratchet: the count went down. Run scripts/symbol-ratchet.py --update so the baseline drops in the same change.")
    print("symbol-ratchet: ok (%d call sites in %d files)" % (sum(len(v) for v in found.values()), len(found)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
