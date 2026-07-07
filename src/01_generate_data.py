# Databricks notebook source
# MAGIC %md
# MAGIC # 01 · Generate synthetic clinical data
# MAGIC Creates the two **Bronze** inputs plus a hidden answer key:
# MAGIC - `caboodle_flowsheet` — structured Epic/Caboodle fields (source of record for billing)
# MAGIC - `clinical_notes` — unstructured signed progress notes
# MAGIC - `_ground_truth` — which records were deliberately corrupted (for validating the pipeline)
# MAGIC
# MAGIC ~15% of records are seeded with a contradiction between the note and the structured field
# MAGIC (veteran status flipped, diagnosis code swapped, or CPT code swapped). Everything is synthetic —
# MAGIC no real patient data.

# COMMAND ----------

dbutils.widgets.text("catalog", "main")
dbutils.widgets.text("schema", "clinical_match_demo")
CATALOG = dbutils.widgets.get("catalog")
SCHEMA = dbutils.widgets.get("schema")

spark.sql(f"CREATE CATALOG IF NOT EXISTS {CATALOG}")
spark.sql(f"CREATE SCHEMA IF NOT EXISTS {CATALOG}.{SCHEMA}")
spark.sql(f"USE CATALOG {CATALOG}")
spark.sql(f"USE SCHEMA {SCHEMA}")
print(f"Target: {CATALOG}.{SCHEMA}")

# COMMAND ----------

import random
from datetime import date
from pyspark.sql import Row

random.seed(42)  # deterministic — identical output every run

# (icd10, dx_desc, cpt, cpt_desc, note_dx_phrase, note_proc_phrase) — realistic pairings
CONDITIONS = [
    ("E11.9", "Type 2 diabetes mellitus without complications", "99214", "Office visit, established patient, moderate complexity", "type 2 diabetes", "a moderate-complexity follow-up office visit"),
    ("I10", "Essential (primary) hypertension", "93000", "Electrocardiogram, routine ECG with interpretation", "essential hypertension", "a routine ECG"),
    ("J44.9", "Chronic obstructive pulmonary disease, unspecified", "94010", "Spirometry, complete", "COPD", "spirometry testing"),
    ("M54.5", "Low back pain", "72110", "Radiologic exam, lumbar spine, minimum 4 views", "chronic low back pain", "a 4-view lumbar spine X-ray"),
    ("N18.3", "Chronic kidney disease, stage 3", "80053", "Comprehensive metabolic panel", "stage 3 chronic kidney disease", "a comprehensive metabolic panel"),
    ("F32.9", "Major depressive disorder, single episode", "90834", "Psychotherapy, 45 minutes", "major depressive disorder", "a 45-minute psychotherapy session"),
    ("K21.9", "Gastro-esophageal reflux disease without esophagitis", "43239", "Upper GI endoscopy with biopsy", "GERD", "an upper GI endoscopy with biopsy"),
    ("I48.91", "Unspecified atrial fibrillation", "93306", "Echocardiography, transthoracic, complete", "atrial fibrillation", "a transthoracic echocardiogram"),
]
VET_YES = [
    "The patient is a veteran who served in the US Army for 6 years.",
    "Patient reports prior military service in the Navy, honorably discharged.",
    "He is a Marine Corps veteran with two deployments overseas.",
    "Veteran of the US Air Force; enrolled in VA benefits.",
]
VET_NO = [
    "The patient has no history of military service.",
    "No prior armed forces service reported.",
    "Patient is a lifelong civilian, no military background.",
    "Denies any military service history.",
]
FIRST = ["James","Mary","Robert","Patricia","John","Jennifer","Michael","Linda","David","Barbara","William","Elizabeth","Richard","Susan","Joseph","Jessica","Thomas","Karen","Charles","Nancy","Maria","Jose","Wei","Fatima","Ahmed","Priya","Chen","Olga","Kwame","Sofia"]
LAST = ["Smith","Johnson","Williams","Brown","Jones","Garcia","Miller","Davis","Rodriguez","Martinez","Hernandez","Lopez","Gonzalez","Wilson","Anderson","Thomas","Taylor","Moore","Jackson","Martin","Lee","Perez","Thompson","White","Harris","Sanchez","Clark","Ramirez","Lewis","Robinson"]

N = 150
MISMATCH_RATE = 0.15

idxs = list(range(N)); random.shuffle(idxs)
mismatch_idx = set(idxs[: int(N * MISMATCH_RATE)])
mtypes = {i: ["veteran", "diagnosis", "cpt"][j % 3] for j, i in enumerate(sorted(mismatch_idx))}

struct_rows, note_rows, truth_rows = [], [], []
for i in range(N):
    pid = 1000 + i
    name = f"{random.choice(FIRST)} {random.choice(LAST)}"
    icd, dxdesc, cpt, cptdesc, note_dx, note_proc = random.choice(CONDITIONS)
    vet_truth = random.choice([True, False])
    enc = date(2026, 6, random.randint(1, 28))

    s_icd, s_dxdesc, s_cpt, s_cptdesc = icd, dxdesc, cpt, cptdesc
    s_vet = "Yes" if vet_truth else "No"
    planted = None
    mt = mtypes.get(i)
    if mt == "veteran":
        s_vet = "No" if vet_truth else "Yes"; planted = "veteran_status"
    elif mt == "diagnosis":
        o = random.choice([c for c in CONDITIONS if c[0] != icd]); s_icd, s_dxdesc = o[0], o[1]; planted = "diagnosis"
    elif mt == "cpt":
        o = random.choice([c for c in CONDITIONS if c[2] != cpt]); s_cpt, s_cptdesc = o[2], o[3]; planted = "cpt"

    vet_sentence = random.choice(VET_YES if vet_truth else VET_NO)
    note = (f"Progress Note — {enc.isoformat()}. {name} presented for {note_dx}. {vet_sentence} "
            f"Assessment consistent with {note_dx}. Plan: {note_proc}. Patient tolerated well; follow-up in 3 months.")

    struct_rows.append(Row(patient_id=pid, patient_name=name, veteran_status=s_vet, diagnosis_code=s_icd,
                           diagnosis_desc=s_dxdesc, cpt_code=s_cpt, cpt_desc=s_cptdesc, encounter_date=enc))
    note_rows.append(Row(patient_id=pid, note_date=enc, author=f"Dr. {random.choice(LAST)}", note_text=note))
    truth_rows.append(Row(patient_id=pid, is_planted_mismatch=planted is not None, planted_type=planted))

print(f"{N} patients, {len(mismatch_idx)} planted mismatches")

# COMMAND ----------

spark.createDataFrame(struct_rows).write.mode("overwrite").saveAsTable("caboodle_flowsheet")
spark.createDataFrame(note_rows).write.mode("overwrite").saveAsTable("clinical_notes")
spark.createDataFrame(truth_rows).write.mode("overwrite").saveAsTable("_ground_truth")

spark.sql("ALTER TABLE caboodle_flowsheet SET TBLPROPERTIES ('comment'='Structured Epic/Caboodle flowsheet fields (source of record for billing)')")
spark.sql("ALTER TABLE clinical_notes SET TBLPROPERTIES ('comment'='Unstructured signed clinical progress notes')")

display(spark.sql("SELECT (SELECT count(*) FROM caboodle_flowsheet) AS structured, "
                  "(SELECT count(*) FROM clinical_notes) AS notes, "
                  "(SELECT count(*) FROM _ground_truth WHERE is_planted_mismatch) AS planted"))

# COMMAND ----------

# MAGIC %md
# MAGIC Bronze layer loaded. Next: **02_build_pipeline** runs `ai_extract` + `ai_similarity` and builds the flags.
