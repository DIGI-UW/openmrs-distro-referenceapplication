-- =============================================================================
-- RHD Screening Cascade
-- ACT 2.0's screening cascade (dashboard_query.py): Active as the care cascade counts it, then the patients who
-- screened positive (Screen + is Yes), those of them diagnosed, and those diagnosed with heart disease.
-- Parameters: @endDate; @cardiacClinic and @primaryCareClinic, location uuids, each counting only its patients when set
-- @clinics, location uuids separated by commas, counting only the patients either of whose clinics is one of them
-- =============================================================================
SET @endDate = COALESCE(@endDate, CURDATE());

WITH scr_active AS (
    SELECT DISTINCT pp.patient_id
    FROM patient_program pp
    -- Enrolled in the RHD Registry on the end date and not completed by then, as the registry report counts
    -- an enrolment active. O3 records no workflow state on enrolment, and entering a terminal state completes it.
    JOIN program pr ON pr.program_id = pp.program_id AND pr.uuid = '7d73e143-a550-5a9d-aecd-dd771add098d'
    -- Alive on the end date, as the care cascade counts its patients
    JOIN person p ON p.person_id = pp.patient_id
     AND NOT (p.dead = 1 AND (p.death_date IS NULL OR DATE(p.death_date) <= DATE(@endDate)))
    WHERE pp.voided = 0
      AND DATE(pp.date_enrolled) <= DATE(@endDate)
      AND (pp.date_completed IS NULL OR DATE(pp.date_completed) > DATE(@endDate))
      AND (@cardiacClinic IS NULL OR @cardiacClinic = '' OR EXISTS (
          SELECT 1 FROM person_attribute pa
          JOIN location l ON l.location_id = pa.value AND l.uuid = @cardiacClinic
          WHERE pa.person_id = pp.patient_id AND pa.voided = 0
            AND pa.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                                WHERE uuid = 'fe261119-2911-5b36-be40-8f9827826987')
      ))
      AND (@primaryCareClinic IS NULL OR @primaryCareClinic = '' OR EXISTS (
          SELECT 1 FROM person_attribute pa
          JOIN location l ON l.location_id = pa.value AND l.uuid = @primaryCareClinic
          WHERE pa.person_id = pp.patient_id AND pa.voided = 0
            AND pa.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                                WHERE uuid = '695f2990-236f-5d7c-b8aa-ddbdb22400f4')
      ))
      AND (@clinics IS NULL OR @clinics = '' OR EXISTS (
          SELECT 1 FROM person_attribute pa
          JOIN location l ON l.location_id = pa.value AND FIND_IN_SET(l.uuid, @clinics) > 0
          WHERE pa.person_id = pp.patient_id AND pa.voided = 0
            AND pa.person_attribute_type_id IN (SELECT person_attribute_type_id FROM person_attribute_type
                                                 WHERE uuid IN ('fe261119-2911-5b36-be40-8f9827826987',
                                                                '695f2990-236f-5d7c-b8aa-ddbdb22400f4'))
      ))
),
-- Each patient's latest Diagnosis group by the end date with a Category and not answered inactive or secondary, as ACT 2.0
-- took the active primary diagnosis (unanswered counts, as those questions did not load before 2026-10-07).
-- The latest is the one saved last, by the newest date_created of the group and its answers, as the chart ranks it
diagnosis AS (
    SELECT g.person_id, g.obs_id, g.uuid, g.obs_datetime,
           GREATEST(g.date_created, (SELECT MAX(m.date_created) FROM obs m WHERE m.obs_group_id = g.obs_id AND m.voided = 0)) AS saved_at
    FROM obs g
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
category AS (
    SELECT d.person_id, ans.uuid AS cat_uuid
    FROM diagnosis d
    JOIN obs cat ON cat.obs_group_id = d.obs_id AND cat.voided = 0 AND cat.value_coded IS NOT NULL
     AND cat.concept_id = (SELECT concept_id FROM concept WHERE uuid = '1a5aa050-661d-5e89-95d7-c1eba476df22')
    JOIN concept ans ON ans.concept_id = cat.value_coded
    WHERE NOT EXISTS (SELECT 1 FROM diagnosis later
                      WHERE later.person_id = d.person_id
                        AND (later.saved_at, later.obs_datetime, later.uuid) > (d.saved_at, d.obs_datetime, d.uuid))
),
-- The patient's latest Screen + answer by the end date is Yes.
screened_positive AS (
    SELECT a.patient_id
    FROM scr_active a
    JOIN obs s ON s.person_id = a.patient_id AND s.voided = 0 AND s.obs_datetime < DATE_ADD(DATE(@endDate), INTERVAL 1 DAY)
     AND s.concept_id = (SELECT concept_id FROM concept WHERE uuid = '82a5fbb5-038d-57b8-82d1-3fd0ac95673d')
     AND s.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
    WHERE NOT EXISTS (SELECT 1 FROM obs later
                      WHERE later.person_id = s.person_id AND later.concept_id = s.concept_id AND later.voided = 0
                        AND later.obs_datetime < DATE_ADD(DATE(@endDate), INTERVAL 1 DAY)
                        AND (later.obs_datetime > s.obs_datetime OR (later.obs_datetime = s.obs_datetime AND later.obs_id > s.obs_id)))
)
SELECT 1 AS step_order, 'Active' AS step, COUNT(*) AS patients
  FROM scr_active a JOIN category c ON c.person_id = a.patient_id
 WHERE c.cat_uuid = '4e529463-2036-5327-ad69-7cbd39df86a1'
UNION ALL
SELECT 2, 'Confirmatory Diagnosis', COUNT(*) FROM screened_positive
UNION ALL
SELECT 3, 'Diagnosed', COUNT(*) FROM screened_positive s JOIN category c ON c.person_id = s.patient_id
UNION ALL
SELECT 4, 'Heart Disease', COUNT(*) FROM screened_positive s JOIN category c ON c.person_id = s.patient_id
 WHERE c.cat_uuid IN ('4e529463-2036-5327-ad69-7cbd39df86a1','365e75bb-35bc-503f-b8db-53bea2528d1b',
                      '7c42e9be-5828-5d4c-8a6e-f713efe8a945')
ORDER BY step_order
