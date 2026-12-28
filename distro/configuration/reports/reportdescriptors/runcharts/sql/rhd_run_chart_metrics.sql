-- =============================================================================
-- RHD Run Chart Metrics
-- ACT 2.0's runchart_record metrics (scheduled_record_calcs.py create_clinic_daily_record) as of every point of a range, in one pass,
-- except interventions_completed, which counts the procedures done in each point's period (AR-218).
-- For each point: one row per clinic, a patient counting at both their clinics, and one row with no clinic_uuid counting each patient once,
-- of zeros when nobody is registered by the point, so ACT Core can refuse a report that leaves a point out.
-- Parameters: @startDate and @endDate, and @points (day, week or month).
-- A point is the figure as of the last day of its period, the last point as of the end date: the end, then a day back,
-- or the Sunday before, or the last day of the month before, while the day is not before the start. Any other @points
-- value gives the end date's point alone. At most 1001 points, the end and 1000 steps back: MariaDB's
-- max_recursive_iterations (1000) ends the recursion there with a warning the report does not surface, so a longer
-- range loses its earliest points without an error. ACT Core checks the range and the points value before asking.
-- Adherence is not counted here: bpg_patient_ids lists the active patients on an in-force BPG regimen as of the point,
-- active_registrants_on_bpg counts them (so a cut-short list can be told from a whole one), and ACT Core replays each
-- one's dose history to that day.
-- =============================================================================
WITH RECURSIVE point AS (
    SELECT DATE(@endDate) AS d
    UNION ALL
    SELECT CASE @points
               WHEN 'day' THEN d - INTERVAL 1 DAY
               WHEN 'week' THEN d - INTERVAL (WEEKDAY(d) + 1) DAY
               WHEN 'month' THEN LAST_DAY(d - INTERVAL 1 MONTH)
           END
    FROM point
    WHERE CASE @points
               WHEN 'day' THEN d - INTERVAL 1 DAY
               WHEN 'week' THEN d - INTERVAL (WEEKDAY(d) + 1) DAY
               WHEN 'month' THEN LAST_DAY(d - INTERVAL 1 MONTH)
           END >= DATE(@startDate)
),
-- Each RHD Registry enrolment with the one after it, so the latest by a day is the one the next is after
enrolment AS (
    SELECT pp.patient_id, pp.date_enrolled, pp.date_completed,
           LEAD(pp.date_enrolled) OVER (PARTITION BY pp.patient_id ORDER BY pp.date_enrolled, pp.patient_program_id) AS next_enrolled
    FROM patient_program pp
    JOIN program pr ON pr.program_id = pp.program_id AND pr.uuid = '7d73e143-a550-5a9d-aecd-dd771add098d'
    WHERE pp.voided = 0
),
-- The latest enrolment by each point, and whether it is open then; not dead on the point, as the care cascade counts
registrant AS (
    SELECT pt.d, e.patient_id, (e.date_completed IS NULL OR DATE(e.date_completed) > pt.d) AS active
    FROM point pt
    JOIN enrolment e ON DATE(e.date_enrolled) <= pt.d AND (e.next_enrolled IS NULL OR DATE(e.next_enrolled) > pt.d)
    JOIN person p ON p.person_id = e.patient_id AND p.voided = 0
     AND NOT (p.dead = 1 AND (p.death_date IS NULL OR DATE(p.death_date) <= pt.d))
),
clinic_patient AS (
    SELECT DISTINCT r.d, l.uuid AS clinic_uuid, r.patient_id
    FROM registrant r
    JOIN person_attribute pa ON pa.person_id = r.patient_id AND pa.voided = 0
     AND pa.person_attribute_type_id IN (SELECT person_attribute_type_id FROM person_attribute_type
                                          WHERE uuid IN ('fe261119-2911-5b36-be40-8f9827826987',
                                                         '695f2990-236f-5d7c-b8aa-ddbdb22400f4'))
    JOIN location l ON l.location_id = pa.value
    UNION ALL
    SELECT r.d, NULL, r.patient_id FROM registrant r
),
-- Each Diagnosis group with a Category, not answered inactive or secondary
-- The latest is the one saved last, by the newest date_created of the group and its answers, as the chart ranks it
diagnosis_saved AS (
    SELECT g.person_id, g.obs_id, g.uuid, g.obs_datetime,
           GREATEST(g.date_created, (SELECT MAX(m.date_created) FROM obs m WHERE m.obs_group_id = g.obs_id AND m.voided = 0)) AS saved_at
    FROM obs g
    WHERE g.voided = 0
      AND g.concept_id = (SELECT concept_id FROM concept WHERE uuid = '594b4495-36dc-52a6-9810-15a9e2e2dcb9')
      AND EXISTS (SELECT 1 FROM obs has_cat WHERE has_cat.obs_group_id = g.obs_id AND has_cat.voided = 0
                  AND has_cat.concept_id = (SELECT concept_id FROM concept WHERE uuid = '1a5aa050-661d-5e89-95d7-c1eba476df22'))
      AND NOT EXISTS (
          SELECT 1 FROM obs x
          WHERE x.obs_group_id = g.obs_id AND x.voided = 0
            AND ((x.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'b1b5d279-8013-5ae4-83a7-0f2bd9bc8457')
                  AND x.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'))
              OR (x.concept_id = (SELECT concept_id FROM concept WHERE uuid = '97c025b2-f42c-5c53-8aaa-0506c8dd3774')
                  AND x.value_coded = (SELECT concept_id FROM concept WHERE uuid = 'af45fb2a-ed18-5beb-935e-8e4d92df2dac'))))
),
-- Each with the earliest date of those ranked above it, which ends the days it is the latest by
diagnosis_group AS (
    SELECT g.person_id, g.obs_id, g.obs_datetime,
           MIN(g.obs_datetime) OVER (PARTITION BY g.person_id ORDER BY g.saved_at, g.obs_datetime, g.uuid
                                     ROWS BETWEEN 1 FOLLOWING AND UNBOUNDED FOLLOWING) AS next_datetime
    FROM diagnosis_saved g
),
-- Each active patient whose latest diagnosis by the point has the RHD category, as the care cascade takes it
rhd AS (
    SELECT r.d, r.patient_id
    FROM registrant r
    JOIN diagnosis_group dg ON dg.person_id = r.patient_id
     AND dg.obs_datetime < DATE_ADD(r.d, INTERVAL 1 DAY)
     AND (dg.next_datetime IS NULL OR dg.next_datetime >= DATE_ADD(r.d, INTERVAL 1 DAY))
    JOIN obs cat ON cat.obs_group_id = dg.obs_id AND cat.voided = 0
     AND cat.concept_id = (SELECT concept_id FROM concept WHERE uuid = '1a5aa050-661d-5e89-95d7-c1eba476df22')
     AND cat.value_coded = (SELECT concept_id FROM concept WHERE uuid = '4e529463-2036-5327-ad69-7cbd39df86a1')
    WHERE r.active
),
-- Each regimen answer with the one after it, so the latest consultation recording one by a point is known. An answer
-- is dated by its consultation's Date of Consultation Visit, else the day it was saved, and ordered by that day, then
-- the time it was saved (AR-272)
sap_dated AS (
    SELECT o.person_id, o.encounter_id, o.obs_datetime, o.obs_id,
           DATE(COALESCE((SELECT MAX(o_cd.value_datetime) FROM obs o_cd
                     WHERE o_cd.encounter_id = o.encounter_id AND o_cd.voided = 0
                       AND o_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                    o.obs_datetime)) AS sap_day
    FROM obs o
    WHERE o.voided = 0 AND o.value_coded IS NOT NULL
      AND o.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
),
sap_obs AS (
    SELECT s.person_id, s.encounter_id, s.sap_day,
           LEAD(s.sap_day) OVER (PARTITION BY s.person_id ORDER BY s.sap_day, s.obs_datetime, s.obs_id) AS next_day
    FROM sap_dated s
),
sap_encounter AS (
    SELECT r.d, r.patient_id, s.encounter_id
    FROM rhd r
    JOIN sap_obs s ON s.person_id = r.patient_id
     AND s.sap_day <= r.d
     AND (s.next_day IS NULL OR s.next_day > r.d)
),
-- The regimens in that consultation without a Date Stopped, as the care cascade reads them
sap_in_force AS (
    SELECT s.d, s.patient_id AS person_id, ans.uuid AS regimen_uuid
    FROM sap_encounter s
    JOIN obs o ON o.person_id = s.patient_id AND o.encounter_id = s.encounter_id AND o.voided = 0 AND o.value_coded IS NOT NULL
     AND o.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
    JOIN concept ans ON ans.concept_id = o.value_coded
    WHERE NOT EXISTS (SELECT 1 FROM obs st WHERE st.obs_group_id = o.obs_group_id AND st.voided = 0
                        AND st.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'd75edc42-3213-5a06-9228-4e5735b9594b'))
),
-- Each patient's regimens as of each point, once: whether any is prophylaxis, and whether any is BPG
regimen AS (
    SELECT d, person_id,
           MAX(regimen_uuid IN ('50be4b26-6c5b-5aaa-9254-3bfd313b4522','2f3ee632-dd14-51b0-a4ec-de10e7958019',
                                '91230c88-6a90-5d45-af50-fa6155fe5dd7','b9884219-358a-594b-94f5-f8a8863a25f3',
                                'f2e06eb2-5c25-5e53-9e01-246112d05976','fb8b6676-689b-5daa-83f7-1456210c587f',
                                'f6f25d63-bd1a-51cb-9596-e74a19759429','1af922b8-acee-56c8-b184-eaef4e58e23a')) AS prescribed,
           MAX(regimen_uuid IN ('50be4b26-6c5b-5aaa-9254-3bfd313b4522','2f3ee632-dd14-51b0-a4ec-de10e7958019',
                                '91230c88-6a90-5d45-af50-fa6155fe5dd7')) AS on_bpg
    FROM sap_in_force
    GROUP BY d, person_id
),
-- Each interventional recommendation a consultation records, as rhd_medical_optimisation.sql counts it; a Procedure
-- Type of None records that none is recommended
recommendation_group AS (
    SELECT g.encounter_id, g.obs_id, proc.value_coded AS procedure_concept
    FROM obs g
    -- The recommended procedure is the group's member with the group's concept
    LEFT JOIN obs proc ON proc.obs_group_id = g.obs_id AND proc.voided = 0 AND proc.concept_id = g.concept_id
    WHERE g.voided = 0 AND g.obs_group_id IS NULL
      AND g.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'ce93d393-1df5-587f-bf11-c373eac2ccf4')
      AND NOT EXISTS (SELECT 1 FROM obs typ
                      WHERE typ.obs_group_id = g.obs_id AND typ.voided = 0
                        AND typ.concept_id = (SELECT concept_id FROM concept WHERE uuid = '3a576b80-744a-59ee-9515-d9fdca06f3d7')
                        AND typ.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'))
),
-- Each consultation dated by its Date of Consultation Visit, else the day it was saved (AR-271), whether an echo fell
-- in the 13 months to that day, by the echo's Date of Echocardiogram, else the day it was saved (AR-272), and whether
-- it records an interventional recommendation, which do not depend on the point
consultation_dated AS (
    SELECT e.encounter_id, e.patient_id, e.encounter_datetime,
           DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                     WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                       AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                    e.encounter_datetime)) AS consultation_day,
           EXISTS (SELECT 1 FROM recommendation_group rg WHERE rg.encounter_id = e.encounter_id) AS with_recommendation
    FROM encounter e
    WHERE e.voided = 0
      AND e.encounter_type = (SELECT encounter_type_id FROM encounter_type WHERE uuid = 'c2503561-c00d-5460-8157-43d594472b4a')
),
-- Each with the one after it by that day, then the time it was saved, then its id, so the latest by a point is known
consultation_encounter AS (
    SELECT c.encounter_id, c.patient_id, c.encounter_datetime, c.consultation_day,
           LEAD(c.consultation_day) OVER (PARTITION BY c.patient_id
                                          ORDER BY c.consultation_day, c.encounter_datetime, c.encounter_id) AS next_day,
           EXISTS (SELECT 1 FROM encounter echo
                   JOIN encounter_type et ON et.encounter_type_id = echo.encounter_type AND et.uuid = '730f5ec2-7102-55d0-8602-2d792844f245'
                   WHERE echo.patient_id = c.patient_id AND echo.voided = 0
                     AND DATE(COALESCE((SELECT MAX(echo_cd.value_datetime) FROM obs echo_cd
                               WHERE echo_cd.encounter_id = echo.encounter_id AND echo_cd.voided = 0
                                 AND echo_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = '911be530-9457-54be-8515-4bbcdb832ccb')),
                              echo.encounter_datetime))
                         BETWEEN DATE_SUB(c.consultation_day, INTERVAL 394 DAY) AND c.consultation_day) AS with_echo,
           c.with_recommendation
    FROM consultation_dated c
),
-- The active patients' consultations each point counts: those in the 365 days to it, and the latest by it, by the
-- consultation's day (AR-272)
all_consultation AS (
    SELECT r.d, c.encounter_id, c.patient_id, c.consultation_day, c.with_echo, c.with_recommendation,
           (c.next_day IS NULL OR c.next_day > r.d) AS latest
    FROM registrant r
    JOIN consultation_encounter c ON c.patient_id = r.patient_id AND c.consultation_day <= r.d
    WHERE r.active
      AND (c.consultation_day >= DATE_SUB(r.d, INTERVAL 365 DAY)
           OR c.next_day IS NULL OR c.next_day > r.d)
),
-- Procedures done in the period to each point: each surgery or catheterization recorded on Procedures and Outcomes,
-- by its Date of Procedure (else its encounter's day), after the point before and by the point, for a patient
-- enrolled in the registry by the point, whether or not a recommendation preceded it and whether or not the patient
-- is still active or alive. A flow per period, where the other counts are stocks as of the point; the column keeps
-- ACT 2.0's name interventions_completed, which ACT Core and the app read, though it counted completed
-- recommendations on latest consultations there (AR-218).
procedure_done AS (
    SELECT pt.d, pd_e.patient_id, pd.obs_id
    FROM point pt
    -- The procedure is the member of the Surgery Type or Catheterization Type group that holds the group's concept
    JOIN obs pd ON pd.voided = 0 AND pd.value_coded IS NOT NULL
     AND pd.concept_id IN ((SELECT concept_id FROM concept WHERE uuid = '46f4af80-b783-59f4-beb1-81144ccf3084'),
                           (SELECT concept_id FROM concept WHERE uuid = 'bb4a77ee-836a-57e7-a262-632fa22288d2'))
    JOIN encounter pd_e ON pd_e.encounter_id = pd.encounter_id AND pd_e.voided = 0
    LEFT JOIN obs pd_d ON pd_d.encounter_id = pd_e.encounter_id AND pd_d.voided = 0
     AND pd_d.concept_id = (SELECT concept_id FROM concept WHERE uuid = '6cbb5176-144a-576b-9b3d-c9e9d6bc5f5a')
    WHERE DATE(COALESCE(pd_d.value_datetime, pd_e.encounter_datetime)) <= pt.d
      AND DATE(COALESCE(pd_d.value_datetime, pd_e.encounter_datetime)) > CASE @points
              WHEN 'week' THEN pt.d - INTERVAL (WEEKDAY(pt.d) + 1) DAY
              WHEN 'month' THEN LAST_DAY(pt.d - INTERVAL 1 MONTH)
              ELSE pt.d - INTERVAL 1 DAY
          END
      AND EXISTS (SELECT 1 FROM patient_program pp
                  JOIN program pr ON pr.program_id = pp.program_id AND pr.uuid = '7d73e143-a550-5a9d-aecd-dd771add098d'
                  WHERE pp.patient_id = pd_e.patient_id AND pp.voided = 0 AND DATE(pp.date_enrolled) <= pt.d)
),
-- Those procedures by clinic, a patient's counting at both their clinics, and once in the all-clinics row
procedure_clinic AS (
    SELECT p.d, l.uuid AS clinic_uuid, COUNT(*) AS done
    FROM procedure_done p
    JOIN person_attribute pa ON pa.person_id = p.patient_id AND pa.voided = 0
     AND pa.person_attribute_type_id IN (SELECT person_attribute_type_id FROM person_attribute_type
                                          WHERE uuid IN ('fe261119-2911-5b36-be40-8f9827826987',
                                                         '695f2990-236f-5d7c-b8aa-ddbdb22400f4'))
    JOIN location l ON l.location_id = pa.value
    GROUP BY p.d, l.uuid
    UNION ALL
    SELECT d, NULL, COUNT(*) FROM procedure_done GROUP BY d
),
-- The consultations in the 365 days to each point
consultation AS (
    SELECT c.d, c.patient_id, c.with_echo, c.with_recommendation
    FROM all_consultation c
    WHERE c.consultation_day >= DATE_SUB(c.d, INTERVAL 365 DAY)
),
-- The active patients seen in the 210 days to each point: a consultation (by its Date of Consultation Visit), a BPG injection, or an oral adherence
-- entry (an Oral Adherence record with an estimate, by its Estimate Date, else its encounter's day) in them, as the
-- Dashboard's Retained in care counts a consultation or a prophylaxis dose ACT Core knows of (AR-220)
seen AS (
    SELECT DISTINCT r.d, r.patient_id
    FROM registrant r
    JOIN consultation_encounter c ON c.patient_id = r.patient_id
     AND c.consultation_day >= DATE_SUB(r.d, INTERVAL 210 DAY) AND c.consultation_day <= r.d
    WHERE r.active
    UNION
    SELECT DISTINCT r.d, r.patient_id
    FROM registrant r
    JOIN obs dt ON dt.person_id = r.patient_id AND dt.voided = 0
     AND dt.concept_id = (SELECT concept_id FROM concept WHERE uuid = '183fb30e-b861-5b7c-806f-7118a40f2b51')
     AND dt.value_datetime >= DATE_SUB(r.d, INTERVAL 210 DAY) AND dt.value_datetime < DATE_ADD(r.d, INTERVAL 1 DAY)
    WHERE r.active
    UNION
    SELECT DISTINCT r.d, r.patient_id
    FROM registrant r
    JOIN obs est ON est.person_id = r.patient_id AND est.voided = 0
     AND est.concept_id = (SELECT concept_id FROM concept WHERE uuid = '8edff8dc-4af6-5d0f-bf1d-8e349c7a1b15')
    JOIN encounter oe ON oe.encounter_id = est.encounter_id AND oe.voided = 0
    LEFT JOIN obs od ON od.encounter_id = oe.encounter_id AND od.voided = 0
     AND od.concept_id = (SELECT concept_id FROM concept WHERE uuid = '99512ab5-208e-5c37-8f7b-8f72abe2a0db')
    WHERE r.active
      AND COALESCE(od.value_datetime, oe.encounter_datetime) >= DATE_SUB(r.d, INTERVAL 210 DAY)
      AND COALESCE(od.value_datetime, oe.encounter_datetime) < DATE_ADD(r.d, INTERVAL 1 DAY)
),
-- Each registrant's measures as of each point
measure AS (
    SELECT r.d, r.patient_id, r.active,
           (rh.patient_id IS NOT NULL) AS rhd,
           (sn.patient_id IS NOT NULL) AS seen,
           COALESCE(rg.prescribed, 0) AS prescribed,
           COALESCE(rg.on_bpg, 0) AS on_bpg
    FROM registrant r
    LEFT JOIN rhd rh ON rh.d = r.d AND rh.patient_id = r.patient_id
    LEFT JOIN seen sn ON sn.d = r.d AND sn.patient_id = r.patient_id
    LEFT JOIN regimen rg ON rg.d = r.d AND rg.person_id = r.patient_id
),
visits AS (
    SELECT d, patient_id, COUNT(*) AS total, SUM(with_echo) AS with_echo, SUM(with_recommendation) AS with_recommendation
    FROM consultation GROUP BY d, patient_id
)
SELECT cp.d                                     AS point_date,
       cp.clinic_uuid,
       COUNT(*)                                AS total_registrants,
       SUM(m.active)                           AS active_registrants,
       -- The active patients with the RHD category, which prescribed and adherent are shares of, as on the care cascade
       SUM(m.rhd)                              AS active_registrants_rhd,
       SUM(m.seen)                             AS active_registrants_seen_last_7_months,
       SUM(m.prescribed)                       AS active_registrants_prescribed_prophylaxis,
       COALESCE(SUM(v.total), 0)               AS consultation_visit_total,
       COALESCE(SUM(v.with_echo), 0)           AS consultation_visits_with_echocardiogram_resulted,
       COALESCE(SUM(v.with_recommendation), 0) AS consultation_visits_with_intervention,
       COALESCE(MAX(pc.done), 0)               AS interventions_completed,
       SUM(m.on_bpg)                           AS active_registrants_on_bpg,
       GROUP_CONCAT(DISTINCT CASE WHEN m.on_bpg THEN m.patient_id END ORDER BY m.patient_id SEPARATOR ',') AS bpg_patient_ids
FROM clinic_patient cp
JOIN measure m ON m.d = cp.d AND m.patient_id = cp.patient_id
LEFT JOIN visits v ON v.d = cp.d AND v.patient_id = cp.patient_id
LEFT JOIN procedure_clinic pc ON pc.d = cp.d AND pc.clinic_uuid <=> cp.clinic_uuid
GROUP BY cp.d, cp.clinic_uuid
UNION ALL
-- A point with nobody registered still gets its all-clinics row, of zeros
SELECT pt.d, NULL, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, NULL
FROM point pt
WHERE NOT EXISTS (SELECT 1 FROM registrant r WHERE r.d = pt.d)
ORDER BY point_date, clinic_uuid
