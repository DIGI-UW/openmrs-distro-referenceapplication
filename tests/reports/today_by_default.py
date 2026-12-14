#!/usr/bin/env python3
"""
Checks that the reports the ACT app reads "as of now" take today from the server when the request gives no date, so a
browser whose clock is on another day still sees the patients registered today.

It registers a patient at a new test clinic, which ACT Core enrols at the server's time, then asserts that the RHD Patient
List and the Dashboard's registrants list and count them with no endDate, and that an endDate of yesterday leaves them out.
For every report the app calls without a date it also asserts that the rows match those for today's date in the clinics'
time zone (and, for the screening, instance and Reports page reports, the app's default ranges ending today).

Usage: python3 tests/reports/today_by_default.py [--base http://localhost/openmrs] [--user admin] [--password ...]
       [--zone Africa/Kampala]
The seeded patient and clinic are left on the stack; run it against a test stack only.
"""
import argparse
import datetime
import json
import sys
import urllib.error
import urllib.parse
import urllib.request
from zoneinfo import ZoneInfo

from dashboard_totals import (CASCADE, CASCADE_PATIENTS, OPTIMISATION, OPTIMISATION_PATIENTS, REGISTRANT_PATIENTS,
                              REGISTRANTS, REGISTRY, SCREENING, SCREENING_CASCADE, SCREENING_DIAGNOSES, WAITLIST,
                              WAITLIST_PATIENTS, Stack, registrant)

AS_OF_NOW = {
    'RHD Dashboard Registrants': REGISTRANTS,
    'RHD Dashboard Registrant Patients': REGISTRANT_PATIENTS,
    'RHD Dashboard Waitlist': WAITLIST,
    'RHD Dashboard Waitlist Patients': WAITLIST_PATIENTS,
    'RHD Medical Optimisation': OPTIMISATION,
    'RHD Medical Optimisation Patients': OPTIMISATION_PATIENTS,
    'RHD Care Cascade': CASCADE,
    'RHD Care Cascade Patients': CASCADE_PATIENTS,
    'RHD Screening Cascade': SCREENING_CASCADE,
    'RHD Screening Diagnoses': SCREENING_DIAGNOSES,
}
INSTANCE_KPIS = '6494be01-b4ae-46af-8d7f-058a2f95c115'
REPORTS_PAGE = {
    'RHD Visits Report': 'b2c3d4e5-f6a7-8901-abcd-234567890abc',
    'RHD Encounters Export': 'd4e5f6a7-b8c9-0123-def0-456789012cde',
    'RHD INR Monitoring Export': 'd3a1f2b4-7c8e-4f90-b123-456789abcdef',
}


def rows_or_error(stack, report, **params):
    """The report's rows, or the server's error as a string, so one refused report does not hide the others."""
    request = urllib.request.Request(
        f"{stack.base}/reportingrest/reportdata/{report}?{urllib.parse.urlencode(params)}",
        headers={'Authorization': stack.auth},
    )
    try:
        with urllib.request.urlopen(request, timeout=300) as response:
            return json.loads(response.read())['dataSets'][0]['rows']
    except urllib.error.HTTPError as error:
        return f'HTTP {error.code}: {error.read().decode()[:200]}'


def canonical(rows):
    # The visits report joins a visit's encounter types in time order, which leaves the order of a tie to MySQL.
    def held(row):
        types = row.get('encounter_types')
        return {**row, 'encounter_types': sorted(types.split('; '))} if isinstance(types, str) else row

    return rows if isinstance(rows, str) else sorted(json.dumps(held(row), sort_keys=True, default=str) for row in rows)


def months_before(day, months):
    """The day `months` months before, on the month's last day where it has no such day, as MySQL's DATE_SUB."""
    month = day.year * 12 + day.month - 1 - months
    year, month = divmod(month, 12)
    following = datetime.date(year + (month + 1) // 12, (month + 1) % 12 + 1, 1)
    return datetime.date(year, month + 1, min(day.day, (following - datetime.timedelta(days=1)).day))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--base', default='http://localhost/openmrs')
    parser.add_argument('--user', default='admin')
    parser.add_argument('--password', default='Admin123')
    parser.add_argument('--zone', default='Africa/Kampala')
    args = parser.parse_args()
    stack = Stack(args.base, args.user, args.password)
    today = datetime.datetime.now(ZoneInfo(args.zone)).date()
    yesterday = today - datetime.timedelta(days=1)
    stamp = datetime.datetime.now().strftime('%Y%m%d%H%M%S')
    failures = []

    clinic = stack.call('POST', '/location', {'name': f'Today By Default Test Clinic {stamp}'})['uuid']
    patient = registrant(stack, clinic, f'{stamp} today by default', birthdate='2010-06-01')

    def listed(rows):
        return not isinstance(rows, str) and any(row.get('patient_uuid') == patient for row in rows)

    registry = rows_or_error(stack, REGISTRY, startDate='1900-01-01')
    if not listed(registry):
        failures.append(f'RHD Patient List with no endDate does not list the patient registered today: {registry!r:.200}')
    if listed(rows_or_error(stack, REGISTRY, startDate='1900-01-01', endDate=yesterday.isoformat())):
        failures.append(f'RHD Patient List with endDate {yesterday} lists the patient registered today')
    if canonical(registry) != canonical(rows_or_error(stack, REGISTRY, startDate='1900-01-01', endDate=today.isoformat())):
        failures.append(f'RHD Patient List: no endDate gives {registry!r:.200}, not the rows for {today}')

    def active_at_clinic(**dates):
        rows = rows_or_error(stack, REGISTRANTS, cardiacClinic=clinic, **dates)
        if isinstance(rows, str):
            return rows
        return sum(int(row.get('patients') or 0) for row in rows
                   if row.get('breakdown') == 'status' and row.get('label') == 'Active')

    active = active_at_clinic()
    if active != 1:
        failures.append(f'RHD Dashboard Registrants with no endDate: Active at the test clinic is {active!r}, expected 1')
    if active_at_clinic(endDate=yesterday.isoformat()) != 0:
        failures.append(f'RHD Dashboard Registrants with endDate {yesterday}: the patient registered today is counted')

    for name, report in AS_OF_NOW.items():
        undated, dated = rows_or_error(stack, report), rows_or_error(stack, report, endDate=today.isoformat())
        if canonical(undated) != canonical(dated):
            failures.append(f'{name}: no endDate gives {undated!r:.200}, not the rows for {today}')

    for name, report, days in (('RHD Dashboard Screening', SCREENING, 364), ('RHD Instance KPIs', INSTANCE_KPIS, 6)):
        start = (today - datetime.timedelta(days=days)).isoformat()
        undated = rows_or_error(stack, report)
        dated = rows_or_error(stack, report, startDate=start, endDate=today.isoformat())
        if canonical(undated) != canonical(dated):
            failures.append(f'{name}: no dates gives {undated!r:.200}, not the rows for {start} to {today}')

    for name, report in REPORTS_PAGE.items():
        start = months_before(today, 12).isoformat()
        undated = rows_or_error(stack, report)
        dated = rows_or_error(stack, report, startDate=start, endDate=today.isoformat())
        if canonical(undated) != canonical(dated):
            failures.append(f'{name}: no dates gives {undated!r:.200}, not the rows for {start} to {today}')

    if failures:
        sys.exit('FAIL\n' + '\n'.join(failures))
    print(f'OK: with no date the reports count the patient registered today, {today} in {args.zone}')


if __name__ == '__main__':
    main()
