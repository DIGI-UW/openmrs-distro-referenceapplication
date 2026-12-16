#!/usr/bin/env python3
"""
Checks that registration in frontend/config-core_demo.json always asks for the patient's name (AR-238): the
"Patient's Name is Known?" switch is off, so the registration app shows the First Name and Family Name fields as
required, a patient can't be saved without them, and the message under an empty one names the field by its label.
Registry patients come from screening or referral with a known name; AR-81 took anonymous registration off the menu
and this takes it off the form.

Usage: python3 tests/frontend/registration_name_required.py
"""
import json
import pathlib
import unittest

CONFIG = pathlib.Path(__file__).resolve().parents[2] / 'frontend' / 'config-core_demo.json'


def registration():
    return json.loads(CONFIG.read_text())['@openmrs/esm-patient-registration-app']


class RegistrationAlwaysAsksForTheName(unittest.TestCase):
    def test_the_name_known_switch_is_off(self):
        self.assertIs(registration()['fieldConfigurations']['name']['allowUnidentifiedPatients'], False)

    def test_a_missing_name_is_named_by_its_field_label(self):
        # The app's own messages say "Given name" and "Family name"; the fields are labelled First Name and Family Name.
        overrides = registration()['Translation overrides']['en']
        self.assertEqual(overrides['givenNameRequired'], 'First Name is required')
        self.assertEqual(overrides['familyNameRequired'], 'Family Name is required')

    def test_the_list_of_fields_with_errors_names_each_by_its_label(self):
        # The app lists each invalid field as t(`${field}LabelText`, field) and has no such text for these (AR-261).
        overrides = registration()['Translation overrides']['en']
        self.assertEqual(overrides['birthdateLabelText'], 'Date of birth')
        self.assertEqual(overrides['yearsEstimatedLabelText'], 'Estimated age in years')
        self.assertEqual(overrides['relationshipsLabelText'], overrides['relationshipsSection'])

    def test_demographics_stays_the_first_section(self):
        # The name fields are in the app's own demographics section; it has to stay for them to show.
        self.assertEqual(registration()['sections'][0], 'demographics')


if __name__ == '__main__':
    unittest.main()
