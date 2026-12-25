from pathlib import Path
import tempfile
import unittest

from tlc import Check, ROOT, cache_key, classify, isolated_config, read_configs, suite


def message(code, severity, body):
    return f"@!@!@STARTMSG {code}:{severity} @!@!@\n{body}\n@!@!@ENDMSG {code} @!@!@\n"


SANY = message(2219, 0, "SANY finished.")
FINISHED = message(2186, 0, "Finished in 1s")
COUNTEREXAMPLE = message(2121, 1, "The behavior up to this point is:")
SUCCESS = message(2193, 0, "Model checking completed. No error has been found.")
COUNTS = message(2199, 0, "7 states generated, 5 distinct states found, 0 states left on queue.")


class TLCVerificationTests(unittest.TestCase):
    def test_pass_requires_a_completed_nonempty_check(self):
        check = Check("Session", "Session", "Session")
        self.assertIsNone(classify(check, 0, SANY + SUCCESS + COUNTS + FINISHED))
        self.assertIsNotNone(classify(check, 0, SANY + SUCCESS + COUNTS))
        self.assertIsNotNone(classify(check, 0, SANY + SUCCESS + FINISHED))
        self.assertIsNotNone(classify(check, 1, SANY + SUCCESS + COUNTS + FINISHED))

    def test_deadlock_uses_last_states_consumed_record(self):
        check = Check("Session", "SessionTraceBad", "SessionTrace", record=2)
        deadlock = SANY + message(2114, 1, "Deadlock reached.") + COUNTEREXAMPLE
        state = message(2217, 4, "2: <step>\n/\\ ln = 1")
        wrong_last = message(2217, 4, "3: <another step>\n/\\ ln = 2")
        self.assertIsNone(classify(check, 11, deadlock + state + FINISHED))
        self.assertIsNotNone(classify(check, 11, deadlock + state + wrong_last + FINISHED))
        self.assertIsNotNone(classify(check, 11, deadlock + FINISHED))
        self.assertIsNotNone(classify(check, 12, deadlock + state + FINISHED))

    def test_finding_requires_exact_violation_without_other_errors(self):
        check = Check("Session", "SessionFindings", "Session", invariant="AllViewsAgreeInv")
        violation = message(2110, 1, "Invariant AllViewsAgreeInv is violated.")
        wrong_violation = message(2110, 1, "Invariant SomeOtherInv is violated.")
        state = message(2217, 4, "3: <step>\n/\\ phase = 1")
        self.assertIsNone(classify(check, 12, SANY + violation + COUNTEREXAMPLE + state + FINISHED))
        self.assertIsNotNone(classify(check, 12, SANY + wrong_violation + COUNTEREXAMPLE + state + FINISHED))
        self.assertIsNotNone(classify(
            check, 12, SANY + violation + wrong_violation + COUNTEREXAMPLE + state + FINISHED,
        ))
        self.assertIsNotNone(classify(check, 0, SANY + SUCCESS + COUNTS + FINISHED))

    def test_finding_config_isolates_one_invariant_and_rejects_new_names(self):
        check = Check("Waves", "WavesFindings", "Waves", invariant="WonNotLostInv")
        source = (
            b"SPECIFICATION Spec\n\nINVARIANTS\n    NoCreepsAfterFinishInv\n"
            b"\n    WonNotLostInv \\* comment\n\nCHECK_DEADLOCK FALSE\n\nVIEW View\n"
        )
        effective = isolated_config(check, source)
        self.assertIn(b"    WonNotLostInv\n", effective)
        self.assertIn(b"VIEW View\n", effective)
        self.assertNotIn(b"NoCreepsAfterFinishInv", effective)
        with self.assertRaisesRegex(ValueError, "findings differ"):
            isolated_config(check, source.replace(b"CHECK_DEADLOCK", b"    NewInv\n\nCHECK_DEADLOCK"))

    def test_unknown_and_missing_configs_fail_even_for_a_single_family(self):
        with tempfile.TemporaryDirectory() as folder:
            spec = Path(folder)
            checks = [Check("Session", "Session", "Session")]
            (spec / "Session.cfg").touch()
            self.assertEqual(read_configs(spec, checks), {"Session.cfg": b""})
            (spec / "nested").mkdir()
            (spec / "nested/New.cfg").touch()
            (spec / "Session.cfg").unlink()
            with self.assertRaisesRegex(ValueError, "nested/New.cfg.*missing.*Session.cfg"):
                read_configs(spec, checks)

    def test_exact_key_tracks_transitive_modules_and_expected_outcome(self):
        check = Check("Session", "SessionTraceBad", "SessionTrace", record=2)
        modules = {
            "SessionTrace": b"EXTENDS Session",
            "Session": b"Helper == INSTANCE Shared",
            "Shared": b"Id == 0",
            "Other": b"Id == 1",
        }
        original = cache_key(check, b"config", modules, {"jar": "first"})
        key = lambda **overrides: cache_key(check, b"config", modules | overrides, {"jar": "first"})
        self.assertNotEqual(original, key(Shared=b"Id == 1"))
        self.assertNotEqual(original, key(Naturals=b"Id == 1"))
        self.assertEqual(original, key(Other=b"Id == 2"))
        self.assertNotEqual(original, cache_key(check, b"changed config", modules, {"jar": "first"}))
        self.assertNotEqual(original, cache_key(check, b"config", modules, {"jar": "second"}))
        new_expectation = Check("Session", "SessionTraceBad", "SessionTrace", record=3)
        self.assertNotEqual(original, cache_key(new_expectation, b"config", modules, {"jar": "first"}))

    def test_suite_classifies_every_config(self):
        registered = list(suite())
        read_configs(ROOT / "spec", registered)
        self.assertEqual(len({check.name for check in registered}), len(registered))

    def test_family_table_counts(self):
        # Skill models run in a parent job and have separate registration tests.
        from tlc import family_suite as suite
        checks = list(suite())
        self.assertEqual(len({check.config for check in checks}), 34)
        self.assertEqual(len(checks), 40)
        self.assertEqual(sum(check.invariant is not None for check in checks), 10)


if __name__ == "__main__":
    unittest.main()
