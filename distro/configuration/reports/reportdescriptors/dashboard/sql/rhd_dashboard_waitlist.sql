-- =============================================================================
-- RHD Dashboard Waitlist
-- The Dashboard's procedural waitlist and the procedures performed in the year to the end date, as counts.
-- Rows: breakdown, procedure, urgency, patients, recommendations.
--   open: the recommendations not yet completed on the end date by procedure group and urgency, from the latest
--         consultation by then of each patient alive and enrolled then, each counted once under its procedure's group;
--         on today's date, the Procedural Waiting List. The groups: Balloon valvuloplasty (mitral, aortic or pulmonary),
--         Mitral valve, Aortic valve (each repair/replacement) and Other. A recommendation of Procedure Type None is
--         not a recommendation to wait for and is left out
--   total: procedure 'All', the patients waiting and their open recommendations
--   performed: recommendations completed in the 365 days to the end date, as Mitral balloon valvuloplasty (mitral
--              balloon valvuloplasty or mitral valvuloplasty) or Surgery (procedure type Surgery), including those of
--              patients who have since died or whose enrolment has since ended
-- A recommendation is completed on the date Procedures and Outcomes first records the same procedure on or after the
-- consultation's day (AR-162), as Record procedure on the patient summary or the Procedural Waiting List saves it.
-- Parameters: @endDate; @cardiacClinic and @primaryCareClinic, location uuids, each counting only its patients when
-- set; @clinics, location uuids separated by commas, counting only the patients either of whose clinics is one of them.
-- =============================================================================
WITH clinic_patient AS (
    -- Patients at the clinics chosen
    SELECT p.person_id, p.dead, p.death_date
    FROM person p
    JOIN patient pat ON pat.patient_id = p.person_id AND pat.voided = 0
    WHERE p.voided = 0
      AND (@cardiacClinic IS NULL OR @cardiacClinic = '' OR EXISTS (
          SELECT 1 FROM person_attribute pa
          JOIN location l ON l.location_id = pa.value AND l.uuid = @cardiacClinic
          WHERE pa.person_id = p.person_id AND pa.voided = 0
            AND pa.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                                WHERE uuid = 'fe261119-2911-5b36-be40-8f9827826987')
      ))
      AND (@primaryCareClinic IS NULL OR @primaryCareClinic = '' OR EXISTS (
          SELECT 1 FROM person_attribute pa
          JOIN location l ON l.location_id = pa.value AND l.uuid = @primaryCareClinic
          WHERE pa.person_id = p.person_id AND pa.voided = 0
            AND pa.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                                WHERE uuid = '695f2990-236f-5d7c-b8aa-ddbdb22400f4')
      ))
      AND (@clinics IS NULL OR @clinics = '' OR EXISTS (
          SELECT 1 FROM person_attribute pa
          JOIN location l ON l.location_id = pa.value AND FIND_IN_SET(l.uuid, @clinics) > 0
          WHERE pa.person_id = p.person_id AND pa.voided = 0
            AND pa.person_attribute_type_id IN (SELECT person_attribute_type_id FROM person_attribute_type
                                                 WHERE uuid IN ('fe261119-2911-5b36-be40-8f9827826987',
                                                                '695f2990-236f-5d7c-b8aa-ddbdb22400f4'))
      ))
),
-- Of them, those alive on the end date and enrolled in the RHD Registry then
patient_at AS (
    SELECT cp.person_id
    FROM clinic_patient cp
    WHERE NOT (cp.dead = 1 AND (cp.death_date IS NULL OR DATE(cp.death_date) <= DATE(@endDate)))
      AND EXISTS (
          SELECT 1 FROM patient_program pp
          JOIN program pr ON pr.program_id = pp.program_id AND pr.uuid = '7d73e143-a550-5a9d-aecd-dd771add098d'
          WHERE pp.patient_id = cp.person_id AND pp.voided = 0
            AND DATE(pp.date_enrolled) <= DATE(@endDate)
            AND (pp.date_completed IS NULL OR DATE(pp.date_completed) > DATE(@endDate))
      )
),
-- The consultation's day is its Date of Consultation Visit, else the day it was saved (AR-258), and it counts by the
-- end date on that day (AR-272)
consultation AS (
    SELECT e.encounter_id, e.patient_id, e.encounter_datetime,
           DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                     WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                       AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                    e.encounter_datetime)) AS consultation_day
    FROM encounter e
    JOIN form f ON f.form_id = e.form_id AND f.uuid = '4b063fc7-996f-3001-8500-8940e201be8f'
    JOIN clinic_patient cp ON cp.person_id = e.patient_id
    WHERE e.voided = 0
      AND DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                  AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
               e.encounter_datetime)) <= DATE(@endDate)
),
-- Each recommendation is an obs group of Interventional Recommendation(s) whose procedure member has the same concept
recorded_recommendation AS (
    SELECT c.encounter_id, c.patient_id, c.encounter_datetime, c.consultation_day, g.obs_id,
           COALESCE(proc_name.name, 'Not given') AS procedure_name,
           CASE WHEN proc_concept.uuid IN ('af9429ff-1b76-55f3-81ca-a9f775d93fb4', 'aca1be99-d090-5078-be63-81353ae89195',
                                           '69678122-dc66-5b8a-93bc-3358d241ad1b', '36b3cc68-c53f-5a23-8380-24dbaf9c88fb')
                THEN 'Balloon valvuloplasty'
                WHEN proc_concept.uuid = '7af8595d-407e-5705-bd8a-812735e2f188' THEN 'Mitral valve'
                WHEN proc_concept.uuid = 'cd9c582a-71f9-5441-97a8-6d50d7dc15c8' THEN 'Aortic valve'
                ELSE 'Other' END AS procedure_group,
           proc_concept.uuid AS procedure_uuid,
           type_concept.uuid AS procedure_type_uuid,
           COALESCE(urg_name.name, 'Not given') AS urgency,
           -- The first procedure of the same kind recorded on Procedures and Outcomes on or after the consultation's day,
           -- as the Procedural Waiting List counts it done (AR-162)
           (SELECT CAST(MIN(DATE(COALESCE(pd_d.value_datetime, pd_e.encounter_datetime))) AS DATETIME)
            FROM obs pd
            JOIN encounter pd_e ON pd_e.encounter_id = pd.encounter_id AND pd_e.voided = 0
            LEFT JOIN obs pd_d ON pd_d.encounter_id = pd_e.encounter_id AND pd_d.voided = 0
                AND pd_d.concept_id = (SELECT concept_id FROM concept WHERE uuid = '6cbb5176-144a-576b-9b3d-c9e9d6bc5f5a')
            WHERE pd.person_id = c.patient_id AND pd.voided = 0
              AND pd.concept_id IN ((SELECT concept_id FROM concept WHERE uuid = '46f4af80-b783-59f4-beb1-81144ccf3084'),
                                    (SELECT concept_id FROM concept WHERE uuid = 'bb4a77ee-836a-57e7-a262-632fa22288d2'))
              AND pd.value_coded = proc.value_coded
              AND DATE(COALESCE(pd_d.value_datetime, pd_e.encounter_datetime)) >= c.consultation_day) AS performed_on
    FROM consultation c
    JOIN obs g ON g.encounter_id = c.encounter_id AND g.voided = 0 AND g.obs_group_id IS NULL
        AND g.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'ce93d393-1df5-587f-bf11-c373eac2ccf4')
    LEFT JOIN obs proc ON proc.obs_group_id = g.obs_id AND proc.voided = 0 AND proc.concept_id = g.concept_id
    LEFT JOIN concept proc_concept ON proc_concept.concept_id = proc.value_coded
    LEFT JOIN concept_name proc_name ON proc_name.concept_id = proc.value_coded
        AND proc_name.locale = 'en' AND proc_name.locale_preferred = 1 AND proc_name.voided = 0
    LEFT JOIN obs urg ON urg.obs_group_id = g.obs_id AND urg.voided = 0
        AND urg.concept_id = (SELECT concept_id FROM concept WHERE uuid = '7b8eda07-34b6-55f2-ab6c-1b295f41918b')
    LEFT JOIN concept_name urg_name ON urg_name.concept_id = urg.value_coded
        AND urg_name.locale = 'en' AND urg_name.locale_preferred = 1 AND urg_name.voided = 0
    LEFT JOIN obs typ ON typ.obs_group_id = g.obs_id AND typ.voided = 0
        AND typ.concept_id = (SELECT concept_id FROM concept WHERE uuid = '3a576b80-744a-59ee-9515-d9fdca06f3d7')
    LEFT JOIN concept type_concept ON type_concept.concept_id = typ.value_coded
    -- A Procedure Type of None records that no intervention is recommended (AR-147), so nothing is waited for; the
    -- Procedural Waiting List, the RHD Patient List, Medical optimisation and the run charts leave it out too (AR-195)
    WHERE typ.value_coded IS NULL
       OR typ.value_coded <> (SELECT concept_id FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
),
-- Each recommendation completed on its procedure's date, if recorded
recommendation AS (
    SELECT r.*, r.performed_on AS completed_on
    FROM recorded_recommendation r
),
-- The recommendations in the latest consultation by the end date of each patient alive and enrolled then, not completed
-- by then
open_recommendation AS (
    SELECT r.* FROM recommendation r
    JOIN patient_at pa ON pa.person_id = r.patient_id
    WHERE (r.completed_on IS NULL OR r.completed_on >= DATE_ADD(DATE(@endDate), INTERVAL 1 DAY))
      -- Latest by the consultation's day, then the time it was saved, then its id, so an older visit typed in later
      -- does not take over (AR-272)
      AND NOT EXISTS (
          SELECT 1 FROM consultation later
          WHERE later.patient_id = r.patient_id
            AND (later.consultation_day, later.encounter_datetime, later.encounter_id)
                > (r.consultation_day, r.encounter_datetime, r.encounter_id)
      )
)
SELECT 'open' AS breakdown, procedure_group AS `procedure`, urgency,
       COUNT(DISTINCT patient_id) AS patients, COUNT(*) AS recommendations
FROM open_recommendation
GROUP BY procedure_group, urgency
UNION ALL
SELECT 'total', 'All', NULL, COUNT(DISTINCT patient_id), COUNT(*)
FROM open_recommendation
UNION ALL
SELECT 'performed', kind.label, NULL, COALESCE(done.patients, 0), COALESCE(done.recommendations, 0)
FROM (SELECT 'Mitral balloon valvuloplasty' AS label UNION ALL SELECT 'Surgery') kind
LEFT JOIN (
    SELECT CASE WHEN procedure_uuid IN ('af9429ff-1b76-55f3-81ca-a9f775d93fb4', 'aca1be99-d090-5078-be63-81353ae89195')
                THEN 'Mitral balloon valvuloplasty'
                WHEN procedure_type_uuid = 'aa5fefb0-cf61-5f36-82e6-31dbbdf3f616' THEN 'Surgery' END AS label,
           COUNT(DISTINCT patient_id) AS patients, COUNT(*) AS recommendations
    FROM recommendation
    WHERE completed_on >= DATE_SUB(DATE(@endDate), INTERVAL 364 DAY)
      AND completed_on < DATE_ADD(DATE(@endDate), INTERVAL 1 DAY)
    GROUP BY 1
) done ON done.label = kind.label
