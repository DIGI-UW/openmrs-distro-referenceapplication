#!/usr/bin/env python3
"""
Checks the echocardiogram spells out ACT 2.0's "BAV" (AR-242): testers read it as bicuspid aortic valve. The
question is asked only when mitral stenosis is recorded, so it means mitral balloon valvuloplasty. The concept is
renamed with the label so the chart and the data download say the same, and the Echocardiogram concept set lists
the question by uuid so the rename cannot strand it.

Usage: python3 tests/frontend/echo_balloon_valvuloplasty_label.py
"""
import csv
import json
import pathlib
import unittest

CONFIG = pathlib.Path(__file__).resolve().parents[2] / 'distro' / 'configuration'
QUESTION = '3f82e07f-a760-54b1-94d1-84793cea53b3'
ECHO_SET = '570f2fe2-10a4-5a76-bfe7-1b038b63adba'
LABEL = 'Is patient suitable for mitral balloon valvuloplasty?'


def rows(name):
    with (CONFIG / 'concepts' / name).open(newline='') as handle:
        return {row['Uuid']: row for row in csv.DictReader(handle)}


def find(node, question_id):
    if isinstance(node, dict):
        if node.get('id') == question_id:
            return node
        node = list(node.values())
    if isinstance(node, list):
        for value in node:
            found = find(value, question_id)
            if found:
                return found
    return None


class EchoSpellsOutBalloonValvuloplasty(unittest.TestCase):
    def setUp(self):
        echo = json.loads((CONFIG / 'ampathforms' / 'rhd_echocardiogram.json').read_text())
        self.question = find(echo, 'is_patient_suitable_for_bav')

    def test_form_label(self):
        self.assertEqual(self.question['label'], LABEL)
        self.assertEqual(self.question['questionOptions']['concept'], QUESTION)

    def test_asked_only_for_mitral_stenosis(self):
        self.assertIn('mitral_stenosis_severity', self.question['hide']['hideWhenExpression'])

    def test_concept_name_matches_the_label(self):
        self.assertEqual(rows('rhd_questions_consultation.csv')[QUESTION]['Fully specified name:en'], LABEL)

    def test_echo_concept_set_keeps_the_question(self):
        members = [m.strip() for m in rows('rhd_conceptsets.csv')[ECHO_SET]['Members'].split(';')]
        self.assertIn(QUESTION, members)

    def test_no_form_label_says_bav(self):
        for path in (CONFIG / 'ampathforms').glob('rhd_*.json'):
            self.assertNotIn('BAV', path.read_text(), path.name)


if __name__ == '__main__':
    unittest.main()
