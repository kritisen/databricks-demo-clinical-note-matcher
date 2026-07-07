-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 03 · Demo walkthrough
-- MAGIC The two moments reviewers always ask about, shown live:
-- MAGIC 1. **Where the AI extraction happens** (`ai_extract`)
-- MAGIC 2. **Where the note-vs-field matching happens** (`ai_similarity` + `ai_classify`)
-- MAGIC
-- MAGIC Covers **all three** mismatch types — veteran status, diagnosis, CPT.

-- COMMAND ----------

USE CATALOG IDENTIFIER(:catalog);
USE SCHEMA IDENTIFIER(:schema);

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## 0. Two inputs, one patient
-- MAGIC Patient 1000 is a planted **veteran-status** case: structured says No, the note says veteran.

-- COMMAND ----------

SELECT s.patient_id, s.veteran_status AS structured_vet, s.diagnosis_desc, s.cpt_desc, n.note_text
FROM caboodle_flowsheet s JOIN clinical_notes n USING (patient_id)
WHERE s.patient_id = 1000;

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## 1. ⭐ WHERE ai_extract IS CALLED
-- MAGIC One function; runs on Model Serving inside the workspace — no external API, no data egress.

-- COMMAND ----------

SELECT patient_id,
       ai_extract(note_text, array('veteran_status', 'diagnosis', 'procedure_or_test')) AS extracted
FROM clinical_notes
WHERE patient_id IN (1000, 1018, 1030)   -- one veteran, one diagnosis, one CPT planted case
ORDER BY patient_id;

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## 2. ⭐ WHERE THE MATCHING HAPPENS
-- MAGIC First, `ai_similarity` in isolation — a wording match scores high, a wrong procedure scores low.

-- COMMAND ----------

SELECT
  ai_similarity('stage 3 chronic kidney disease', 'Chronic kidney disease, stage 3') AS same_dx_high_score,
  ai_similarity('comprehensive metabolic panel',  'Echocardiography, transthoracic') AS wrong_cpt_low_score;

-- COMMAND ----------

-- MAGIC %md
-- MAGIC Now the full matching logic on three patients — each lights up a different mismatch type.

-- COMMAND ----------

SELECT
  s.patient_id, s.patient_name,
  CASE WHEN ai_classify(n.note_vet_raw, array('is a military veteran', 'is not a military veteran'))
            = 'is a military veteran' THEN 'Yes' ELSE 'No' END      AS note_vet,
  s.veteran_status                                                  AS structured_vet,
  round(ai_similarity(n.note_diagnosis, s.diagnosis_desc), 3)       AS dx_similarity,
  round(ai_similarity(n.note_procedure, s.cpt_desc), 3)             AS cpt_similarity,
  (s.veteran_status <> CASE WHEN ai_classify(n.note_vet_raw, array('is a military veteran', 'is not a military veteran'))
            = 'is a military veteran' THEN 'Yes' ELSE 'No' END)     AS veteran_mismatch,
  (ai_similarity(n.note_diagnosis, s.diagnosis_desc) < 0.72)        AS diagnosis_mismatch,
  (ai_similarity(n.note_procedure, s.cpt_desc)      < 0.72)         AS cpt_mismatch
FROM caboodle_flowsheet s
JOIN notes_normalized n USING (patient_id)
WHERE s.patient_id IN (1000, 1018, 1030)
ORDER BY s.patient_id;

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## 3. What Sarah's team sees
-- MAGIC Only flagged records, with the note as evidence and the similarity score as justification.

-- COMMAND ----------

SELECT patient_id, patient_name, mismatch_types,
       structured_vet, note_vet, diagnosis_desc, note_diagnosis, dx_similarity,
       cpt_desc, note_procedure, cpt_similarity, note_text
FROM v_mismatches
WHERE any_mismatch
ORDER BY encounter_date;
