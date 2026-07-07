-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 02 · Build the matching pipeline
-- MAGIC Silver + Gold layers, built entirely with Databricks **AI functions** running on Model Serving
-- MAGIC (data never leaves the workspace):
-- MAGIC - `ai_extract`   — pull entities out of the free-text note
-- MAGIC - `ai_classify`  — normalize the note's veteran phrasing to Yes/No
-- MAGIC - `ai_similarity`— semantically compare note wording vs. the coded description
-- MAGIC
-- MAGIC > Set the `catalog` / `schema` widgets to match notebook 01 before running.

-- COMMAND ----------

-- MAGIC %md Set target (widgets default to main / clinical_match_demo)

-- COMMAND ----------

USE CATALOG IDENTIFIER(:catalog);
USE SCHEMA IDENTIFIER(:schema);

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## Silver ⭐ — WHERE ai_extract IS CALLED
-- MAGIC One function turns each unstructured note into a typed struct. This builds `notes_extracted`.

-- COMMAND ----------

CREATE OR REPLACE TABLE notes_extracted AS
SELECT
  patient_id,
  note_date,
  note_text,
  ai_extract(note_text, array('veteran_status', 'diagnosis', 'procedure_or_test')) AS extracted
FROM clinical_notes;

SELECT patient_id, extracted.veteran_status, extracted.diagnosis, extracted.procedure_or_test
FROM notes_extracted ORDER BY patient_id LIMIT 5;

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## Silver+ — normalize veteran phrasing with ai_classify
-- MAGIC The note says "honorable discharge", "Veteran of the US Air Force", etc. `ai_classify` maps that
-- MAGIC free text to a clean Yes/No. **Descriptive labels matter** — bare 'Yes'/'No' misclassifies; the
-- MAGIC self-describing labels below are reliable.

-- COMMAND ----------

CREATE OR REPLACE TABLE notes_normalized AS
SELECT
  e.patient_id, e.note_date, e.note_text,
  e.extracted.veteran_status    AS note_vet_raw,
  e.extracted.diagnosis         AS note_diagnosis,
  e.extracted.procedure_or_test AS note_procedure,
  CASE
    WHEN e.extracted.veteran_status IS NULL OR trim(e.extracted.veteran_status) = '' THEN 'Unknown'
    WHEN ai_classify(e.extracted.veteran_status,
           array('is a military veteran', 'is not a military veteran')) = 'is a military veteran' THEN 'Yes'
    ELSE 'No'
  END AS note_vet_norm
FROM notes_extracted e;

SELECT patient_id, note_vet_raw, note_vet_norm, note_diagnosis, note_procedure
FROM notes_normalized ORDER BY patient_id LIMIT 6;

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## Gold ⭐ — WHERE THE MATCHING HAPPENS
-- MAGIC Three comparisons → three flags:
-- MAGIC - **veteran**: normalized note value vs. structured field (direct compare)
-- MAGIC - **diagnosis / cpt**: `ai_similarity` score (0–1) between note wording and coded description; **< 0.72 = flag**
-- MAGIC
-- MAGIC `ai_similarity` is what separates a wording difference ("stage 3 CKD" ≈ "Chronic kidney disease, stage 3", ~0.96)
-- MAGIC from a real error (metabolic panel vs. echocardiogram, ~0.52).

-- COMMAND ----------

-- The similarity engine in isolation: a wording match scores high, a wrong procedure scores low.
SELECT
  ai_similarity('stage 3 chronic kidney disease', 'Chronic kidney disease, stage 3') AS same_dx_high_score,
  ai_similarity('comprehensive metabolic panel',  'Echocardiography, transthoracic') AS wrong_cpt_low_score;

-- COMMAND ----------

CREATE OR REPLACE TABLE mismatch_flags AS
WITH scored AS (
  SELECT
    s.patient_id, s.patient_name, s.encounter_date,
    s.veteran_status AS structured_vet, n.note_vet_norm AS note_vet, n.note_vet_raw,
    s.diagnosis_code, s.diagnosis_desc, n.note_diagnosis,
    s.cpt_code, s.cpt_desc, n.note_procedure,
    ai_similarity(n.note_diagnosis, s.diagnosis_desc)                           AS dx_similarity,
    CASE WHEN n.note_procedure IS NULL THEN NULL
         ELSE ai_similarity(n.note_procedure, s.cpt_desc) END                   AS cpt_similarity,
    n.note_text
  FROM caboodle_flowsheet s
  JOIN notes_normalized n USING (patient_id)
)
SELECT
  patient_id, patient_name, encounter_date,
  (note_vet <> 'Unknown' AND note_vet <> structured_vet)  AS veteran_mismatch,
  (dx_similarity  IS NOT NULL AND dx_similarity  < 0.72)  AS diagnosis_mismatch,
  (cpt_similarity IS NOT NULL AND cpt_similarity < 0.72)  AS cpt_mismatch,
  structured_vet, note_vet, note_vet_raw,
  diagnosis_code, diagnosis_desc, note_diagnosis, round(dx_similarity, 3)  AS dx_similarity,
  cpt_code, cpt_desc, note_procedure, round(cpt_similarity, 3) AS cpt_similarity,
  note_text
FROM scored;

-- COMMAND ----------

-- Flat view for dashboard + Genie: adds any_mismatch + a human-readable type list
CREATE OR REPLACE VIEW v_mismatches AS
SELECT *,
  (veteran_mismatch OR diagnosis_mismatch OR cpt_mismatch) AS any_mismatch,
  concat_ws(', ',
    CASE WHEN veteran_mismatch  THEN 'Veteran status' END,
    CASE WHEN diagnosis_mismatch THEN 'Diagnosis code' END,
    CASE WHEN cpt_mismatch       THEN 'CPT code' END) AS mismatch_types
FROM mismatch_flags;

SELECT count(*) AS total, sum(CASE WHEN any_mismatch THEN 1 ELSE 0 END) AS flagged FROM v_mismatches;

-- COMMAND ----------

-- MAGIC %md
-- MAGIC ## Validate against the hidden answer key
-- MAGIC Confirms the pipeline caught the planted mismatches (expect a clean diagonal: no false pos/neg).

-- COMMAND ----------

SELECT g.is_planted_mismatch AS planted, v.any_mismatch AS detected, count(*) AS n
FROM v_mismatches v JOIN _ground_truth g USING (patient_id)
GROUP BY 1, 2 ORDER BY 1, 2;
