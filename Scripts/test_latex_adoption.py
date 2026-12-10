"""Product-gate regressions: missing evidence and unsafe scope must stay red."""
import copy
import sys
sys.dont_write_bytecode = True
import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('adoption', Path(__file__).with_name('latex-adoption.py'))
adoption = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adoption)


class AdoptionTests(unittest.TestCase):
    def setUp(self):
        self.policy = dict(requiredScopeScenarios=['fixture'], candidateUpdateP95Milliseconds={'fixture': 16},
                           windowP95Milliseconds={'source': 50, 'Problems': 350, 'preview': 500})
        self.rows = []
        for step in range(3):
            self.rows.append(dict(scenario='fixture', step=step, engine='ll', shouldAccept=step != 1,
                                 status='recovered' if step == 1 else 'accepted', repairedAccepted=True,
                                 followingParagraphRetained=True, followingParagraphScopes=[], expectedFollowingScopes=[],
                                 repairsRestoreInitialSource=False, diagnosticCount=0, updateP95Nanoseconds=1_000_000))

    def assess(self, rows=None):
        rows = rows or self.rows
        return adoption.assess([rows, copy.deepcopy(rows)], self.policy)

    def test_safe_nonidentical_repair_does_not_fail_recognition_gate(self):
        result = self.assess()
        self.assertTrue(result['checks']['repairAcceptance']['passed'])
        self.assertEqual(result['exactByteRestoration']['restored'], 0)

    def test_retained_but_absorbed_paragraph_fails(self):
        self.rows[1]['followingParagraphScopes'] = ['environment']
        result = self.assess()
        self.assertFalse(result['checks']['continuationScope']['passed'])
        self.assertTrue(result['checks']['continuationRetained']['passed'])

    def test_unmeasured_repair_or_timing_is_not_a_pass(self):
        del self.rows[1]['repairedAccepted']
        del self.rows[1]['updateP95Nanoseconds']
        result = self.assess()
        self.assertFalse(result['checks']['repairAcceptance']['passed'])
        self.assertFalse(result['checks']['candidateParserBudget']['passed'])

    def test_worst_repeat_p95_is_used_not_a_mean(self):
        second = copy.deepcopy(self.rows)
        second[1]['updateP95Nanoseconds'] = 20_000_000
        result = adoption.assess([self.rows, second], self.policy)
        self.assertFalse(result['checks']['candidateParserBudget']['passed'])

    def test_parser_success_cannot_claim_native_renderer_or_window_parity(self):
        result = self.assess()
        self.assertEqual(result['decision'], 'retain-reference')
        self.assertFalse(result['checks']['rendererAndServicesParity']['passed'])
        self.assertFalse(result['checks']['candidateWindowBudget']['passed'])

    def test_changed_correctness_or_duplicate_rows_reject_campaign(self):
        second = copy.deepcopy(self.rows)
        second[1]['status'] = 'accepted'
        with self.assertRaises(ValueError): adoption.assess([self.rows, second], self.policy)
        with self.assertRaises(ValueError): self.assess(self.rows + [self.rows[0]])

    def test_lexical_errors_in_accepted_input_do_not_pass(self):
        self.rows[0]['diagnosticCount'] = 1
        self.assertFalse(self.assess()['checks']['validRecognition']['passed'])

    def test_missing_required_scope_fixture_fails(self):
        self.policy['requiredScopeScenarios'].append('missing')
        self.assertFalse(self.assess()['checks']['continuationScope']['passed'])

    def test_incomplete_window_measurements_are_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'window.log'
            path.write_text('WINDOW tex @10% source 59/60 median 1.0 ms p95 2.0 ms\n')
            with self.assertRaises(ValueError): adoption.parse_window(path)


if __name__ == '__main__': unittest.main()
