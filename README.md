# Clinical Note vs. Structured Data Matcher

A Databricks demo that catches **billing and compliance risk hiding in clinical notes**: when a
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
| `src/02_build_pipeline.sql` | Silver + Gold — **where `ai_extract` and `ai_similarity` are called** |
| `src/03_demo_walkthrough.sql` | Presenter notebook: shows extraction + matching live, all three mismatch types |
| `src/04_setup_genie.py` | Optional — stands up the Genie space over the gold tables |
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
2. `02_build_pipeline`  — runs the AI functions, builds the flags
3. `03_demo_walkthrough`— presenter script for the demo
4. `04_setup_genie`     — optional Genie space (set `warehouse_id` too)

> **Catalog note:** the dashboard file (`src/clinical_mismatch.lvdash.json`) references
> `main.clinical_match_demo`. If you deploy into a different catalog or schema, find-and-replace
> that prefix in the JSON before `bundle deploy`, or keep the defaults.

## Run the demo (≈8 min)

1. **Dashboard** — "150 encounters, 22 flagged." Point at the by-type breakdown.
2. **Evidence table** — patient 1000: structured `veteran_status = No`, note says "veteran"; dx/CPT left clean.
3. **`ai_extract` (notebook 03, §1)** — run it live; note stays in-workspace.
4. **Matching (notebook 03, §2)** — `ai_similarity` scores a wording match high, a wrong procedure low; full logic lights up all three types.
5. **Genie** — ask *"show me all veteran-status mismatches with the clinical note as evidence."*
6. **Alert** — daily notification to the team; Epic workqueue write-back is the phase-2 roadmap.

## Extending it

- **Ingest real PDF notes**: add `ai_parse_document()` over a UC Volume ahead of `ai_extract` for the "straight out of Epic" story.
- **Real-time**: swap the batch build for a Lakeflow streaming job that runs as notes are signed.
- **Write-back**: push confirmed flags into an Epic workqueue via a downstream job.

---
*Built as a Databricks Field Engineering demo. Synthetic data only.*
