"""Guard the repeat campaign's regression checks using the saved real corpus."""
import copy
import importlib.util
import json
import sys
from pathlib import Path
import unittest

# Import the executable for testing without leaving generated files in Scripts.
sys.dont_write_bytecode = True

SCRIPT = Path(__file__).with_name('repeat-grammar-campaign.py')
spec = importlib.util.spec_from_file_location('repeat_campaign', SCRIPT)
campaign = importlib.util.module_from_spec(spec)
spec.loader.exec_module(campaign)


class CampaignValidationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.baseline = json.loads(campaign.BASELINE.read_text())

    def test_identical_quality_and_work_pass(self):
        self.assertEqual(len(campaign.validate(self.baseline, self.baseline)), 132)

    def test_quality_regression_fails(self):
        rows = copy.deepcopy(self.baseline)
        rows[0]['status'] = 'rejected'
        with self.assertRaisesRegex(ValueError, 'status'):
            campaign.validate(rows, self.baseline)

    def test_parser_work_regression_fails(self):
        rows = copy.deepcopy(self.baseline)
        next(row for row in rows if row['engine'] == 'll')['reusedRules'] += 1
        with self.assertRaisesRegex(ValueError, 'reusedRules'):
            campaign.validate(rows, self.baseline)

    def test_missing_and_duplicate_observations_fail(self):
        for rows in [self.baseline[:-1], self.baseline + [self.baseline[0]]]:
            with self.subTest(count=len(rows)), self.assertRaises(ValueError):
                campaign.validate(rows, self.baseline)

    def test_timing_noise_is_descriptive_not_a_correctness_failure(self):
        rows = copy.deepcopy(self.baseline)
        for row in rows:
            row['medianNanoseconds'] *= 2
            if 'freshMedianNanoseconds' in row:
                row['freshMedianNanoseconds'] *= 3
        campaign.validate(rows, self.baseline)

    def test_distributions_are_campaign_medians_not_percentiles(self):
        self.assertEqual(campaign.distribution([30, 10, 20]), dict(min=10, median=20, max=30))


if __name__ == '__main__':
    unittest.main()
