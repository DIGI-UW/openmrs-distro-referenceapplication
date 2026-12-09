#!/usr/bin/env python3
"""
Checks that no ACT form offers "Other non-coded" (AR-243). The answer is CIEL 5622, whose fully specified name is
"Other non-coded": OpenMRS's way of saying the answer has no standard code. Clinicians read it as something else, so
the forms label it "Other", the concept's preferred English name, which the chart and the reports already show. The
concept stays, so answers saved before the change still read the same.

Usage: python3 tests/frontend/forms_other_label.py
"""
import json
import pathlib
import unittest

FORMS = pathlib.Path(__file__).resolve().parents[2] / 'distro' / 'configuration' / 'ampathforms'
OTHER = '5622AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'


def questions(node):
    if isinstance(node, dict):
        if 'questionOptions' in node:
            yield node
        for value in node.values():
            yield from questions(value)
    elif isinstance(node, list):
        for value in node:
            yield from questions(value)


def other_answers():
    for path in sorted(FORMS.glob('*.json')):
        for question in questions(json.loads(path.read_text())):
            for answer in question['questionOptions'].get('answers') or []:
                if answer.get('concept') == OTHER:
                    yield path.name, question.get('id'), answer


class FormsSayOther(unittest.TestCase):
    def test_no_form_says_non_coded(self):
        for path in FORMS.glob('*.json'):
            with self.subTest(form=path.name):
                self.assertNotIn('non-coded', path.read_text().lower())

    def test_every_labelled_other_answer_says_other(self):
        # An answer with no label shows the concept's preferred name, which is "Other" too.
        answers = list(other_answers())
        self.assertGreater(len(answers), 10)
        for form, question, answer in answers:
            if 'label' in answer:
                with self.subTest(form=form, question=question):
                    self.assertEqual(answer['label'], 'Other')

    def test_the_chronic_condition_text_field_still_opens_on_other(self):
        # AR-205's free-text field keys on the concept, not the label, so it still opens.
        form = json.loads((FORMS / 'rhd_consultation.json').read_text())
        hides = [q.get('hide', {}).get('hideWhenExpression', '') for q in questions(form)]
        self.assertIn(f"chronicHealthCondition !== '{OTHER}'", hides)


if __name__ == '__main__':
    unittest.main()
