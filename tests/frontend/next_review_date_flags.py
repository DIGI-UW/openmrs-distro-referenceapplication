#!/usr/bin/env python3
"""
Checks that the next cardiology review date comes only from the patient's latest RHD Consultation Visit (AR-253).
A latest consultation that leaves Next Consultation Time Amount and Period blank dates no review, so the patient is
not shown overdue from an earlier consultation's answer; instead the "RHD next review date missing" flag points at
that consultation's question, and frontend/config-core_demo.json opens the consultation form at it.

Usage: python3 tests/frontend/next_review_date_flags.py
"""
import csv
import json
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
FLAGS = ROOT / 'distro' / 'configuration' / 'flags' / 'rhd_flags.csv'
CONFIG = ROOT / 'frontend' / 'config-core_demo.json'
REPORT = ROOT / 'distro' / 'configuration' / 'reports' / 'reportdescriptors' / 'patients' / 'sql' / 'rhd_patients.sql'

CONSULTATION_TYPE = 'c2503561-c00d-5460-8157-43d594472b4a'
CONSULTATION_FORM = '4b063fc7-996f-3001-8500-8940e201be8f'
AMOUNT = 'ba4b8a87-2ce8-559e-9a30-45504a9b6c1f'
PERIOD = '1732AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
FOLLOW_UP_DUE = 'b1f7a2c0-0016-4a00-9000-000000000016'
REVIEW_DATE_MISSING = 'b1f7a2c0-0022-4a00-9000-000000000022'
# The report's and the flags' idiom for the patient's latest encounter of a type.
LATEST = 'later.encounter_datetime = e_amt.encounter_datetime AND later.encounter_id > e_amt.encounter_id'


def flags():
    with FLAGS.open(newline='') as handle:
        return {row['uuid']: row for row in csv.DictReader(handle)}


class NextReviewDateComesFromTheLatestConsultation(unittest.TestCase):
    def test_the_follow_up_due_flag_reads_the_latest_consultation(self):
        criteria = flags()[FOLLOW_UP_DUE]['criteria']
        self.assertIn(CONSULTATION_TYPE, criteria)
        self.assertIn(LATEST, criteria)
        self.assertNotIn('ORDER BY e_amt.encounter_datetime DESC', criteria)

    def test_the_registry_report_reads_the_latest_consultation(self):
        sql = REPORT.read_text()
        start = sql.index('AS next_consultation_date')
        column = sql[sql.rindex('-- Next consultation', 0, start):start]
        self.assertIn(CONSULTATION_TYPE, column)
        self.assertIn(LATEST, column)
        self.assertNotIn('ORDER BY e_amt.encounter_datetime DESC', column)

    def test_a_missing_review_date_is_flagged_at_the_consultations_question(self):
        flag = flags()[REVIEW_DATE_MISSING]
        self.assertEqual(flag['name'], 'RHD next review date missing')
        self.assertEqual(flag['enabled'], 'true')
        self.assertEqual(flag['priority'], 'RHD Data Quality')
        # The gap: the latest consultation, by encounter uuid, and the question to open it at.
        self.assertTrue(flag['criteria'].startswith(f"SELECT pat.patient_id, e.uuid, '{AMOUNT}'"))
        for needed in (CONSULTATION_TYPE, PERIOD, 'p.dead = 0', 'pp.date_completed IS NULL'):
            self.assertIn(needed, flag['criteria'])

    def test_the_missing_flag_opens_the_consultation_form_at_the_question(self):
        config = json.loads(CONFIG.read_text())['@act-registry/esm-act-app']['flagLists']['flagForms']
        entries = [entry for entry in config if entry['flag'] == REVIEW_DATE_MISSING]
        self.assertEqual(entries, [{'flag': REVIEW_DATE_MISSING, 'form': CONSULTATION_FORM, 'concept': AMOUNT}])

    def test_every_flag_description_fits_the_validator(self):
        # patientflags skips a row whose description is over 255 characters, criteria included.
        for flag in flags().values():
            self.assertLessEqual(len(flag['description']), 255, flag['name'])


if __name__ == '__main__':
    unittest.main()
