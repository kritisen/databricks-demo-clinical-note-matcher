# Databricks notebook source
# MAGIC %md
# MAGIC # 04 · (Optional) Create the Genie space
# MAGIC Stands up a Genie space over the gold tables so non-technical staff can ask questions like
# MAGIC *"show me all veteran-status mismatches this month"* in plain English.
# MAGIC
# MAGIC Requires a SQL warehouse. Run notebooks 01 and 02 first.

# COMMAND ----------

dbutils.widgets.text("catalog", "main")
dbutils.widgets.text("schema", "clinical_match_demo")
dbutils.widgets.text("warehouse_id", "")
CATALOG = dbutils.widgets.get("catalog")
SCHEMA = dbutils.widgets.get("schema")
WAREHOUSE_ID = dbutils.widgets.get("warehouse_id")
assert WAREHOUSE_ID, "Set the warehouse_id widget to a SQL warehouse ID."

# COMMAND ----------

import json, uuid, requests

ctx = dbutils.notebook.entry_point.getDbutils().notebook().getContext()
HOST = "https://" + ctx.browserHostName().get()
TOKEN = ctx.apiToken().get()
HDRS = {"Authorization": f"Bearer {TOKEN}"}

def t(name):
    return {"identifier": f"{CATALOG}.{SCHEMA}.{name}"}

def hid():
    return uuid.uuid4().hex

instr = (
    "This space helps a clinical data-integrity analyst find records where an AI comparison of the "
    "unstructured clinical note disagrees with the structured Caboodle/Epic fields. "
    "Primary table: mismatch_flags (one row per patient encounter). Boolean columns veteran_mismatch, "
    "diagnosis_mismatch, cpt_mismatch indicate a specific disagreement; use them to filter. "
    "structured_vet vs note_vet compares veteran status. dx_similarity and cpt_similarity are 0-1 semantic "
    "similarity scores between the note and the coded description; LOWER means a bigger discrepancy "
    "(anything under 0.72 was flagged). note_text is the original clinical note for evidence. "
    "When asked for mismatches or flags default to rows where at least one of the three _mismatch booleans "
    "is true. Always show patient_id, patient_name and the relevant note vs structured values."
)

serialized = {
    "version": 2,
    "data_sources": {"tables": sorted(
        [t("mismatch_flags"), t("caboodle_flowsheet"), t("clinical_notes")],
        key=lambda x: x["identifier"])},
    "instructions": {"text_instructions": [{"id": hid(), "content": [instr]}]},
}

payload = {
    "title": "Clinical Data Mismatch — Genie",
    "description": "Ask in plain English about clinical-note vs structured-field mismatches (veteran status, diagnosis, CPT).",
    "warehouse_id": WAREHOUSE_ID,
    "serialized_space": json.dumps(serialized),
}

resp = requests.post(f"{HOST}/api/2.0/genie/spaces", headers=HDRS, json=payload)
resp.raise_for_status()
space = resp.json()
sid = space.get("space_id") or space.get("id")
print("Genie space created:", sid)
print(f"URL: {HOST}/genie/rooms/{sid}")
