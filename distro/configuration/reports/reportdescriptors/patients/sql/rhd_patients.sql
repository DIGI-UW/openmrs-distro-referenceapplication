-- =============================================================================
-- RHD Patient List
-- One row per patient enrolled in the RHD Registry program, from their latest enrollment.
-- Parameters: @startDate, @endDate  (program enrollment date range)
-- =============================================================================
SELECT
    -- Identifiers
    MAX(rhd_id.identifier)                                          AS rhd_id,
    COALESCE(MAX(alt_id.identifier), MAX(ext_id.identifier))        AS external_id,
    MAX(nat_id.identifier)                                          AS national_id,

    -- Demographics
    MAX(CONCAT(pn.given_name, ' ', pn.family_name))                 AS full_name,
    p.gender                                                        AS sex,
    p.birthdate                                                     AS date_of_birth,
    TIMESTAMPDIFF(YEAR, p.birthdate, CURDATE())                     AS age_years,
    MAX(pa_phone.value)                                             AS phone_number,
    MAX(pa_village.value)                                           AS village,

    -- Program enrollment
    DATE(pp.date_enrolled)                                          AS date_enrolled,
    DATE(pp.date_completed)                                         AS date_completed,
    CASE WHEN pp.date_completed IS NULL THEN 'Active' ELSE 'Completed' END AS enrollment_status,
    -- Whether the patient has died, for lists of patients to act on, which leave them out
    p.dead                                                          AS deceased,

    -- Current workflow state (program stage)
    (
        SELECT cn.name
        FROM patient_state ps2
        JOIN program_workflow_state pws2 ON pws2.program_workflow_state_id = ps2.state
        JOIN concept_name cn ON cn.concept_id = pws2.concept_id AND cn.locale = 'en' AND cn.locale_preferred = 1 AND cn.voided = 0
        WHERE ps2.patient_program_id = pp.patient_program_id
          AND ps2.voided = 0 AND ps2.end_date IS NULL
        LIMIT 1
    )                                                               AS current_state,

    -- Diagnosis category, of the latest Diagnosis not answered inactive or secondary, as ACT 2.0 took the active
    -- primary diagnosis (unanswered counts, as those questions did not load before 2026-10-07)
    (
        SELECT cn2.name
        FROM obs dg
        JOIN obs cat_obs ON cat_obs.obs_group_id = dg.obs_id AND cat_obs.voided = 0
          AND cat_obs.concept_id = (SELECT concept_id FROM concept WHERE uuid = '1a5aa050-661d-5e89-95d7-c1eba476df22')
        JOIN concept_name cn2 ON cn2.concept_id = cat_obs.value_coded
            AND cn2.locale = 'en' AND cn2.locale_preferred = 1 AND cn2.voided = 0
        WHERE dg.person_id = p.person_id AND dg.voided = 0
          AND dg.concept_id = (SELECT concept_id FROM concept WHERE uuid = '594b4495-36dc-52a6-9810-15a9e2e2dcb9')
          AND NOT EXISTS (
                SELECT 1 FROM obs x
                WHERE x.obs_group_id = dg.obs_id AND x.voided = 0
                  AND ((x.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'b1b5d279-8013-5ae4-83a7-0f2bd9bc8457')
                        AND x.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'))
                    OR (x.concept_id = (SELECT concept_id FROM concept WHERE uuid = '97c025b2-f42c-5c53-8aaa-0506c8dd3774')
                        AND x.value_coded = (SELECT concept_id FROM concept WHERE uuid = 'af45fb2a-ed18-5beb-935e-8e4d92df2dac'))))
        ORDER BY GREATEST(dg.date_created, (SELECT MAX(m.date_created) FROM obs m WHERE m.obs_group_id = dg.obs_id AND m.voided = 0)) DESC,
                 dg.obs_datetime DESC, dg.uuid DESC
        LIMIT 1
    )                                                               AS diagnosis_category,

    -- That Diagnosis's details (RHD A, RHD B and so on), in name order
    (
        SELECT GROUP_CONCAT(cn4.name ORDER BY cn4.name SEPARATOR ', ')
        FROM obs det
        JOIN concept_name cn4 ON cn4.concept_id = det.value_coded
            AND cn4.locale = 'en' AND cn4.locale_preferred = 1 AND cn4.voided = 0
        WHERE det.voided = 0
          AND det.concept_id IN ((SELECT concept_id FROM concept WHERE uuid = 'cfe17bb5-4a76-5f3a-9e1c-7b1e9b84a8e3'),
                                 (SELECT concept_id FROM concept WHERE uuid = 'd3f6e1a2-9c5b-5e84-8f2d-1a6c7b9e0d4f'),
                                 (SELECT concept_id FROM concept WHERE uuid = 'b7a2c4d8-5e91-5f3a-8c6d-2b9e4f7a1c0d'),
                                 (SELECT concept_id FROM concept WHERE uuid = 'e9f3a5c7-6b82-5d4e-9f1a-3c7d8e2b5f4a'))
          AND det.obs_group_id = (
            SELECT dg2.obs_id FROM obs dg2
            WHERE dg2.person_id = p.person_id AND dg2.voided = 0
              AND dg2.concept_id = (SELECT concept_id FROM concept WHERE uuid = '594b4495-36dc-52a6-9810-15a9e2e2dcb9')
              AND EXISTS (SELECT 1 FROM obs has_cat WHERE has_cat.obs_group_id = dg2.obs_id AND has_cat.voided = 0
                          AND has_cat.concept_id = (SELECT concept_id FROM concept WHERE uuid = '1a5aa050-661d-5e89-95d7-c1eba476df22'))
              AND NOT EXISTS (
                SELECT 1 FROM obs x
                WHERE x.obs_group_id = dg2.obs_id AND x.voided = 0
                  AND ((x.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'b1b5d279-8013-5ae4-83a7-0f2bd9bc8457')
                        AND x.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'))
                    OR (x.concept_id = (SELECT concept_id FROM concept WHERE uuid = '97c025b2-f42c-5c53-8aaa-0506c8dd3774')
                        AND x.value_coded = (SELECT concept_id FROM concept WHERE uuid = 'af45fb2a-ed18-5beb-935e-8e4d92df2dac'))))
            ORDER BY GREATEST(dg2.date_created, (SELECT MAX(m.date_created) FROM obs m WHERE m.obs_group_id = dg2.obs_id AND m.voided = 0)) DESC,
                     dg2.obs_datetime DESC, dg2.uuid DESC
            LIMIT 1
          )
    )                                                               AS diagnosis_details,

    -- Case detection method
    (
        SELECT cn3.name
        FROM obs det_obs
        JOIN concept_name cn3 ON cn3.concept_id = det_obs.value_coded
            AND cn3.locale = 'en' AND cn3.locale_preferred = 1 AND cn3.voided = 0
        WHERE det_obs.person_id = p.person_id
          AND det_obs.voided = 0
          AND det_obs.concept_id = (SELECT concept_id FROM concept WHERE uuid = '955632a1-82f7-5b84-a341-de85f95588d1')
        ORDER BY det_obs.obs_datetime ASC LIMIT 1
    )                                                               AS case_detected_by,

    -- Penicillin allergy: one whose latest record, on a consultation or RHD Allergies, has no Date Resolved
    (
        SELECT cn_pen.name
        FROM obs o_pen
        JOIN concept_name cn_pen ON cn_pen.concept_id = o_pen.value_coded
            AND cn_pen.locale = 'en' AND cn_pen.locale_preferred = 1 AND cn_pen.voided = 0
        WHERE o_pen.person_id = p.person_id AND o_pen.voided = 0 AND o_pen.obs_group_id IS NOT NULL
          AND o_pen.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'cd73e118-64ee-5855-b276-f7cb44fdcf7e')
          AND o_pen.value_coded IN ((SELECT concept_id FROM concept WHERE uuid = '149071AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'),
                                    (SELECT concept_id FROM concept WHERE uuid = 'b4e6c064-ab4f-5ee4-9837-094731ee23d4'))
          AND NOT EXISTS (SELECT 1 FROM obs o_later WHERE o_later.person_id = o_pen.person_id AND o_later.voided = 0
                            AND o_later.concept_id = o_pen.concept_id AND o_later.value_coded = o_pen.value_coded
                            AND (o_later.obs_datetime > o_pen.obs_datetime
                                 OR (o_later.obs_datetime = o_pen.obs_datetime AND o_later.obs_id <> o_pen.obs_id
                                     AND EXISTS (SELECT 1 FROM obs o_later_res WHERE o_later_res.obs_group_id = o_later.obs_group_id
                                                   AND o_later_res.voided = 0 AND o_later_res.concept_id = (SELECT concept_id FROM concept WHERE uuid = '8fbebbea-16dd-5dc5-98f0-c522cab26e19')))))
          AND NOT EXISTS (SELECT 1 FROM obs o_res WHERE o_res.obs_group_id = o_pen.obs_group_id AND o_res.voided = 0
                            AND o_res.concept_id = (SELECT concept_id FROM concept WHERE uuid = '8fbebbea-16dd-5dc5-98f0-c522cab26e19'))
        ORDER BY o_pen.obs_datetime DESC, o_pen.obs_id DESC LIMIT 1
    )                                                               AS penicillin_allergy,

    -- Date of the last consultation, by its Date of Consultation Visit, else the day it was saved (AR-271)
    (
        SELECT MAX(DATE(COALESCE((SELECT MAX(e_last_cd.value_datetime) FROM obs e_last_cd
                  WHERE e_last_cd.encounter_id = e_last.encounter_id AND e_last_cd.voided = 0
                    AND e_last_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                 e_last.encounter_datetime)))
        FROM encounter e_last
        JOIN encounter_type et_last ON et_last.encounter_type_id = e_last.encounter_type
            AND et_last.uuid = 'c2503561-c00d-5460-8157-43d594472b4a'
        WHERE e_last.patient_id = p.person_id AND e_last.voided = 0
    )                                                               AS last_consultation_date,

    -- The latest consultation's answers without a Date Stopped: the latest start not after today, then undated, then
    -- future, the first saved for one start. ACT Core skips the last two; the No prescription case counts them.
    (
        SELECT cn_sap.name
        FROM obs o_sap
        JOIN concept_name cn_sap ON cn_sap.concept_id = o_sap.value_coded
            AND cn_sap.locale = 'en' AND cn_sap.locale_preferred = 1 AND cn_sap.voided = 0
        LEFT JOIN obs o_start ON o_start.obs_group_id = o_sap.obs_group_id AND o_start.voided = 0
            AND o_start.concept_id = (SELECT concept_id FROM concept WHERE uuid = '5bcc7d12-b279-5955-815c-090a1f392071')
        WHERE o_sap.voided = 0
          AND o_sap.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
          AND o_sap.encounter_id = (
                SELECT o_last.encounter_id
                FROM obs o_last
                WHERE o_last.person_id = p.person_id AND o_last.voided = 0 AND o_last.value_coded IS NOT NULL
                  AND o_last.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
                -- By its consultation's Date of Consultation Visit, else the time it was saved (AR-272)
                ORDER BY DATE(COALESCE((SELECT MAX(o_last_cd.value_datetime) FROM obs o_last_cd
                                   WHERE o_last_cd.encounter_id = o_last.encounter_id AND o_last_cd.voided = 0
                                     AND o_last_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                  o_last.obs_datetime)) DESC,
                         o_last.obs_datetime DESC, o_last.obs_id DESC LIMIT 1
              )
          AND NOT EXISTS (
                SELECT 1 FROM obs o_stop
                WHERE o_stop.obs_group_id = o_sap.obs_group_id AND o_stop.voided = 0
                  AND o_stop.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'd75edc42-3213-5a06-9228-4e5735b9594b')
              )
        ORDER BY COALESCE(o_start.value_datetime > CURDATE(), 0), o_start.value_datetime DESC, o_sap.obs_id LIMIT 1
    )                                                               AS prophylaxis_regimen,

    -- Next consultation: the latest RHD Consultation Visit's Next Consultation Time Amount after its Date of
    -- Consultation Visit (else the day it was saved, AR-271), in the Time Period recorded on the same encounter. None when that visit leaves them blank: an earlier
    -- visit's review date is not reused (AR-253)
    (
        SELECT DATE(CASE per.uuid
            WHEN '1072AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN DATE_ADD(COALESCE(visit_amt.value_datetime, e_amt.encounter_datetime), INTERVAL ROUND(amt.value_numeric) DAY)
            WHEN '1073AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN DATE_ADD(COALESCE(visit_amt.value_datetime, e_amt.encounter_datetime), INTERVAL ROUND(amt.value_numeric) WEEK)
            WHEN '1074AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN DATE_ADD(COALESCE(visit_amt.value_datetime, e_amt.encounter_datetime), INTERVAL ROUND(amt.value_numeric) MONTH)
            WHEN '1734AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN DATE_ADD(COALESCE(visit_amt.value_datetime, e_amt.encounter_datetime), INTERVAL ROUND(amt.value_numeric) YEAR)
        END)
        FROM encounter e_amt
        JOIN encounter_type et_amt ON et_amt.encounter_type_id = e_amt.encounter_type
            AND et_amt.uuid = 'c2503561-c00d-5460-8157-43d594472b4a'
        JOIN obs amt ON amt.encounter_id = e_amt.encounter_id AND amt.voided = 0
            AND amt.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'ba4b8a87-2ce8-559e-9a30-45504a9b6c1f')
        JOIN obs o_per ON o_per.encounter_id = e_amt.encounter_id AND o_per.voided = 0
            AND o_per.concept_id = (SELECT concept_id FROM concept WHERE uuid = '1732AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
        JOIN concept per ON per.concept_id = o_per.value_coded
        LEFT JOIN obs visit_amt ON visit_amt.encounter_id = e_amt.encounter_id AND visit_amt.voided = 0
            AND visit_amt.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')
        WHERE e_amt.patient_id = p.person_id AND e_amt.voided = 0
          AND NOT EXISTS (
              SELECT 1 FROM encounter later
              WHERE later.patient_id = e_amt.patient_id AND later.encounter_type = e_amt.encounter_type
                AND later.voided = 0
                -- Later by Date of Consultation Visit, else the day it was saved, then the time it was saved (AR-272)
                AND (DATE(COALESCE((SELECT MAX(later_cd.value_datetime) FROM obs later_cd
                               WHERE later_cd.encounter_id = later.encounter_id AND later_cd.voided = 0
                                 AND later_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                              later.encounter_datetime)), later.encounter_datetime, later.encounter_id)
                    > (DATE(COALESCE((SELECT MAX(e_amt_cd.value_datetime) FROM obs e_amt_cd
                                 WHERE e_amt_cd.encounter_id = e_amt.encounter_id AND e_amt_cd.voided = 0
                                   AND e_amt_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                e_amt.encounter_datetime)), e_amt.encounter_datetime, e_amt.encounter_id)
          )
        ORDER BY amt.obs_id DESC LIMIT 1
    )                                                               AS next_consultation_date,

    -- Next INR test: the Next INR Date on the latest RHD INR Monitoring, none when that one leaves it blank. The latest
    -- by its latest Date Tested, else the day it was saved, then the time it was saved (AR-272)
    (
        SELECT DATE(nx.value_datetime)
        FROM encounter e_inr
        LEFT JOIN obs nx ON nx.encounter_id = e_inr.encounter_id AND nx.voided = 0
            AND nx.concept_id = (SELECT concept_id FROM concept WHERE uuid = '5096AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
        WHERE e_inr.patient_id = p.person_id AND e_inr.voided = 0
          AND e_inr.encounter_type = (SELECT encounter_type_id FROM encounter_type WHERE uuid = 'b4bb88a3-9a04-5142-85bd-bb63c270f632')
        ORDER BY DATE(COALESCE((SELECT MAX(e_inr_cd.value_datetime) FROM obs e_inr_cd
                           WHERE e_inr_cd.encounter_id = e_inr.encounter_id AND e_inr_cd.voided = 0
                             AND e_inr_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'be9041b1-3948-5de0-a8b1-974e84b95715')),
                          e_inr.encounter_datetime)) DESC,
                 e_inr.encounter_datetime DESC, e_inr.encounter_id DESC LIMIT 1
    )                                                               AS next_inr_date,

    -- No prescription also needs the latest consultation to prescribe none in force, as the table is rebuilt nightly.
    CASE
        WHEN (MAX(adh.injection_interval_days) IS NULL
              OR MAX(adh.regimen_concept_id) = (SELECT concept_id FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'))
         AND NOT EXISTS (
                SELECT 1
                FROM obs o_rx
                WHERE o_rx.voided = 0
                  AND o_rx.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
                  AND o_rx.value_coded <> (SELECT concept_id FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
                  AND o_rx.encounter_id = (
                        SELECT o_last.encounter_id
                        FROM obs o_last
                        WHERE o_last.person_id = p.person_id AND o_last.voided = 0 AND o_last.value_coded IS NOT NULL
                          AND o_last.concept_id = (SELECT concept_id FROM concept WHERE uuid = '668e0221-8b41-5669-9ad8-78e193d42494')
                        -- By its consultation's Date of Consultation Visit, else the time it was saved (AR-272)
                        ORDER BY DATE(COALESCE((SELECT MAX(o_last_cd.value_datetime) FROM obs o_last_cd
                                           WHERE o_last_cd.encounter_id = o_last.encounter_id AND o_last_cd.voided = 0
                                             AND o_last_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                          o_last.obs_datetime)) DESC,
                                 o_last.obs_datetime DESC, o_last.obs_id DESC LIMIT 1
                      )
                  -- Any Date Stopped, even a future one, stops the prescription, as ACT Core and ACT 2.0 count it.
                  AND NOT EXISTS (
                        SELECT 1 FROM obs o_stop
                        WHERE o_stop.obs_group_id = o_rx.obs_group_id AND o_stop.voided = 0
                          AND o_stop.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'd75edc42-3213-5a06-9228-4e5735b9594b')
                      )
             ) THEN 'No prescription'
        -- ACT 2.0's BPG status chip counted whole days to a due date at midnight, so 7 days out is approaching.
        WHEN MAX(adh.injection_interval_days) > 0 AND MAX(adh.next_due) IS NOT NULL THEN
            CASE WHEN DATEDIFF(MAX(adh.next_due), CURDATE()) < 0 THEN 'Not covered'
                 -- After Not covered, so a first dose past its due date stays Not covered
                 WHEN MAX(adh.last_given) IS NULL THEN 'First dose due'
                 WHEN DATEDIFF(MAX(adh.next_due), CURDATE()) <= 7 THEN 'Deadline approaching'
                 ELSE 'Covered' END
        WHEN MAX(adh.injection_interval_days) = 0 AND MAX(adh.regimen_concept_id) IS NOT NULL THEN 'Oral'
    END                                                             AS bpg_status,
    -- Typed as ACT Core's chart types it: an injection interval means BPG
    CASE WHEN MAX(adh.injection_interval_days) > 0 THEN 'BPG'
         WHEN MAX(adh.regimen_concept_id) IS NOT NULL THEN 'Oral' END   AS prophylaxis_type,
    MAX(adh.injection_interval_days)                                AS injection_interval_days,
    DATE(MAX(adh.last_given))                                       AS last_injection_date,
    -- The last dose ACT Core knows of was given today, on the server's clock: Enter prophylaxis says Recorded today
    CASE WHEN DATE(MAX(adh.last_given)) = CURDATE() THEN 1 ELSE 0 END AS recorded_today,
    DATE(MAX(adh.next_due))                                         AS next_due_date,
    DATEDIFF(MAX(adh.next_due), CURDATE())                          AS days_until_due,
    ROUND(MAX(adh.adherence) * 100)                                 AS adherence,

    -- Last updated: the latest time a non-voided encounter, the person or an attribute was recorded or edited.
    -- Encounters count by entry time, so a backdated entry made today still moves the patient to the top.
    (
        SELECT DATE(GREATEST(
            pe.date_created,
            COALESCE(pe.date_changed, pe.date_created),
            COALESCE((SELECT MAX(COALESCE(e_any.date_changed, e_any.date_created)) FROM encounter e_any
                      WHERE e_any.patient_id = pe.person_id AND e_any.voided = 0), pe.date_created),
            COALESCE((SELECT MAX(COALESCE(pa.date_changed, pa.date_created)) FROM person_attribute pa
                      WHERE pa.person_id = pe.person_id AND pa.voided = 0), pe.date_created)))
        FROM person pe
        WHERE pe.person_id = p.person_id
    )                                                               AS last_updated,

    -- Earliest open procedure due: the minimum date_added across the patient's open Interventional
    -- Recommendations in their latest RHD Consultation Visit, matching the Procedural Waiting List's logic.
    -- Keep the open-recommendation and date_added logic in step with procedural_waiting_list.sql.
    -- A patient with no open recommendation has none, and sorts last.
    (
        SELECT MIN(COALESCE((
            SELECT MIN(DATE(COALESCE((SELECT MAX(e_first_cd.value_datetime) FROM obs e_first_cd
                      WHERE e_first_cd.encounter_id = e_first.encounter_id AND e_first_cd.voided = 0
                        AND e_first_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                     e_first.encounter_datetime)))
            FROM obs g_first
            JOIN encounter e_first ON e_first.encounter_id = g_first.encounter_id AND e_first.voided = 0
                AND e_first.patient_id = p.person_id
                AND e_first.form_id = e_rec.form_id
                -- Not after the latest consultation, in the order that picks it (AR-272)
                AND (DATE(COALESCE((SELECT MAX(e_first_cd.value_datetime) FROM obs e_first_cd
                               WHERE e_first_cd.encounter_id = e_first.encounter_id AND e_first_cd.voided = 0
                                 AND e_first_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                              e_first.encounter_datetime)), e_first.encounter_datetime, e_first.encounter_id)
                    <= (DATE(COALESCE((SELECT MAX(e_rec_cd.value_datetime) FROM obs e_rec_cd
                                  WHERE e_rec_cd.encounter_id = e_rec.encounter_id AND e_rec_cd.voided = 0
                                    AND e_rec_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                 e_rec.encounter_datetime)), e_rec.encounter_datetime, e_rec.encounter_id)
            JOIN obs proc_first ON proc_first.obs_group_id = g_first.obs_id AND proc_first.voided = 0
                AND proc_first.person_id = p.person_id
                AND proc_first.concept_id = g_rec.concept_id AND proc_first.value_coded = proc_rec.value_coded
            WHERE g_first.person_id = p.person_id AND g_first.voided = 0
              AND g_first.concept_id = g_rec.concept_id AND g_first.obs_group_id IS NULL
              AND DATE(COALESCE((SELECT MAX(e_first_cd.value_datetime) FROM obs e_first_cd
                        WHERE e_first_cd.encounter_id = e_first.encounter_id AND e_first_cd.voided = 0
                          AND e_first_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                       e_first.encounter_datetime)) > COALESCE(
                  (SELECT MAX(DATE(COALESCE(pl_d.value_datetime, pl_e.encounter_datetime)))
                   FROM obs pl
                   JOIN encounter pl_e ON pl_e.encounter_id = pl.encounter_id AND pl_e.voided = 0
                   LEFT JOIN obs pl_d ON pl_d.encounter_id = pl_e.encounter_id AND pl_d.voided = 0
                       AND pl_d.concept_id = (SELECT concept_id FROM concept WHERE uuid = '6cbb5176-144a-576b-9b3d-c9e9d6bc5f5a')
                   WHERE pl.person_id = p.person_id AND pl.voided = 0
                     AND pl.concept_id IN ((SELECT concept_id FROM concept WHERE uuid = '46f4af80-b783-59f4-beb1-81144ccf3084'),
                                           (SELECT concept_id FROM concept WHERE uuid = 'bb4a77ee-836a-57e7-a262-632fa22288d2'))
                     AND pl.value_coded = proc_rec.value_coded)
              , '1900-01-01')
        ), DATE(COALESCE((SELECT MAX(e_rec_cd.value_datetime) FROM obs e_rec_cd
                  WHERE e_rec_cd.encounter_id = e_rec.encounter_id AND e_rec_cd.voided = 0
                    AND e_rec_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                 e_rec.encounter_datetime))))
        FROM encounter e_rec
        JOIN form f_rec ON f_rec.form_id = e_rec.form_id AND f_rec.uuid = '4b063fc7-996f-3001-8500-8940e201be8f'
        JOIN obs g_rec ON g_rec.encounter_id = e_rec.encounter_id AND g_rec.voided = 0 AND g_rec.obs_group_id IS NULL
            AND g_rec.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'ce93d393-1df5-587f-bf11-c373eac2ccf4')
        LEFT JOIN obs proc_rec ON proc_rec.obs_group_id = g_rec.obs_id AND proc_rec.voided = 0
            AND proc_rec.concept_id = g_rec.concept_id
        WHERE e_rec.patient_id = p.person_id AND e_rec.voided = 0
          AND NOT EXISTS (
              SELECT 1 FROM encounter later
              WHERE later.patient_id = e_rec.patient_id AND later.form_id = e_rec.form_id AND later.voided = 0
                -- Later by Date of Consultation Visit, else the day it was saved, then the time it was saved (AR-272)
                AND (DATE(COALESCE((SELECT MAX(later_cd.value_datetime) FROM obs later_cd
                               WHERE later_cd.encounter_id = later.encounter_id AND later_cd.voided = 0
                                 AND later_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                              later.encounter_datetime)), later.encounter_datetime, later.encounter_id)
                    > (DATE(COALESCE((SELECT MAX(e_rec_cd.value_datetime) FROM obs e_rec_cd
                                 WHERE e_rec_cd.encounter_id = e_rec.encounter_id AND e_rec_cd.voided = 0
                                   AND e_rec_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                                e_rec.encounter_datetime)), e_rec.encounter_datetime, e_rec.encounter_id)
          )
          -- Not done on Procedures and Outcomes on or after this consultation's day (AR-162)
          AND NOT EXISTS (
              SELECT 1 FROM obs pd
              JOIN encounter pd_e ON pd_e.encounter_id = pd.encounter_id AND pd_e.voided = 0
              LEFT JOIN obs pd_d ON pd_d.encounter_id = pd_e.encounter_id AND pd_d.voided = 0
                  AND pd_d.concept_id = (SELECT concept_id FROM concept WHERE uuid = '6cbb5176-144a-576b-9b3d-c9e9d6bc5f5a')
              WHERE pd.person_id = p.person_id AND pd.voided = 0
                AND pd.concept_id IN ((SELECT concept_id FROM concept WHERE uuid = '46f4af80-b783-59f4-beb1-81144ccf3084'),
                                          (SELECT concept_id FROM concept WHERE uuid = 'bb4a77ee-836a-57e7-a262-632fa22288d2'))
                AND pd.value_coded = proc_rec.value_coded
                AND DATE(COALESCE(pd_d.value_datetime, pd_e.encounter_datetime)) >= DATE(COALESCE((SELECT MAX(e_rec_cd.value_datetime) FROM obs e_rec_cd
                          WHERE e_rec_cd.encounter_id = e_rec.encounter_id AND e_rec_cd.voided = 0
                            AND e_rec_cd.concept_id = (SELECT concept_id FROM concept WHERE uuid = 'c3edefd2-5777-5084-b01e-fd4ca0e40162')),
                         e_rec.encounter_datetime))
          )
          -- A Procedure Type of None records that no intervention is recommended
          AND NOT EXISTS (
              SELECT 1 FROM obs typ
              WHERE typ.obs_group_id = g_rec.obs_id AND typ.voided = 0
                AND typ.concept_id = (SELECT concept_id FROM concept WHERE uuid = '3a576b80-744a-59ee-9515-d9fdca06f3d7')
                AND typ.value_coded = (SELECT concept_id FROM concept WHERE uuid = '1107AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
          )
    )                                                               AS earliest_procedure_due,

    -- Clinics, from the Assigned Cardiac Clinic and Primary Care Clinic location attributes
    MAX(cardiac_loc.name)                                           AS cardiac_clinic,
    MAX(primary_loc.name)                                           AS primary_care_clinic,

    -- The flags whose patient lists the patient is on now; ACT Core gives each list its flag's uuid
    (
        SELECT GROUP_CONCAT(f.name ORDER BY f.name SEPARATOR '|')
        FROM cohort_member cm
        JOIN cohort c ON c.cohort_id = cm.cohort_id AND c.voided = 0
        JOIN patientflags_flag f ON f.uuid = c.uuid AND f.retired = 0
        WHERE cm.patient_id = p.person_id AND cm.voided = 0 AND cm.end_date IS NULL
    )                                                               AS rhd_flags,

    -- Each of those flags with the day the patient joined its list, as name=YYYY-MM-DD
    (
        SELECT GROUP_CONCAT(CONCAT(f.name, '=', DATE(cm.start_date)) ORDER BY f.name SEPARATOR '|')
        FROM cohort_member cm
        JOIN cohort c ON c.cohort_id = cm.cohort_id AND c.voided = 0
        JOIN patientflags_flag f ON f.uuid = c.uuid AND f.retired = 0
        WHERE cm.patient_id = p.person_id AND cm.voided = 0 AND cm.end_date IS NULL
    )                                                               AS rhd_flag_dates,

    -- Registry consent, from the Consent Given person attribute; empty when it was never recorded
    CASE MAX(consent_answer.uuid)
        WHEN '1065AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'Yes'
        WHEN '1066AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' THEN 'No'
    END                                                             AS consent_given,

    p.uuid                                                          AS patient_uuid

FROM patient_program pp

-- Only the RHD Registry program
JOIN program pw ON pw.program_id = pp.program_id AND pw.retired = 0
    AND pw.uuid = '7d73e143-a550-5a9d-aecd-dd771add098d'

JOIN patient pat ON pat.patient_id = pp.patient_id AND pat.voided = 0
JOIN person p    ON p.person_id    = pp.patient_id  AND p.voided = 0

LEFT JOIN person_name pn ON pn.person_id = p.person_id AND pn.voided = 0 AND pn.preferred = 1

-- RHD ID
LEFT JOIN patient_identifier rhd_id
    ON rhd_id.patient_id = p.person_id AND rhd_id.voided = 0
    AND rhd_id.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type
                                   WHERE uuid = '240f85fa-46e1-540e-9234-2796c623f7ea')
-- Alternate ID, which registration records; an External Patient ID only when there is none
LEFT JOIN patient_identifier alt_id
    ON alt_id.patient_id = p.person_id AND alt_id.voided = 0
    AND alt_id.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type
                                   WHERE uuid = '060a2595-da89-5509-8cf4-645a8e50ad8a')
LEFT JOIN patient_identifier ext_id
    ON ext_id.patient_id = p.person_id AND ext_id.voided = 0
    AND ext_id.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type
                                   WHERE uuid = '810bfaee-85de-5a81-b79c-954774076594')
-- National ID
LEFT JOIN patient_identifier nat_id
    ON nat_id.patient_id = p.person_id AND nat_id.voided = 0
    AND nat_id.identifier_type = (SELECT patient_identifier_type_id FROM patient_identifier_type
                                   WHERE uuid = 'fdd6f720-743b-57fc-915a-87c0f571097b')

-- Person attributes
LEFT JOIN person_attribute pa_phone
    ON pa_phone.person_id = p.person_id AND pa_phone.voided = 0
    AND pa_phone.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                              WHERE name = 'Telephone Number' LIMIT 1)
LEFT JOIN person_attribute pa_village
    ON pa_village.person_id = p.person_id AND pa_village.voided = 0
    AND pa_village.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                                WHERE uuid = '695f2990-236f-5d7c-b8aa-ddbdb22400f4')
LEFT JOIN person_attribute pa_cardiac
    ON pa_cardiac.person_id = p.person_id AND pa_cardiac.voided = 0
    AND pa_cardiac.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                                WHERE uuid = 'fe261119-2911-5b36-be40-8f9827826987')
LEFT JOIN location cardiac_loc ON cardiac_loc.location_id = pa_cardiac.value
LEFT JOIN location primary_loc ON primary_loc.location_id = pa_village.value
LEFT JOIN person_attribute pa_consent
    ON pa_consent.person_id = p.person_id AND pa_consent.voided = 0
    AND pa_consent.person_attribute_type_id = (SELECT person_attribute_type_id FROM person_attribute_type
                                                WHERE uuid = 'e15bf9b7-249e-5d75-907d-937b8d9b0c46')
LEFT JOIN concept consent_answer ON consent_answer.concept_id = pa_consent.value
LEFT JOIN actcore_prophylaxis_adherence adh ON adh.patient_id = p.person_id

WHERE
    pp.voided = 0
    AND NOT EXISTS (
        SELECT 1 FROM patient_program later
        WHERE later.patient_id = pp.patient_id AND later.program_id = pp.program_id AND later.voided = 0
          AND (later.date_enrolled > pp.date_enrolled
               OR (later.date_enrolled = pp.date_enrolled AND later.patient_program_id > pp.patient_program_id))
    )
    AND DATE(pp.date_enrolled) >= @startDate
    AND DATE(pp.date_enrolled) <= @endDate

GROUP BY pp.patient_program_id, pp.date_enrolled, pp.date_completed, p.person_id, p.gender, p.birthdate, p.dead, p.uuid

ORDER BY rhd_id, full_name
