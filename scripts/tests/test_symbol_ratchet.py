import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "symbol-ratchet.py")
SOURCES = os.path.join("apps", "vera-mac", "Sources", "Vera")


class SymbolRatchetTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = self.temp.name
        os.makedirs(os.path.join(self.root, SOURCES))
        os.makedirs(os.path.join(self.root, "scripts"))
        self.baseline = os.path.join(self.root, "scripts", "baseline.txt")

    def tearDown(self):
        self.temp.cleanup()

    def baseline_text(self):
        with open(self.baseline) as handle:
            return handle.read()

    def write(self, name, lines):
        with open(os.path.join(self.root, SOURCES, name), "w") as handle:
            handle.write("\n".join(lines) + "\n")

    def run_script(self, *extra):
        return subprocess.run(
            [sys.executable, SCRIPT, "--root", self.root, "--baseline", self.baseline, *extra],
            capture_output=True,
            text=True,
        )

    def test_added_call_site_fails_with_file_and_line(self):
        self.write("A.swift", ['Image(systemName: "a")'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['Image(systemName: "a")', "", 'Image(systemImage: "b")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("A.swift", result.stdout)
        self.assertIn("2 system symbol call sites, baseline allows 1", result.stdout)
        self.assertIn("lines 1, 3", result.stdout)

    def test_call_site_in_new_file_fails(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("B.swift", ["", 'Label("x", systemImage: "b")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("B.swift", result.stdout)
        self.assertIn("baseline allows 0", result.stdout)
        self.assertIn("lines 2", result.stdout)

    def test_string_literal_is_not_counted(self):
        self.write("A.swift", ['let a = "Image(systemName: x)"', 'let b = """', "systemImage: y", '"""'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.baseline_text(), "")

    def test_comment_is_not_counted(self):
        self.write("A.swift", ["// Image(systemName: x)", "/* systemImage: y", "systemName: z */", "let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.baseline_text(), "")
        self.assertEqual(self.run_script().returncode, 0)

    def test_both_labels_are_counted(self):
        self.write("A.swift", ['Image(systemName: "a")', 'Label("x", systemImage: "b")'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.assertEqual(self.baseline_text(), "2 apps/vera-mac/Sources/Vera/A.swift\n")

    def test_lower_count_passes(self):
        self.write("A.swift", ['Image(systemName: "a")', 'Image(systemName: "b")'])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['Image(systemName: "a")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 0)
        self.assertIn("count went down", result.stdout)

    def test_missing_baseline_file_fails(self):
        self.write("A.swift", ['Image(systemName: "a")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("baseline file is missing", result.stdout)

    def test_missing_baseline_file_fails_with_no_call_sites(self):
        self.write("A.swift", ["let a = 1"])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("baseline file is missing", result.stdout)

    def test_space_before_the_colon_is_counted(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['Image(systemName : "a")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("A.swift", result.stdout)

    def test_call_inside_an_interpolation_is_counted(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['Text("Favorite \\(Image(systemName: "star")) now")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("A.swift", result.stdout)

    def test_call_after_a_nested_string_in_an_interpolation_is_counted(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['Text("\\(Text(")") + Text(Image(systemName: "star")))")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)
        self.assertIn("A.swift", result.stdout)

    def test_text_in_a_string_nested_in_an_interpolation_is_not_counted(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['Text("Value: \\(String("systemName:"))")'])
        result = self.run_script()
        self.assertEqual(result.returncode, 0)

    def test_text_that_only_looks_like_an_interpolation_is_not_counted(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", [
            'let one = "\\\\(systemName: star)"',
            'let two = #"\\(systemName: star)"#',
            'let three = ##"\\#(systemName: star)"##',
            'let four = Text("\\(String(#"\\(systemName: star)"#))")',
        ])
        result = self.run_script()
        self.assertEqual(result.returncode, 0)

    def test_call_inside_a_raw_string_interpolation_is_counted(self):
        self.write("A.swift", ["let a = 1"])
        self.assertEqual(self.run_script("--update").returncode, 0)
        self.write("A.swift", ['let one = #"\\#(Image(systemName: "star"))"#'])
        result = self.run_script()
        self.assertEqual(result.returncode, 1)


if __name__ == "__main__":
    unittest.main()
