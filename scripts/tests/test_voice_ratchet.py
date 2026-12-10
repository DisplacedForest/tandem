import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "voice-ratchet.py")
LOADER = importlib.util.spec_from_file_location("voice_ratchet", SCRIPT)
voice_ratchet = importlib.util.module_from_spec(LOADER)
LOADER.loader.exec_module(voice_ratchet)
SOURCES = os.path.join("apps", "vera-mac", "Sources", "Vera")


class VoiceRatchetTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = self.temp.name
        os.makedirs(os.path.join(self.root, SOURCES))
        os.makedirs(os.path.join(self.root, "scripts"))
        self.baseline = os.path.join(self.root, "scripts", "baseline.txt")
        for name in voice_ratchet.FILES:
            self.write(name, ["let quiet = 1"])

    def tearDown(self):
        self.temp.cleanup()

    def write(self, name, lines):
        with open(os.path.join(self.root, SOURCES, name), "w") as handle:
            handle.write("\n".join(lines) + "\n")

    def baseline_text(self):
        with open(self.baseline) as handle:
            return handle.read()

    def run_script(self, *extra):
        return subprocess.run(
            [sys.executable, SCRIPT, "--root", self.root, "--baseline", self.baseline, *extra],
            capture_output=True,
            text=True,
        )

    def counts(self, lines):
        self.write("Store.swift", lines)
        self.assertEqual(self.run_script("--update").returncode, 0)
        text = self.baseline_text().strip()
        return int(text.split()[0]) if text else 0

    def test_added_first_person_literal_fails_with_file_and_line(self):
        self.write("Store.swift", ['let a = "I couldn\'t finish."'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.run_script().returncode, 0)
        self.write("Store.swift", ['let a = "I couldn\'t finish."', "let b = 1", 'let c = "Ask me again."'])
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Store.swift:3", result.stdout)
        self.assertIn("Ask me again.", result.stdout)

    def test_each_word_counts(self):
        words = ["I did it.", "I'm here.", "I'll look.", "I'd say so.", "I've read it.", "Ask me.", "My list."]
        lines = ['let a%d = "%s"' % (index, word) for index, word in enumerate(words)]
        self.assertEqual(self.counts(lines), len(words))

    def test_contractions_and_me_my_in_any_case(self):
        lines = ['let a = "i\'m here"', 'let b = "I\'LL look"', 'let c = "ME"', 'let d = "mY list"', 'let e = "I’ve read it"']
        self.assertEqual(self.counts(lines), 5)

    def test_lowercase_i_alone_and_word_parts_do_not_count(self):
        lines = [
            'let a = "i"',
            'let b = "It is mine."',
            'let c = "Some memory."',
            'let d = "myth and meter"',
            'let e = "ID iPhone"',
            'let f = "The reply didn\'t finish."',
            'let g = "You stopped this reply."',
        ]
        self.assertEqual(self.counts(lines), 0)

    def test_identifiers_and_comments_do_not_count(self):
        lines = ["let me = 1", "let my = me", "// I said this", 'let a = "plain"']
        self.assertEqual(self.counts(lines), 0)

    def test_interpolation_separates_words(self):
        self.assertEqual(self.counts(['let a = "\\(name)I\\(other)"']), 1)
        self.assertEqual(self.counts(['let a = "\\(me) is here"']), 0)

    def test_files_outside_the_reply_path_are_not_scanned(self):
        with open(os.path.join(self.root, SOURCES, "Other.swift"), "w") as handle:
            handle.write('let a = "I am elsewhere."\n')
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.baseline_text().strip(), "")
        self.assertEqual(self.run_script().returncode, 0)

    def test_lowered_count_asks_for_update(self):
        self.write("Models.swift", ['let a = "Ask me."', 'let b = "My list."'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("Models.swift", ['let a = "Ask again."', 'let b = "My list."'])
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--update", result.stdout)
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertIn("1 " + "/".join(["apps", "vera-mac", "Sources", "Vera", "Models.swift"]), self.baseline_text())
        self.assertEqual(self.run_script().returncode, 0)

    def test_update_refuses_to_raise(self):
        self.write("Models.swift", ['let a = "Ask me."'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("Models.swift", ['let a = "Ask me."', 'let b = "Ask me twice."'])
        result = self.run_script("--update")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("refusing", result.stdout)

    def test_missing_reply_path_file_fails(self):
        os.remove(os.path.join(self.root, SOURCES, "Store.swift"))
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Store.swift", result.stdout)

    def test_repository_baseline_matches(self):
        root = os.path.abspath(os.path.join(os.path.dirname(SCRIPT)))
        result = subprocess.run([sys.executable, SCRIPT, "--root", os.path.dirname(root)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout)


if __name__ == "__main__":
    unittest.main()
