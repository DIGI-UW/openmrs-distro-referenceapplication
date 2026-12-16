#!/usr/bin/env python3
"""
Checks the wording the team asked for in AR-261: Hospital Admission's Reason for Admission offers "RHD: arrhythmia",
spelt right in the form and in the concept's name the chart shows for answers already saved, and offers Other; the
consultation's interventional recommendation lists say "Other", since the field to complete opens on its own, and the
answer's concept is named "Other procedure", the name the chart and the Procedural Waiting List show once it is saved.

Usage: python3 tests/frontend/admission_and_recommendation_wording.py
"""
import csv
import json
import pathlib
import unittest

CONFIG = pathlib.Path(__file__).resolve().parents[2] / 'distro' / 'configuration'
OTHER = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
RHD_ARRHYTHMIA = '0198e8a2-c475-58d7-b19b-a6391db1bc27'
REASON_FOR_ADMISSION = 'e60fcf3b-1057-5d1f-a8be-679411b48ba9'
OTHER_RECOMMENDATION = '4ff41d80-a6f6-5e65-b20a-66b31ce1baa6'
INTERVENTIONAL_RECOMMENDATION = 'ce93d393-1df5-587f-bf11-c373eac2ccf4'


def form(name):
    return json.loads((CONFIG / 'ampathforms' / name).read_text())


def questions(node):
    if isinstance(node, dict):
        if 'questionOptions' in node:
            yield node
        for value in node.values():
            yield from questions(value)
    elif isinstance(node, list):
        for value in node:
            yield from questions(value)


def concepts():
    rows = {}
    for path in (CONFIG / 'concepts').glob('*.csv'):
        with path.open(newline='') as handle:
            for row in csv.DictReader(handle):
                rows[row['Uuid']] = row
    return rows


class ReasonForAdmission(unittest.TestCase):
    def setUp(self):
        question = next(q for q in questions(form('rhd_hospital.json')) if q.get('id') == 'reason_for_admission')
        self.answers = {a['concept']: a['label'] for a in question['questionOptions']['answers']}

    def test_arrhythmia_is_spelt_right_on_the_form_and_in_the_concept(self):
        self.assertEqual(self.answers[RHD_ARRHYTHMIA], 'RHD: arrhythmia')
        self.assertEqual(concepts()[RHD_ARRHYTHMIA]['Fully specified name:en'], 'RHD: arrhythmia')

    def test_other_is_offered_last_and_is_an_answer_of_the_question(self):
        self.assertEqual(list(self.answers.items())[-1], (OTHER, 'Other'))
        self.assertIn(OTHER, [a.strip() for a in concepts()[REASON_FOR_ADMISSION]['Answers'].split(';')])

    def test_no_form_concept_name_or_answer_list_says_arrythmia(self):
        for path in (CONFIG / 'ampathforms').glob('*.json'):
            with self.subTest(form=path.name):
                self.assertNotIn('arrythmia', path.read_text().lower())
        for uuid, row in concepts().items():
            with self.subTest(concept=uuid):
                self.assertNotIn('arrythmia', (row['Fully specified name:en'] + (row.get('Answers') or '')).lower())


class InterventionalRecommendationSaysOther(unittest.TestCase):
    def test_both_lists_say_other(self):
        labelled = [
            (q['id'], a['label'])
            for q in questions(form('rhd_consultation.json'))
            for a in q['questionOptions'].get('answers') or []
            if a.get('concept') == OTHER_RECOMMENDATION
        ]
        self.assertEqual(
            labelled,
            [
                ('interventional_recommendation_surgery', 'Other'),
                ('interventional_recommendation_catheterization', 'Other'),
            ],
        )

    def test_saved_answer_is_named_other_procedure_and_stays_an_answer(self):
        rows = concepts()
        self.assertEqual(rows[OTHER_RECOMMENDATION]['Fully specified name:en'], 'Other procedure')
        answers = [a.strip() for a in rows[INTERVENTIONAL_RECOMMENDATION]['Answers'].split(';')]
        self.assertIn(OTHER_RECOMMENDATION, answers)


if __name__ == '__main__':
    unittest.main()
