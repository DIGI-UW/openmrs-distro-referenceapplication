#!/usr/bin/env python3
"""
Checks that the registration form says what its Relationships section is for (AR-239). The section only links this
patient to someone who already has a record (the name box searches existing people and refuses a new name), so
testers mistook it for the place to enter a contact person, which lives in Contact Details. The registration app has
no help text for a section, so the heading and the button say it instead, through the app's translation overrides.

Usage: python3 tests/frontend/registration_relationships_label.py
"""
import json
import pathlib
import unittest

CONFIG = pathlib.Path(__file__).resolve().parents[2] / 'frontend' / 'config-core_demo.json'


def registration():
    return json.loads(CONFIG.read_text())['@openmrs/esm-patient-registration-app']


class RelationshipsSectionSaysWhatItIsFor(unittest.TestCase):
    def test_the_heading_says_the_person_is_already_in_act(self):
        # The app titles a section with t('<id>Section'), so this key renames "3. Relationships".
        self.assertEqual(registration()['Translation overrides']['en']['relationshipsSection'],
                         'Family and caregivers already in ACT')

    def test_the_button_says_it_links_an_existing_person(self):
        self.assertEqual(registration()['Translation overrides']['en']['addRelationshipButtonText'],
                         'Link a person already in ACT')

    def test_the_section_is_still_on_the_form(self):
        self.assertIn('relationships', registration()['sections'])

    def test_the_contact_person_fields_stay_in_contact_details(self):
        # The heading points people elsewhere for the person to call, so those fields must stay there.
        contact = next(s for s in registration()['sectionDefinitions'] if s['id'] == 'contact')
        self.assertIn('phoneOwnerName', contact['fields'])
        self.assertIn('phoneOwnerRelationship', contact['fields'])


if __name__ == '__main__':
    unittest.main()
