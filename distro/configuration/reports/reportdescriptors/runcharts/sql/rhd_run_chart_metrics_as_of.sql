-- =============================================================================
-- RHD Run Chart Metrics (as of a date)
-- ACT 2.0's runchart_record metrics (scheduled_record_calcs.py create_clinic_daily_record), as of the end date.
-- One row per clinic, a patient counting at both their clinics, and one row with no clinic_uuid counting each patient once.
-- Parameters: @endDate, and @points (day, week or month) for the period interventions_completed counts procedures in
-- The single-date form of rhd_run_chart_metrics.sql, which gives every point of a range in one pass: the run charts read
-- that one, and tests/reports/run_chart_points.py checks the two agree. active_registrants_on_bpg counts the patients the
-- one-pass row lists in bpg_patient_ids; active_registrants_adherent reads ACT Core's adherence rows as of its last run.
-- =============================================================================
WITH registrant AS (
    -- The latest RHD Registry enrolment by the end date, and whether it is open then
    SELECT pp.patient_id, (pp.date_completed IS NULL OR DATE(pp.date_completed) > DATE(@endDate)) AS active
    FROM patient_program pp
    JOIN program pr ON pr.program_id = pp.program_id AND pr.uuid = '7d73e143-a550-5a9d-aecd-dd771add098d'
    -- Not dead on the end date, as the care cascade counts
    JOIN person p ON p.person_id = pp.patient_id AND p.voided = 0
     AND NOT (p.dead = 1 AND (p.death_date IS NULL OR DATE(p.death_date) <= DATE(@endDate)))
    WHERE pp.voided = 0
      AND DATE(pp.date_enrolled) <= DATE(@endDate)
      AND NOT EXISTS (
          SELECT 1 FROM patient_program later
          WHERE later.patient_id = pp.patient_id AND later.program_id = pp.program_id AND later.voided = 0
            AND DATE(later.date_enrolled) <= DATE(@endDate)
            AND (later.date_enrolled > pp.date_enrolled
                 OR (later.date_enrolled = pp.date_enrolled AND later.patient_program_id > pp.patient_program_id))
      )
),
clinic_patient AS (
    SELECT DISTINCT l.uuid AS clinic_uuid, r.patient_id
    FROM registrant r
    JOIN person_attribute pa ON pa.person_id = r.patient_id AND pa.voided = 0
     AND pa.person_attribute_type_id IN (SELECT person_attribute_type_id FROM person_attribute_type
                                          WHERE uuid IN ('fe261119-2911-5b36-be40-8f9827826987',
                                                         '695f2990-236f-5d7c-b8aa-ddbdb22400f4'))
    JOIN location l ON l.location_id = pa.value
    UNION ALL
    SELECT NULL, r.patient_id FROM registrant r
),
-- Each active patient's latest Diagnosis group with a Category, not answered inactive or secondary, as the care cascade takes it
-- The latest is the one saved last, by the newest date_created of the group and its answers, as the chart ranks it
diagnosis AS (
    SELECT g.person_id, g.obs_id, g.uuid, g.obs_datetime,
           GREATEST(g.date_created, (SELECT MAX(m.date_created) FROM obs m WHERE m.obs_group_id = g.obs_id AND m.voided = 0)) AS saved_at
    FROM obs g
    JOIN registrant r ON r.patient_id = g.person_id AND r.active
    WHERE g.voided = 0 AND g.obs_datetime < DATE_ADD(DATE(@endDate), INTERVAL 1 DAY)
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
rhd AS (
    SELECT d.person_id AS patient_id FROM diagnosis d
    JOIN obs cat ON cat.obs_group_id = d.obs_id AND cat.voided = 0
     AND cat.concept_id = (SELECT concept_id FROM concept WHERE uuid = '1a5aa050-661d-5e89-95d7-c1eba476df22')
     AND cat.value_coded = (SELECT concept_id FROM concept WHERE uuid = '4e529463-2036-5327-ad69-7cbd39df86a1')
    WHERE NOT EXISTS (SELECT 1 FROM diagnosis later
                      WHERE later.person_id = d.person_id
                        AND (later.saved_at, later.obs_datetime, later.uuid) > (d.saved_at, d.obs_datetime, d.uuid))
),
-- The regimens in the latest consultation recording one, without a Date Stopped, as the care cascade reads them
sap_encounter AS (
    SELECT s.person_id,
           SUBSTRING_INDEX(GROUP_CONCAT(s.encounter_id ORDER BY s.sap_day DESC, s.obs_datetime DESC, s.obs_id DESC), ',', 1) AS encounter_id
    FROM (
        -- Each answer dated by its consultation's Date of Consultation Visit, else the day it was saved (AR-272)
        SELECT o.person_id, o.encounter_id, o.obs_datetime, o.obs_id,
               DATE(COALESCE((SELECT MAX(o_cd.value_datetime) FROM obs o_cd
                         WHERE o_cd.encounter_id = o.encounter_id AND o_cd.voided = 0
                           AND o_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                        o.obs_datetime)) AS sap_day
        FROM obs o
        JOIN rhd r ON r.patient_id = o.person_id
        WHERE o.voided = 0 AND o.value_coded IS NOT NULL
          AND o.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
    ) s
    WHERE s.sap_day <= DATE(@endDate)
    GROUP BY s.person_id
),
sap_in_force AS (
    SELECT o.person_id, ans.uuid AS regimen_uuid
    FROM sap_encounter s
    JOIN obs o ON o.person_id = s.person_id AND o.encounter_id = s.encounter_id AND o.voided = 0 AND o.value_coded IS NOT NULL
     AND o.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
    JOIN concept ans ON ans.concept_id = o.value_coded
    WHERE NOT EXISTS (SELECT 1 FROM obs st WHERE st.obs_group_id = o.obs_group_id AND st.voided = 0
                        AND st.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'd75edc42-3213-5a06-9228-4e5735b9594b'))
),
prescribed AS (
    SELECT DISTINCT person_id FROM sap_in_force
    WHERE regimen_uuid IN ('50be4b26-6c5b-5aaa-9254-3bfd313b4522','2f3ee632-dd14-51b0-a4ec-de10e7958019',
                           '91230c88-6a90-5d45-af50-fa6155fe5dd7','b9884219-358a-594b-94f5-f8a8863a25f3',
                           'f2e06eb2-5c25-5e53-9e01-246112d05976','fb8b6676-689b-5daa-83f7-1456210c587f',
                           'f6f25d63-bd1a-51cb-9596-e74a19759429','1af922b8-acee-56c8-b184-eaef4e58e23a')
),
bpg AS (
    SELECT DISTINCT person_id FROM sap_in_force
    WHERE regimen_uuid IN ('50be4b26-6c5b-5aaa-9254-3bfd313b4522','2f3ee632-dd14-51b0-a4ec-de10e7958019',
                           '91230c88-6a90-5d45-af50-fa6155fe5dd7')
),
-- Every consultation by the end date of the active patients, dated by its Date of Consultation Visit, else the day it
-- was saved
consultation_dated AS (
    SELECT c.* FROM (
        SELECT e.encounter_id, e.patient_id, e.encounter_datetime,
               DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                         WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                           AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                        e.encounter_datetime)) AS consultation_day
        FROM encounter e
        JOIN registrant r ON r.patient_id = e.patient_id AND r.active
        WHERE e.voided = 0
          AND e.encounter_type = (SELECT encounter_type_id FROM encounter_type WHERE uuid = 'c2503561-c00d-5460-8157-43d594472b4a')
    ) c
    WHERE c.consultation_day <= DATE(@endDate)
),
-- and whether it is their latest, by that day, then the time it was saved, then its id (AR-272)
all_consultation AS (
    SELECT c.encounter_id, c.patient_id, c.encounter_datetime, c.consultation_day,
           NOT EXISTS (SELECT 1 FROM consultation_dated later
                       WHERE later.patient_id = c.patient_id
                         AND (later.consultation_day, later.encounter_datetime, later.encounter_id)
                             > (c.consultation_day, c.encounter_datetime, c.encounter_id)) AS latest
    FROM consultation_dated c
),
-- Each interventional recommendation, as rhd_medical_optimisation.sql counts it
recommendation AS (
    SELECT c.encounter_id, c.patient_id, c.latest
    FROM all_consultation c
    JOIN obs g ON g.encounter_id = c.encounter_id AND g.voided = 0 AND g.obs_group_id IS NULL
     AND g.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'ce93d393-1df5-587f-bf11-c373eac2ccf4')
    -- The recommended procedure is the group's member with the group's concept
    LEFT JOIN obs proc ON proc.obs_group_id = g.obs_id AND proc.voided = 0 AND proc.concept_id = g.concept_id
    -- A Procedure Type of None records that no intervention is recommended
    WHERE NOT EXISTS (SELECT 1 FROM obs typ
                      WHERE typ.obs_group_id = g.obs_id AND typ.voided = 0
                        AND typ.concept_id = (SELECT concept_id FROM concept WHERE uuid = '3a576b80-744a-59ee-9515-d9fdca06f3d7')
                        AND typ.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'))
),
-- Procedures done in the period to each point: each surgery or catheterization recorded on Procedures and Outcomes,
-- by its Date of Procedure (else its encounter's day), after the point before and by the point, for a patient
-- enrolled in the registry by the point, whether or not a recommendation preceded it and whether or not the patient
-- is still active or alive. A flow per period, where the other counts are stocks as of the point; the column keeps
-- ACT 2.0's name interventions_completed, which ACT Core and the app read, though it counted completed
-- recommendations on latest consultations there (AR-218). The period is @points long: a day, a week to a Sunday or the end date, or a month.
procedure_done AS (
    SELECT pt.d, pd_e.patient_id, pd.obs_id
    FROM (SELECT DATE(@endDate) AS d) pt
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
-- The consultations in the 365 days to the end date, each with whether an echo fell in the 13 months to it, each by
-- the date the clinician entered, else the day it was saved (AR-272)
consultation AS (
    SELECT c.patient_id,
           EXISTS (SELECT 1 FROM encounter echo
                   JOIN encounter_type et ON et.encounter_type_id = echo.encounter_type AND et.uuid = '730f5ec2-7102-55d0-8602-2d792844f245'
                   WHERE echo.patient_id = c.patient_id AND echo.voided = 0
                     AND DATE(COALESCE((SELECT MAX(echo_cd.value_datetime) FROM obs echo_cd
                               WHERE echo_cd.encounter_id = echo.encounter_id AND echo_cd.voided = 0
                                 AND echo_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = '911be530-9457-54be-8515-4bbcdb832ccb')),
                              echo.encounter_datetime))
                         BETWEEN DATE_SUB(c.consultation_day, INTERVAL 394 DAY) AND c.consultation_day) AS with_echo,
           EXISTS (SELECT 1 FROM recommendation rc WHERE rc.encounter_id = c.encounter_id) AS with_recommendation
    FROM all_consultation c
    WHERE c.consultation_day >= DATE_SUB(DATE(@endDate), INTERVAL 365 DAY)
),
-- Each registrant's measures; adherence is ACT Core's rows as of its last run
measure AS (
    SELECT r.patient_id, r.active,
           r.active AND (
               EXISTS (SELECT 1 FROM encounter e
                       JOIN encounter_type et ON et.encounter_type_id = e.encounter_type AND et.uuid = 'c2503561-c00d-5460-8157-43d594472b4a'
                       WHERE e.patient_id = r.patient_id AND e.voided = 0
                         -- by its Date of Consultation Visit, else the day it was saved (AR-271)
                         AND DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                                   WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                                     AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                  e.encounter_datetime))
                             BETWEEN DATE_SUB(DATE(@endDate), INTERVAL 210 DAY) AND DATE(@endDate))
               OR EXISTS (SELECT 1 FROM obs d
                          WHERE d.person_id = r.patient_id AND d.voided = 0
                            AND d.concept_id = (SELECT concept_id FROM concept WHERE uuid = '183fb30e-b861-5b7c-806f-7118a40f2b51')
                            AND d.value_datetime >= DATE_SUB(DATE(@endDate), INTERVAL 210 DAY)
                            AND d.value_datetime < DATE_ADD(DATE(@endDate), INTERVAL 1 DAY))
               -- or an oral adherence entry, by its Estimate Date else its encounter's day, as ACT Core dates a dose (AR-220)
               OR EXISTS (SELECT 1 FROM obs est
                          JOIN encounter oe ON oe.encounter_id = est.encounter_id AND oe.voided = 0
                          LEFT JOIN obs od ON od.encounter_id = oe.encounter_id AND od.voided = 0
                           AND od.concept_id = (SELECT concept_id FROM concept WHERE uuid = '99512ab5-208e-5c37-8f7b-8f72abe2a0db')
                          WHERE est.person_id = r.patient_id AND est.voided = 0
                            AND est.concept_id = (SELECT concept_id FROM concept WHERE uuid = '8edff8dc-4af6-5d0f-bf1d-8e349c7a1b15')
                            AND COALESCE(od.value_datetime, oe.encounter_datetime) >= DATE_SUB(DATE(@endDate), INTERVAL 210 DAY)
                            AND COALESCE(od.value_datetime, oe.encounter_datetime) < DATE_ADD(DATE(@endDate), INTERVAL 1 DAY))) AS seen,
           EXISTS (SELECT 1 FROM rhd x WHERE x.patient_id = r.patient_id) AS rhd,
           EXISTS (SELECT 1 FROM prescribed pr WHERE pr.person_id = r.patient_id) AS prescribed,
           EXISTS (SELECT 1 FROM bpg b WHERE b.person_id = r.patient_id) AS on_bpg,
           -- Adherent as the care cascade counts it: 80% or more, and covered, the next dose not yet due (AR-219)
           (EXISTS (SELECT 1 FROM bpg b WHERE b.person_id = r.patient_id) AND adh.adherence >= 0.8
            AND DATE(adh.next_due) >= DATE(@endDate)) IS TRUE AS adherent
    FROM registrant r
    LEFT JOIN actcore_prophylaxis_adherence adh ON adh.patient_id = r.patient_id
),
visits AS (
    SELECT patient_id, COUNT(*) AS total, SUM(with_echo) AS with_echo, SUM(with_recommendation) AS with_recommendation
    FROM consultation GROUP BY patient_id
)
SELECT cp.clinic_uuid,
       COUNT(*)                                AS total_registrants,
       SUM(m.active)                           AS active_registrants,
       SUM(m.rhd)                              AS active_registrants_rhd,
       SUM(m.seen)                             AS active_registrants_seen_last_7_months,
       SUM(m.prescribed)                       AS active_registrants_prescribed_prophylaxis,
       SUM(m.adherent)                         AS active_registrants_adherent,
       SUM(m.on_bpg)                           AS active_registrants_on_bpg,
       COALESCE(SUM(v.total), 0)               AS consultation_visit_total,
       COALESCE(SUM(v.with_echo), 0)           AS consultation_visits_with_echocardiogram_resulted,
       COALESCE(SUM(v.with_recommendation), 0) AS consultation_visits_with_intervention,
       COALESCE(MAX(pc.done), 0)               AS interventions_completed
FROM clinic_patient cp
JOIN measure m ON m.patient_id = cp.patient_id
LEFT JOIN visits v ON v.patient_id = cp.patient_id
LEFT JOIN procedure_clinic pc ON pc.clinic_uuid <=> cp.clinic_uuid
GROUP BY cp.clinic_uuid
UNION ALL
-- The all-clinics row with nobody registered, so a check against the one-pass report has a row to compare
SELECT NULL, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
WHERE NOT EXISTS (SELECT 1 FROM registrant)
ORDER BY clinic_uuid
