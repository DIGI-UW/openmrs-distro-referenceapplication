#!/usr/bin/env python3
"""
Checks the report defaults of AR-192: each report the ACT app may call with no endDate takes the server's today, and a
start the app may also leave out defaults to its range before that end. The programme report, which the app may call
with no dates for the current month, defaults to the server's month. A default that refers to another parameter is
declared after it, so each descriptor reads in the order its defaults are worked out.

Usage: python3 tests/frontend/report_today_defaults.py
"""
import pathlib
import re
import unittest

DESCRIPTORS = pathlib.Path(__file__).resolve().parents[2] / 'distro' / 'configuration' / 'reports' / 'reportdescriptors'
TODAY = '${start_of_today}'
AS_OF_TODAY = ['cascade/rhd_care_cascade', 'cascade/rhd_care_cascade_patients', 'cascade/rhd_screening_cascade',
               'cascade/rhd_screening_diagnoses', 'dashboard/rhd_dashboard_registrant_patients',
               'dashboard/rhd_dashboard_registrants', 'dashboard/rhd_dashboard_waitlist',
               'dashboard/rhd_dashboard_waitlist_patients', 'dashboard/rhd_medical_optimisation',
               'dashboard/rhd_medical_optimisation_patients', 'patients/rhd_patients']
RANGE_TO_TODAY = {'dashboard/rhd_dashboard_screening': '${endDate-364d}', 'instance/rhd_instance_kpis': '${endDate-6d}',
                  'encounters/rhd_encounters': '${endDate-12m}', 'inr/inr_monitoring': '${endDate-12m}',
                  'visits/rhd_visits': '${endDate-12m}'}
THIS_MONTH = {'programme/rhd_programme': {'startDate': '${end_of_last_month+1ms}',
                                          'endDate': '${start_of_last_month+2m-1d}'}}


def parameters(path):
    """The descriptor's parameters in declared order, each a dict of its fields."""
    text = path.read_text()
    if '\nparameters:\n' not in text:
        return []
    block = text.split('\nparameters:\n', 1)[1].split('\ndatasets:', 1)[0]
    params = []
    for line in block.splitlines():
        field = re.match(r'\s*(-\s+)?(\w+):\s*"?(.*?)"?\s*$', line)
        if field and field.group(1):
            params.append({})
        if field:
            params[-1][field.group(2)] = field.group(3)
    return params


class ReportTodayDefaults(unittest.TestCase):
    def test_the_end_defaults_to_the_server_today(self):
        for report in AS_OF_TODAY + list(RANGE_TO_TODAY):
            with self.subTest(report=report):
                end = next(p for p in parameters(DESCRIPTORS / f'{report}.yml') if p['key'] == 'endDate')
                self.assertEqual((end.get('required'), end.get('value')), ('false', TODAY))

    def test_the_start_defaults_to_the_range_before_the_end(self):
        for report, value in RANGE_TO_TODAY.items():
            with self.subTest(report=report):
                start = next(p for p in parameters(DESCRIPTORS / f'{report}.yml') if p['key'] == 'startDate')
                self.assertEqual((start.get('required'), start.get('value')), ('false', value))

    def test_the_programme_report_defaults_to_the_server_month(self):
        for report, values in THIS_MONTH.items():
            for key, value in values.items():
                with self.subTest(report=report, parameter=key):
                    param = next(p for p in parameters(DESCRIPTORS / f'{report}.yml') if p['key'] == key)
                    self.assertEqual((param.get('required'), param.get('value')), ('false', value))

    def test_a_default_comes_after_the_parameter_it_refers_to(self):
        for path in sorted(DESCRIPTORS.rglob('*.yml')):
            params = parameters(path)
            keys = [p['key'] for p in params]
            for position, param in enumerate(params):
                refers = re.fullmatch(r'\$\{(\w+)[^}]*\}', param.get('value', ''))
                if refers and refers.group(1) in keys:
                    with self.subTest(report=path.name, parameter=param['key']):
                        self.assertLess(keys.index(refers.group(1)), position)


if __name__ == '__main__':
    unittest.main()
