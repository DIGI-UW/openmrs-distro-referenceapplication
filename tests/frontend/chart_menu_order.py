#!/usr/bin/env python3
"""
Checks the patient chart's left menu order in frontend/config-core_demo.json: the clinician's workflow, with every
link the distro adds listed in the order so none falls to the bottom.

Usage: python3 tests/frontend/chart_menu_order.py
"""
import json
import pathlib
import unittest

CONFIG = pathlib.Path(__file__).resolve().parents[2] / 'frontend' / 'config-core_demo.json'

CLINICIAN_ORDER = [
    'charts-summary-dashboard',  # Patient summary
    'act-allergies-dashboard-link',  # Allergies, ACT's page
    'results-summary-dashboard',  # Vitals & Biometrics (the id upstream gives its link)
    'act-cardiac-tests-dashboard-link',  # Cardiac tests
    'act-consultations-dashboard-link',  # Consultation visits
    'act-prophylaxis-dashboard-link',  # Prophylaxis
    'test-results-summary-dashboard',  # Results
    'encounters-summary-dashboard',  # Visits
    'act-research-dashboard-link',  # Research participation
    'programs-summary-dashboard',  # Programs
]


def slot():
    config = json.loads(CONFIG.read_text())
    return config['@openmrs/esm-patient-chart-app']['extensionSlots']['patient-chart-dashboard-slot']


class ChartMenuOrder(unittest.TestCase):
    def test_follows_the_clinicians_visit_workflow(self):
        order = slot()['order']
        self.assertEqual([i for i in order if i in CLINICIAN_ORDER], CLINICIAN_ORDER)

    def test_adds_acts_allergies_page(self):
        self.assertIn('act-allergies-dashboard-link', slot()['add'])

    def test_hides_openmrs_allergies_and_growth_chart_and_leaves_them_out_of_the_order(self):
        for link in ('allergies-summary-dashboard', 'growth-chart-dashboard-link'):
            self.assertIn(link, slot()['remove'])
            self.assertNotIn(link, slot()['order'])

    def test_lists_every_added_link(self):
        self.assertLessEqual(set(slot()['add']), set(slot()['order']))

    def test_adds_only_ids_named_as_act_dashboard_links(self):
        # Stops adding a non-dashboard ACT extension, which the chart logs an error for; checks the id's name, not its meta.
        self.assertEqual([i for i in slot()['add'] if not i.endswith('-dashboard-link')], [])


if __name__ == '__main__':
    unittest.main()
