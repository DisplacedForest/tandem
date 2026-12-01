#!/usr/bin/env python3
import argparse
import importlib.util
import json
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location("name_ratchet", os.path.join(HERE, "name-ratchet.py"))
name_ratchet = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(name_ratchet)

ROOTS = name_ratchet.ROOTS
INTERPOLATION = name_ratchet.INTERPOLATION
WORDS = ("task", "tasks", "background", "backgrounds", "worker", "workers", "agent", "agents", "engine", "engines")
WORD = re.compile(r"(?<![A-Za-z0-9_])(?:" + "|".join(WORDS) + r")(?![A-Za-z0-9_])", re.IGNORECASE)
WINDOW = 160
PHRASE_ROOT = "apps/vera-mac/Sources"
PHRASE_DOCS = ["README.md", "docs"]
PHRASES = ("leave it to me", "leave to you", "leave it to you", "do it without asking")
PHRASE = re.compile(r"(?<![A-Za-z0-9_])(?:" + "|".join(re.escape(phrase) for phrase in PHRASES) + r")(?![A-Za-z0-9_])", re.IGNORECASE)
EMPHASIS = re.compile(r"[*_`]")
PHRASE_ALLOWED = {
    ("apps/vera-mac/Sources/Vera/NativeCompanionRuleAskSelftest.swift", "Set file edits to leave it to me, then carry on."),
    ("apps/vera-mac/Sources/Vera/NativeCompanionRuleAskSelftest.swift", "leave it to me, then carry on"),
    ("apps/vera-mac/Sources/Vera/NativeCompanionProfileTools.swift", ", which means do it without asking"),
    ("apps/vera-mac/Sources/Vera/RulesWordingSelftest.swift", "leave it to me"),
    ("apps/vera-mac/Sources/Vera/RulesWordingSelftest.swift", "leave to you"),
    ("apps/vera-mac/Sources/Vera/RulesWordingSelftest.swift", "leave it to you"),
    ("apps/vera-mac/Sources/Vera/RulesWordingSelftest.swift", "do it without asking"),
    ("apps/vera-mac/Sources/Vera/RulesWordingSelftest.swift", "\"Allowed\", which means do it without asking."),
}


def flatten(body):
    return body.replace(INTERPOLATION, "...").replace("\r", "\\r").replace("\n", "\\n").replace("\t", "\\t")


def excerpt(body):
    text = flatten(body)
    if len(text) <= WINDOW:
        return text
    match = WORD.search(text)
    start = max(0, (match.start() if match else 0) - WINDOW // 2)
    end = min(len(text), start + WINDOW)
    start = max(0, end - WINDOW)
    return ("..." if start > 0 else "") + text[start:end] + ("..." if end < len(text) else "")


def json_values(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            yield from json_values(item)
    elif isinstance(value, dict):
        for item in value.values():
            yield from json_values(item)


def json_hits(text):
    try:
        document = json.loads(text)
    except ValueError:
        return [(0, text)] if WORD.search(text) else []
    lines = text.splitlines()
    hits = []
    for value in json_values(document):
        if not WORD.search(value):
            continue
        needle = json.dumps(value, ensure_ascii=False)[1:-1]
        plain = json.dumps(value)[1:-1]
        number = next((index + 1 for index, line in enumerate(lines) if needle in line or plain in line), 0)
        hits.append((number, value))
    return sorted(hits)


def scan(root):
    found = {}
    for source_root in ROOTS:
        base = os.path.join(root, source_root)
        for folder, _, names in os.walk(base):
            for name in sorted(names):
                if not name.endswith((".swift", ".json")):
                    continue
                path = os.path.join(folder, name)
                relative = os.path.relpath(path, root).replace(os.sep, "/")
                with open(path, encoding="utf-8", errors="replace") as handle:
                    text = handle.read()
                hits = []
                if name.endswith(".json"):
                    hits = json_hits(text)
                else:
                    for number, body in sorted(name_ratchet.string_literals(text)):
                        if WORD.search(body.replace(INTERPOLATION, " ")):
                            hits.append((number, body))
                if hits:
                    found[relative] = hits
    return found


def phrase_excerpt(body):
    text = flatten(body)
    match = PHRASE.search(text)
    if len(text) <= WINDOW or not match:
        return text[:WINDOW]
    start = max(0, match.start() - WINDOW // 2)
    end = min(len(text), start + WINDOW)
    return ("..." if start > 0 else "") + text[start:end] + ("..." if end < len(text) else "")


CONTINUATION = "\x02"
JOINER = re.compile(r"[\s+()]*")
MARGIN = re.compile(r"[ \t]*")


def normalized(value):
    if value.startswith("\n"):
        value = value[1:]
    lines = value.split("\n")
    indent = lines.pop() if MARGIN.fullmatch(lines[-1]) else ""
    kept = []
    for line in lines:
        if line.startswith(indent):
            kept.append(line[len(indent):])
        elif MARGIN.fullmatch(line):
            kept.append("")
        else:
            kept.append(line.lstrip(" \t"))
    return "\n".join(kept).replace(CONTINUATION + "\n", "")


class SpanTokenizer(name_ratchet.Tokenizer):
    def __init__(self, text):
        super().__init__(text)
        self.spans = []
        self.groups = [0]
        self.counter = 0

    def code(self, i, nested):
        if not nested:
            return super().code(i, nested)
        self.counter += 1
        self.groups.append(self.counter)
        try:
            return super().code(i, nested)
        finally:
            self.groups.pop()

    def string(self, i, pounds):
        text = self.text
        start = i - pounds
        start_line = self.line
        group = self.groups[-1]
        multiline = text.startswith('"""', i)
        quotes = '"""' if multiline else '"'
        closing = quotes + "#" * pounds
        escape = "\\" + "#" * pounds
        i += len(quotes)
        body = []
        while i < self.size:
            if text.startswith(closing, i):
                i += len(closing)
                break
            char = text[i]
            if text.startswith(escape, i):
                after = i + len(escape)
                if after < self.size and text[after] == "(":
                    body.append(INTERPOLATION)
                    i = self.code(after + 1, True)
                    continue
                rest = after
                while rest < self.size and text[rest] in " \t":
                    rest += 1
                if multiline and rest < self.size and text[rest] == "\n":
                    body.append(CONTINUATION + "\n")
                    self.line += 1
                    i = rest + 1
                    continue
                decoded, end = name_ratchet.decode_escape(text, after)
                self.newline_count(after, end)
                i = end
                body.append(decoded)
                continue
            if char == "\n":
                if not multiline:
                    break
                self.line += 1
            body.append(char)
            i += 1
        value = "".join(body)
        self.spans.append((start, i, start_line, normalized(value) if multiline else value, group))
        return i


def joins(text, before, after):
    between = text[before:after]
    return "+" in between and JOINER.fullmatch(between) is not None


def phrase_literals(text):
    tokenizer = SpanTokenizer(text)
    tokenizer.code(0, False)
    found = [(span[2], span[3]) for span in tokenizer.spans]
    groups = {}
    for span in sorted(tokenizer.spans):
        groups.setdefault(span[4], []).append(span)
    for spans in groups.values():
        chain = []
        for span in spans + [None]:
            if span is not None and chain and joins(text, chain[-1][1], span[0]):
                chain.append(span)
                continue
            if len(chain) > 1:
                found.append((chain[0][2], "".join(part[3] for part in chain)))
            chain = [span]
    return found


def phrase_match(relative, body):
    if (relative, body) in PHRASE_ALLOWED:
        return False
    return PHRASE.search(re.sub(r"\s+", " ", body)) is not None


STANDALONE = re.compile(r"\s*(?:#{1,6}\s|\|)")
ITEM = re.compile(r"\s*(?:[-*+]|\d+[.)])\s")
QUOTE = re.compile(r"^(?:[ \t]*>[ \t]?)+")


def paragraphs(lines):
    block = []
    start = 0
    for number, line in enumerate(lines + [""], 1):
        line = QUOTE.sub("", line)
        alone = STANDALONE.match(line) is not None
        if block and (not line.strip() or alone or ITEM.match(line)):
            yield start, " ".join(block)
            block = []
        if not line.strip():
            continue
        if alone:
            yield number, line
            continue
        if not block:
            start = number
        block.append(line)


def phrase_hits(root):
    found = []
    base = os.path.join(root, PHRASE_ROOT)
    for folder, _, names in os.walk(base):
        for name in sorted(names):
            if not name.endswith(".swift"):
                continue
            path = os.path.join(folder, name)
            relative = os.path.relpath(path, root).replace(os.sep, "/")
            with open(path, encoding="utf-8", errors="replace") as handle:
                text = handle.read()
            hits = {(number, body) for number, body in phrase_literals(text) if phrase_match(relative, body)}
            found += [(relative, number, body) for number, body in sorted(hits)]
    documents = []
    for entry in PHRASE_DOCS:
        path = os.path.join(root, entry)
        if os.path.isfile(path):
            documents.append(path)
        elif os.path.isdir(path):
            documents += [os.path.join(path, name) for name in sorted(os.listdir(path)) if name.endswith(".md")]
    for path in documents:
        relative = os.path.relpath(path, root).replace(os.sep, "/")
        with open(path, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().split("\n")
        for number, paragraph in paragraphs(lines):
            prose = re.sub(r"\s+", " ", EMPHASIS.sub("", paragraph)).strip()
            if PHRASE.search(prose):
                found.append((relative, number, prose))
    return sorted(found)


def report(key, hits, allowed, verb):
    print("%s: %d string literals use a listed word, baseline %s %d" % (key, len(hits), verb, allowed))
    for number, body in hits:
        print("  %s:%d: \"%s\"" % (key, number, excerpt(body)))


def main():
    parser = argparse.ArgumentParser(
        description="Counts Swift string literals that use task, background, worker, agent or engine as a whole word "
        "and compares them with a baseline. Letters, digits and underscores join a word, so identifiers such as "
        "taskID or worker_type do not count. Every other character, hyphens and dots included, separates words."
    )
    parser.add_argument("--root", default=os.path.dirname(HERE))
    parser.add_argument("--baseline")
    parser.add_argument("--update", action="store_true")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    root = os.path.abspath(args.root)
    baseline_path = args.baseline or os.path.join(root, "scripts", "words-ratchet-baseline.txt")
    found = scan(root)

    if args.list:
        for key in sorted(found):
            for number, body in found[key]:
                print("%s:%d: \"%s\"" % (key, number, excerpt(body)))
        return 0

    missing, unreadable = name_ratchet.uncovered_packages(root)
    if missing or unreadable:
        for package in missing:
            print("%s is a local package the app links but the ratchet does not scan it" % package)
        for number in unreadable:
            print("%s:%d: a local package path that is not a plain string can't be checked" % (name_ratchet.PACKAGE_MANIFEST, number))
        print("words-ratchet: add the package's source folder to ROOTS in scripts/name-ratchet.py and spell its path as a string.")
        return 1

    phrases = phrase_hits(root)
    if phrases:
        for key, number, body in phrases:
            print("%s:%d: \"%s\"" % (key, number, phrase_excerpt(body)))
        print("words-ratchet: the rule choices are Allowed, Ask first and Not allowed. Use those words, not the old ones.")
        return 1

    baseline = name_ratchet.read_baseline(baseline_path)
    raised = [key for key in sorted(found) if len(found[key]) > baseline.get(key, 0)]
    lowered = [key for key in sorted(set(found) | set(baseline)) if len(found.get(key, [])) < baseline.get(key, 0)]

    if args.update:
        if raised and os.path.exists(baseline_path):
            for key in raised:
                report(key, found[key], baseline.get(key, 0), "allows")
            print("words-ratchet: refusing to raise the baseline. Say what the person gets in plain words instead.")
            return 1
        name_ratchet.write_baseline(baseline_path, found)
        print("words-ratchet: baseline updated")
        return 0

    if raised:
        for key in raised:
            report(key, found[key], baseline.get(key, 0), "allows")
        print("words-ratchet: text a person reads must not say task, background, worker, agent or engine.")
        return 1
    if lowered:
        for key in lowered:
            print("%s: %d string literals use a listed word, baseline has %d" % (key, len(found.get(key, [])), baseline[key]))
        print("words-ratchet: the count went down. Run scripts/words-ratchet.py --update so the baseline drops in the same change.")
        return 1
    print("words-ratchet: ok (%d literals in %d files)" % (sum(len(v) for v in found.values()), len(found)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
