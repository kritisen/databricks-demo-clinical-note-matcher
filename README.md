# Clinical Note vs. Structured Data Matcher

A Databricks solution that catches **billing and compliance risk hiding in clinical notes**: when a
signed clinical note contradicts the structured Epic/Caboodle fields, the pipeline raises a flag with
the note as evidence.

It compares three fields per encounter:

| Field | How it's matched |
|-------|------------------|
| **Veteran status** | `ai_extract` pulls it from the note → `ai_classify` normalizes to Yes/No → direct compare |
| **Diagnosis code** | `ai_similarity` scores note wording vs. the coded ICD-10 description (< 0.72 = flag) |
| **CPT code** | `ai_similarity` scores note wording vs. the coded CPT description (< 0.72 = flag) |

Everything runs on **Databricks AI Functions** backed by Model Serving — patient data never leaves the
workspace security boundary. No external LLM API, no Python glue, no data egress.

> All data is **synthetic** and generated locally. There is no real PHI in this repo.

## Architecture

```
Bronze                        Silver                              Gold
──────────────                ──────────────────────────          ─────────────────
caboodle_flowsheet   ─┐       notes_extracted   (ai_extract)       mismatch_flags ─► AI/BI Dashboard
(structured fields)   ├──►    notes_normalized  (ai_classify) ──►  v_mismatches   ─► SQL Alert
clinical_notes       ─┘                                            (ai_similarity)  ─► Genie space
(unstructured notes)
```

## What's in the box

| Path | What it is |
|------|-----------|
| `src/01_generate_data.py` | Generates the synthetic Bronze tables + hidden answer key (seeded, ~15% planted mismatches) |
| `src/02_build_pipeline.sql` | Silver + Gold — **where `ai_extract` and `ai_similarity` are called**, plus a validation step |
| `src/03_setup_genie.py` | Optional — stands up the Genie space over the gold tables |
| `src/clinical_mismatch.lvdash.json` | The AI/BI dashboard definition |
| `resources/dashboard.yml` | Bundle resource that deploys the dashboard |
| `databricks.yml` | Asset Bundle config (parameterized catalog / schema / warehouse) |

## Prerequisites

- A Databricks workspace with **Unity Catalog** and **AI Functions** (`ai_extract`, `ai_classify`, `ai_similarity`) enabled — available on serverless SQL.
- A **SQL warehouse** (serverless recommended) for the dashboard and Genie space.
- [Databricks CLI](https://docs.databricks.com/dev-tools/cli/) `>= 0.230`, authenticated:
  ```bash
  databricks auth login --host https://<your-workspace>.cloud.databricks.com --profile <profile>
  ```

## Deploy

```bash
# 1. Clone
git clone <THIS_REPO_URL> && cd clinical-note-matcher-demo

# 2. Deploy the bundle (uploads notebooks + dashboard). Override the target vars for your workspace:
databricks bundle deploy -t dev \
  --var="catalog=main" \
  --var="schema=clinical_match_demo" \
  --var="warehouse_id=<YOUR_WAREHOUSE_ID>" \
  -p <profile>
```

Then run the notebooks **in order** from the workspace (they're uploaded under the bundle's files path).
Each notebook has `catalog` / `schema` widgets — set them to match your deploy vars:

1. `01_generate_data`   — creates the tables (set `catalog`, `schema`)
2. `02_build_pipeline`  — runs the AI functions, builds the flags, validates the results
3. `03_setup_genie`     — optional Genie space (set `warehouse_id` too)

> **Catalog note:** the dashboard file (`src/clinical_mismatch.lvdash.json`) references
> `main.clinical_match_demo`. If you deploy into a different catalog or schema, find-and-replace
> that prefix in the JSON before `bundle deploy`, or keep the defaults.

## Walkthrough of the key elements

Once deployed, these are the pieces worth looking at, in order:

1. **Inputs** — `caboodle_flowsheet` (structured fields) and `clinical_notes` (free text): the same patient, two systems that can disagree.
2. **`ai_extract` (notebook `02`, Silver section)** — one function turns each unstructured note into structured fields, running on Model Serving inside the workspace.
3. **The matching logic (notebook `02`, Gold section)** — `ai_similarity` scores a wording match high and a wrong procedure low; `ai_classify` normalizes veteran phrasing. All three mismatch types are flagged, with the note kept as evidence and the score as justification.
4. **Dashboard** — the review surface for the data-integrity team: counts by type, per-day trend, and the flagged-records table.
5. **Genie** — ask questions in plain English, e.g. *"show me all veteran-status mismatches with the clinical note as evidence."*
6. **Alert** — a daily notification when new mismatches appear (see notes below on cadence).

## Extending it

- **Ingest real PDF notes**: add `ai_parse_document()` over a UC Volume ahead of `ai_extract` to work from the signed PDF note directly.
- **Real-time**: swap the batch build for a Lakeflow streaming job that runs as notes are signed.
- **Write-back**: push confirmed flags into an Epic workqueue via a downstream job.

---
*Synthetic data only — no real patient information.*
