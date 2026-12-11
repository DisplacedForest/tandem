#!/usr/bin/env python3
import argparse
import importlib.util
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location("name_ratchet", os.path.join(HERE, "name-ratchet.py"))
name_ratchet = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(name_ratchet)

INTERPOLATION = name_ratchet.INTERPOLATION
SOURCE = "apps/vera-mac/Sources/Vera"
FILES = (
    "Store.swift",
    "NativeConversationTurnStore.swift",
    "NativeOutputCheck.swift",
    "NativeChatTools.swift",
    "NativeCompanionPromise.swift",
    "NativeCompanionClaim.swift",
    "NativeReplyMatch.swift",
    "TranscriptMarker.swift",
    "StorePreferences.swift",
    "NativeTaskDelivery.swift",
    "NativeCompanionWorker.swift",
    "NativeDSHWorker.swift",
    "StoreScheduling.swift",
    "StoreCompanionIntroduction.swift",
    "Models.swift",
    "NativeTaskTranscript.swift",
    "CompanionPanel.swift",
    "ContentView.swift",
    "SavedWording.swift",
    "CompanionTalkHold.swift",
    "NativeRequestAuthorization.swift",
)
EDGE = r"A-Za-z0-9_'\u2019"
FIRST_PERSON = re.compile(
    r"(?<![" + EDGE + r"])(?:I|(?i:i['\u2019](?:m|ll|d|ve)|me|my))(?![" + EDGE + r"])"
)
WINDOW = 160


def flatten(body):
    return body.replace(INTERPOLATION, "...").replace("\r", "\\r").replace("\n", "\\n").replace("\t", "\\t")


def excerpt(body):
    text = flatten(body)
    if len(text) <= WINDOW:
        return text
    match = FIRST_PERSON.search(text)
    start = max(0, (match.start() if match else 0) - WINDOW // 2)
    end = min(len(text), start + WINDOW)
    start = max(0, end - WINDOW)
    return ("..." if start > 0 else "") + text[start:end] + ("..." if end < len(text) else "")


def first_person(body):
    return FIRST_PERSON.search(body.replace(INTERPOLATION, " ")) is not None


def scan(root):
    found = {}
    for name in FILES:
        path = os.path.join(root, SOURCE, name)
        if not os.path.isfile(path):
            continue
        relative = "/".join((SOURCE, name))
        with open(path, encoding="utf-8", errors="replace") as handle:
            text = handle.read()
        hits = [(number, body) for number, body in sorted(name_ratchet.string_literals(text)) if first_person(body)]
        if hits:
            found[relative] = hits
    return found


def missing(root):
    return [name for name in FILES if not os.path.isfile(os.path.join(root, SOURCE, name))]


def report(key, hits, allowed):
    print("%s: %d string literals speak in the first person, baseline allows %d" % (key, len(hits), allowed))
    for number, body in hits:
        print("  %s:%d: \"%s\"" % (key, number, excerpt(body)))


def main():
    parser = argparse.ArgumentParser(
        description="Counts Swift string literals in the reply path that use I, I'm, I'll, I'd, I've, me or my as a whole word "
        "and compares them with a baseline, so the count can only go down."
    )
    parser.add_argument("--root", default=os.path.dirname(HERE))
    parser.add_argument("--baseline")
    parser.add_argument("--update", action="store_true")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    root = os.path.abspath(args.root)
    baseline_path = args.baseline or os.path.join(root, "scripts", "voice-ratchet-baseline.txt")
    found = scan(root)

    if args.list:
        for key in sorted(found):
            for number, body in found[key]:
                print("%s:%d: \"%s\"" % (key, number, excerpt(body)))
        return 0

    absent = missing(root)
    if absent and not args.update:
        for name in absent:
            print("%s/%s is in the reply path list but does not exist" % (SOURCE, name))
        print("voice-ratchet: update FILES in scripts/voice-ratchet.py when a reply path file moves or is renamed.")
        return 1

    baseline = name_ratchet.read_baseline(baseline_path)
    raised = [key for key in sorted(found) if len(found[key]) > baseline.get(key, 0)]
    lowered = [key for key in sorted(set(found) | set(baseline)) if len(found.get(key, [])) < baseline.get(key, 0)]

    if args.update:
        if raised and os.path.exists(baseline_path):
            for key in raised:
                report(key, found[key], baseline.get(key, 0))
            print("voice-ratchet: refusing to raise the baseline.")
            return 1
        name_ratchet.write_baseline(baseline_path, found)
        print("voice-ratchet: baseline updated")
        return 0

    if raised:
        for key in raised:
            report(key, found[key], baseline.get(key, 0))
        print("voice-ratchet: the app must not write new text in the assistant's voice. Write an impersonal status instead.")
        return 1
    if lowered:
        for key in lowered:
            print("%s: %d string literals speak in the first person, baseline has %d" % (key, len(found.get(key, [])), baseline[key]))
        print("voice-ratchet: the count went down. Run scripts/voice-ratchet.py --update so the baseline drops in the same change.")
        return 1
    print("voice-ratchet: ok (%d literals in %d files)" % (sum(len(v) for v in found.values()), len(found)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
