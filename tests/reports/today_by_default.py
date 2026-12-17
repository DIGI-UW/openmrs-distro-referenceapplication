#!/usr/bin/env python3
"""
Checks that the reports the ACT app reads "as of now" take today from the server when the request gives no date, so a
browser whose clock is on another day still sees the patients registered today.

It registers a patient at a new test clinic, which ACT Core enrols at the server's time, then asserts that the RHD Patient
List and the Dashboard's registrants list and count them with no endDate, and that an endDate of yesterday leaves them out.
For every report the app calls without a date it also asserts that the report answers and that the rows match those for
today's date in the clinics' time zone (and, for the screening, instance and Reports page reports, the app's default ranges
ending today, and for the programme report the month of today). It pins each default range's first day by seeding records on it and on the day before: an RHD INR Monitoring
encounter, each in its own visit, on the Reports page's first day, on the day before it and today, which the Visits,
Encounters and INR Monitoring reports must list but for the day before; encounters six and seven days ago, of which Instance
KPIs must count the first; and, at a second clinic, registrants enrolled 364 and 365 days ago, of which Dashboard Screening
must count the first.

Usage: python3 tests/reports/today_by_default.py [--base http://localhost/openmrs] [--user admin] [--password ...]
       [--zone Africa/Kampala]
The seeded patients and clinics are left on the stack; run it against a test stack only.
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
                              WAITLIST_PATIENTS, Stack, by, enrol, registrant)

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
PROGRAMME = 'c4a9e2d1-7b3f-4e58-9a16-2f0d8b5c7e31'
REPORTS_PAGE = {
    'RHD Visits Report': ('b2c3d4e5-f6a7-8901-abcd-234567890abc', 'visit_uuid'),
    'RHD Encounters Export': ('d4e5f6a7-b8c9-0123-def0-456789012cde', 'encounter_uuid'),
    'RHD INR Monitoring Export': ('d3a1f2b4-7c8e-4f90-b123-456789abcdef', 'encounter_uuid'),
}
INR_MONITORING_TYPE = 'b4bb88a3-9a04-5142-85bd-bb63c270f632'
RHD_CLINIC_VISIT = 'bf86d5a7-9511-5c11-acb1-8f8718775cd5'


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


def inr_monitoring(stack, patient, clinic, when, *, in_visit=True):
    """An RHD INR Monitoring encounter at `when`, in a visit of its own unless told otherwise; returns (visit, encounter)."""
    body = {'patient': patient, 'encounterType': INR_MONITORING_TYPE, 'location': clinic,
            'encounterDatetime': when.isoformat(timespec='seconds')}
    visit = None
    if in_visit:
        visit = stack.call('POST', '/visit', {
            'patient': patient, 'visitType': RHD_CLINIC_VISIT, 'location': clinic, 'startDatetime': body['encounterDatetime'],
            'stopDatetime': (when + datetime.timedelta(seconds=1)).isoformat(timespec='seconds')})['uuid']
        body['visit'] = visit
    return visit, stack.call('POST', '/encounter', body)['uuid']


def months_before(day, months):
    """The day `months` months before, or that month's last day if it is shorter, as `${endDate-12m}` gives."""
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

    def listed(rows, value=patient, column='patient_uuid'):
        return not isinstance(rows, str) and any(row.get(column) == value for row in rows)

    def same(name, undated, dated, expected):
        if isinstance(undated, str) or canonical(undated) != canonical(dated):
            failures.append(f'{name}: no date gives {undated!r:.200}, not the rows for {expected}')

    registry = rows_or_error(stack, REGISTRY, startDate='1900-01-01')
    if not listed(registry):
        failures.append(f'RHD Patient List with no endDate does not list the patient registered today: {registry!r:.200}')
    if listed(rows_or_error(stack, REGISTRY, startDate='1900-01-01', endDate=yesterday.isoformat())):
        failures.append(f'RHD Patient List with endDate {yesterday} lists the patient registered today')
    same('RHD Patient List', registry, rows_or_error(stack, REGISTRY, startDate='1900-01-01', endDate=today.isoformat()),
         today)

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
        same(name, rows_or_error(stack, report), rows_or_error(stack, report, endDate=today.isoformat()), today)

    def days_ago(days):
        return datetime.datetime.combine(today - datetime.timedelta(days=days), datetime.time(12))

    def encounters_this_week():
        rows = rows_or_error(stack, INSTANCE_KPIS)
        return rows if isinstance(rows, str) else int(rows[0]['encounters'])

    before = encounters_this_week()
    inr_monitoring(stack, patient, clinic, days_ago(6), in_visit=False)
    six = encounters_this_week()
    inr_monitoring(stack, patient, clinic, days_ago(7), in_visit=False)
    seven = encounters_this_week()
    if isinstance(before, str) or (six, seven) != (before + 1, before + 1):
        failures.append(f'RHD Instance KPIs with no dates: encounters {before!r}, then {six!r} with one six days ago and '
                        f'{seven!r} with one seven days ago, expected one more and no more')

    screening_clinic = stack.call('POST', '/location', {'name': f'Today By Default Screening Test Clinic {stamp}'})['uuid']
    for days in (364, 365):
        enrol(stack, registrant(stack, screening_clinic, f'{stamp} enrolled {days} days ago', birthdate='2010-06-01'),
              (today - datetime.timedelta(days=days)).isoformat())
    screening = rows_or_error(stack, SCREENING, cardiacClinic=screening_clinic)
    registered = screening if isinstance(screening, str) else by(screening, 'total').get('Registered')
    if registered != 1:
        failures.append(f'RHD Dashboard Screening with no dates: {registered!r} registered at the screening test clinic, '
                        f'expected 1, the patient enrolled 364 days ago')

    for name, report, days in (('RHD Dashboard Screening', SCREENING, 364), ('RHD Instance KPIs', INSTANCE_KPIS, 6)):
        start = (today - datetime.timedelta(days=days)).isoformat()
        same(name, rows_or_error(stack, report),
             rows_or_error(stack, report, startDate=start, endDate=today.isoformat()), f'{start} to {today}')

    first_day = months_before(today, 12)
    # Midnight rather than noon for today, since an encounter later than now is refused
    seeded = [inr_monitoring(stack, patient, clinic, when) for when in (
        datetime.datetime.combine(first_day, datetime.time(12)), datetime.datetime.combine(today, datetime.time()),
        datetime.datetime.combine(first_day - datetime.timedelta(days=1), datetime.time(12)))]
    for name, (report, column) in REPORTS_PAGE.items():
        undated = rows_or_error(stack, report)
        same(name, undated, rows_or_error(stack, report, startDate=first_day.isoformat(), endDate=today.isoformat()),
             f'{first_day} to {today}')
        first, latest, outside = (visit if column == 'visit_uuid' else encounter for visit, encounter in seeded)
        if not (listed(undated, first, column) and listed(undated, latest, column)) or listed(undated, outside, column):
            failures.append(f'{name} with no dates: lists the records seeded on {first_day} and today '
                            f'{listed(undated, first, column)} and {listed(undated, latest, column)}, and on the day '
                            f'before {listed(undated, outside, column)}; expected True, True and False')

    month_start = today.replace(day=1)
    month_end = months_before(month_start, -1) - datetime.timedelta(days=1)
    same('RHD Programme Report', rows_or_error(stack, PROGRAMME),
         rows_or_error(stack, PROGRAMME, startDate=month_start.isoformat(), endDate=month_end.isoformat()),
         f'{month_start} to {month_end}')

    if failures:
        sys.exit('FAIL\n' + '\n'.join(failures))
    print(f'OK: with no date the reports count the patient registered today, {today} in {args.zone}')


if __name__ == '__main__':
    main()
