-- =============================================================================
-- RHD Medical Optimisation Patients
-- The patients (or consultations or recommendations) behind one figure of rhd_medical_optimisation.sql, one row each, from
-- the same CTEs, so a figure's rows equal its count; tests/reports/dashboard_totals.py checks that they do.
-- Parameters: those of rhd_medical_optimisation.sql, and @measure, @outcome
-- =============================================================================
WITH active AS (
    SELECT DISTINCT pp.patient_id
    FROM patient_program pp
    JOIN program pr ON pr.program_id = pp.program_id AND pr.uuid = '7d73e143-a550-5a9d-aecd-dd771add098d'
    JOIN person p ON p.person_id = pp.patient_id AND p.voided = 0 AND p.dead = 0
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
-- A consultation is dated by its Date of Consultation Visit, else the day it was saved, and counts by the end date on
-- that day (AR-272)
consultation AS (
    SELECT c.* FROM (
        SELECT e.encounter_id, e.patient_id, e.encounter_datetime,
               DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                         WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                           AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                        e.encounter_datetime)) AS consultation_day
        FROM encounter e
        JOIN active a ON a.patient_id = e.patient_id
        WHERE e.voided = 0
          AND e.encounter_type = (SELECT encounter_type_id FROM encounter_type WHERE uuid = 'c2503561-c00d-5460-8157-43d594472b4a')
    ) c
    WHERE c.consultation_day <= DATE(@endDate)
),
-- The latest by its day, then the time it was saved, then its id, so an older visit typed in later does not take over
latest_consultation AS (
    SELECT c.encounter_id, c.patient_id, c.encounter_datetime
    FROM consultation c
    WHERE NOT EXISTS (SELECT 1 FROM consultation later
                      WHERE later.patient_id = c.patient_id
                        AND (later.consultation_day, later.encounter_datetime, later.encounter_id)
                            > (c.consultation_day, c.encounter_datetime, c.encounter_id))
),
-- Each interventional recommendation in a latest consultation, and whether its procedure is recorded on Procedures and
-- Outcomes on or after the consultation's day (AR-162), as the Procedural Waiting List reads it. A group whose
-- Procedure Type is None records that no intervention is recommended, so it is not a recommendation.
recommendation AS (
    SELECT lc.patient_id, g.obs_id,
           EXISTS (
               SELECT 1 FROM obs pd
               JOIN encounter pd_e ON pd_e.encounter_id = pd.encounter_id AND pd_e.voided = 0
               LEFT JOIN obs pd_d ON pd_d.encounter_id = pd_e.encounter_id AND pd_d.voided = 0
                   AND pd_d.concept_id = (SELECT concept_id FROM concept WHERE uuid = '6cbb5176-144a-576b-9b3d-c9e9d6bc5f5a')
               WHERE pd.person_id = lc.patient_id AND pd.voided = 0
                 AND pd.concept_id IN ((SELECT concept_id FROM concept WHERE uuid = '46f4af80-b783-59f4-beb1-81144ccf3084'),
                                           (SELECT concept_id FROM concept WHERE uuid = 'bb4a77ee-836a-57e7-a262-632fa22288d2'))
                 AND pd.value_coded = proc.value_coded
                 AND DATE(COALESCE(pd_d.value_datetime, pd_e.encounter_datetime)) >= DATE(COALESCE((SELECT MAX(lc_cd.value_datetime) FROM obs lc_cd
                           WHERE lc_cd.encounter_id = lc.encounter_id AND lc_cd.voided = 0
                             AND lc_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                          lc.encounter_datetime))
                 AND DATE(COALESCE(pd_d.value_datetime, pd_e.encounter_datetime)) <= DATE(@endDate)
           ) AS completed
    FROM latest_consultation lc
    JOIN obs g ON g.encounter_id = lc.encounter_id AND g.voided = 0 AND g.obs_group_id IS NULL
     AND g.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'ce93d393-1df5-587f-bf11-c373eac2ccf4')
    -- The recommended procedure: the group's member with the group's concept
    LEFT JOIN obs proc ON proc.obs_group_id = g.obs_id AND proc.voided = 0 AND proc.concept_id = g.concept_id
    -- A Procedure Type of None records that no intervention is recommended
    WHERE NOT EXISTS (SELECT 1 FROM obs typ
                      WHERE typ.obs_group_id = g.obs_id AND typ.voided = 0
                        AND typ.concept_id = (SELECT concept_id FROM concept WHERE uuid = '3a576b80-744a-59ee-9515-d9fdca06f3d7')
                        AND typ.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'))
),
echo_done AS (
    SELECT DISTINCT e.patient_id
    FROM encounter e
    JOIN active a ON a.patient_id = e.patient_id
    JOIN form f ON f.form_id = e.form_id AND f.uuid = '88e54fb0-1243-3f7a-b925-f64648ca6635'
    WHERE e.voided = 0
      -- By its Date of Echocardiogram, else the day it was saved (AR-272)
      AND DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                  AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = '911be530-9457-54be-8515-4bbcdb832ccb')),
               e.encounter_datetime))
          BETWEEN DATE_SUB(DATE(@endDate), INTERVAL 395 DAY) AND DATE(@endDate)
),
retained AS (
    SELECT a.patient_id
    FROM active a
    -- A consultation by its Date of Consultation Visit, else the day it was saved, as doses are dated (AR-271)
    WHERE EXISTS (SELECT 1 FROM consultation c WHERE c.patient_id = a.patient_id
                    AND DATE(COALESCE((SELECT MAX(c_cd.value_datetime) FROM obs c_cd
                              WHERE c_cd.encounter_id = c.encounter_id AND c_cd.voided = 0
                                AND c_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                             c.encounter_datetime))
                        BETWEEN DATE_SUB(DATE(@endDate), INTERVAL 210 DAY) AND DATE(@endDate))
       OR EXISTS (SELECT 1 FROM actcore_prophylaxis_adherence adh WHERE adh.patient_id = a.patient_id
                    AND DATE(adh.last_given) >= DATE_SUB(DATE(@endDate), INTERVAL 210 DAY)
                    AND DATE(adh.last_given) <= DATE(@endDate))
),
-- The latest medication answer, as RHD INR review due reads it: warfarin or the other vitamin K antagonist, not stopped.
-- An answer is dated by its consultation's Date of Consultation Visit, else the time it was saved (AR-272).
warfarin AS (
    SELECT DISTINCT w.person_id AS patient_id
    FROM obs w
    JOIN active a ON a.patient_id = w.person_id
    WHERE w.voided = 0 AND w.obs_group_id IS NOT NULL
      AND w.concept_id = (SELECT concept_id FROM concept WHERE uuid = '0734567e-4f0a-5090-9d74-b953921a30e6')
      AND DATE(COALESCE((SELECT MAX(w_cd.value_datetime) FROM obs w_cd
                WHERE w_cd.encounter_id = w.encounter_id AND w_cd.voided = 0
                  AND w_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
               w.obs_datetime)) <= DATE(@endDate)
      AND w.value_coded IN ((SELECT concept_id FROM concept WHERE uuid = '5e97fe35-58df-4925-bba7-7c49d75268a1'),
                            (SELECT concept_id FROM concept WHERE uuid = '3c7f8916-3ab5-5678-83c5-be7c7bb1f5e7'))
      AND NOT EXISTS (SELECT 1 FROM obs ws WHERE ws.obs_group_id = w.obs_group_id AND ws.voided = 0
                        AND ws.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'd75edc42-3213-5a06-9228-4e5735b9594b'))
      AND NOT EXISTS (SELECT 1 FROM obs w2 WHERE w2.person_id = w.person_id AND w2.voided = 0 AND w2.concept_id = w.concept_id
                        AND w2.value_coded IS NOT NULL AND w2.obs_group_id IS NOT NULL
                        AND DATE(COALESCE((SELECT MAX(w2_cd.value_datetime) FROM obs w2_cd
                                  WHERE w2_cd.encounter_id = w2.encounter_id AND w2_cd.voided = 0
                                    AND w2_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                 w2.obs_datetime)) <= DATE(@endDate)
                        AND (DATE(COALESCE((SELECT MAX(w2_cd.value_datetime) FROM obs w2_cd
                                       WHERE w2_cd.encounter_id = w2.encounter_id AND w2_cd.voided = 0
                                         AND w2_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                      w2.obs_datetime)), w2.obs_datetime, w2.encounter_id)
                            > (DATE(COALESCE((SELECT MAX(w_cd.value_datetime) FROM obs w_cd
                                         WHERE w_cd.encounter_id = w.encounter_id AND w_cd.voided = 0
                                           AND w_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                        w.obs_datetime)), w.obs_datetime, w.encounter_id))
),
inr_done AS (
    SELECT DISTINCT e.patient_id
    FROM encounter e
    JOIN warfarin w ON w.patient_id = e.patient_id
    WHERE e.voided = 0
      AND e.encounter_type = (SELECT encounter_type_id FROM encounter_type WHERE uuid = 'b4bb88a3-9a04-5142-85bd-bb63c270f632')
      -- By its latest Date Tested, else the day it was saved (AR-272)
      AND DATE(COALESCE((SELECT MAX(e_cd.value_datetime) FROM obs e_cd
                WHERE e_cd.encounter_id = e.encounter_id AND e_cd.voided = 0
                  AND e_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'be9041b1-3948-5de0-a8b1-974e84b95715')),
               e.encounter_datetime))
          BETWEEN DATE_SUB(DATE(@endDate), INTERVAL 90 DAY) AND DATE(@endDate)
),
-- The rows behind @measure's done (@outcome = 'done') or not done ('notDone'), both when it is empty: consultations
-- one row per consultation, interventions one per recommendation, every other measure one per patient
done_or_not AS (
    SELECT 'echocardiogram' AS measure, a.patient_id, e.patient_id IS NOT NULL AS done, NULL AS date
    FROM active a LEFT JOIN echo_done e ON e.patient_id = a.patient_id
    UNION ALL
    SELECT 'retainedInCare', a.patient_id, r.patient_id IS NOT NULL, NULL
    FROM active a LEFT JOIN retained r ON r.patient_id = a.patient_id
    UNION ALL
    SELECT 'interventionAssigned', a.patient_id, x.patient_id IS NOT NULL, NULL
    FROM active a LEFT JOIN (SELECT DISTINCT patient_id FROM recommendation WHERE completed = 0) x ON x.patient_id = a.patient_id
    UNION ALL
    SELECT 'interventions', r.patient_id, r.completed = 1, NULL FROM recommendation r
    UNION ALL
    SELECT 'warfarin', w.patient_id, i.patient_id IS NOT NULL, NULL
    FROM warfarin w LEFT JOIN inr_done i ON i.patient_id = w.patient_id
    UNION ALL
    SELECT 'consultations', c.patient_id, 1, CAST(c.consultation_day AS DATETIME) FROM consultation c
    WHERE c.consultation_day >= DATE_SUB(DATE(@endDate), INTERVAL 365 DAY)
),
figure AS (
    SELECT patient_id, IF(done, 'Done', 'Not done') AS value, date
    FROM done_or_not
    WHERE measure = @measure
      AND (@outcome IS NULL OR @outcome = '' OR (@outcome = 'done') = done)
)
SELECT p.uuid AS patient_uuid,
       (SELECT pi.identifier FROM patient_identifier pi
        WHERE pi.patient_id = p.person_id AND pi.voided = 0
          AND pi.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type
                                    WHERE uuid = '240f85fa-46e1-540e-9234-2796c623f7ea')
        ORDER BY pi.preferred DESC, pi.patient_identifier_id LIMIT 1) AS rhd_id,
       (SELECT CONCAT(pn.given_name, ' ', pn.family_name) FROM person_name pn
        WHERE pn.person_id = p.person_id AND pn.voided = 0
        ORDER BY pn.preferred DESC, pn.person_name_id LIMIT 1) AS full_name,
       p.gender AS sex,
       TIMESTAMPDIFF(YEAR, p.birthdate, DATE(@endDate)) AS age_years,
       (SELECT l.name FROM person_attribute pa JOIN location l ON l.location_id = pa.value
        WHERE pa.person_id = p.person_id AND pa.voided = 0
          AND pa.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                              WHERE uuid = 'fe261119-2911-5b36-be40-8f9827826987')
        LIMIT 1) AS cardiac_clinic,
       (SELECT l.name FROM person_attribute pa JOIN location l ON l.location_id = pa.value
        WHERE pa.person_id = p.person_id AND pa.voided = 0
          AND pa.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                              WHERE uuid = '695f2990-236f-5d7c-b8aa-ddbdb22400f4')
        LIMIT 1) AS primary_care_clinic,
       f.value AS figure_value,
       DATE(f.date) AS figure_date
FROM figure f
JOIN person p ON p.person_id = f.patient_id
ORDER BY full_name, figure_date
