# CLAUDE.md

Guidance for Claude (and Claude Code) when working in this repository.
Read this fully before making changes. Update the phase checklist at the
bottom every time a phase is completed -- that checklist is the source of
truth for "where did I leave off."

## Project overview

**AUSRetail Analytics Platform** -- a real-data Australian e-commerce
pipeline built as a portfolio piece for entry-level data engineer roles.
It demonstrates the full stack a real DE job touches: a transactional
source database (seeded from a real Kaggle dataset), a data lake, a
warehouse, dbt transformations with explicit data-quality handling,
orchestration (both local and deployed-for-free), CI/CD,
infrastructure-as-code, a public dashboard, and generated data docs.

Every service used has a genuine free tier at this project's data volume.
Do not add Azure Synapse, Databricks, or any paid-by-default service without
flagging it to the user first and confirming they want to accept the cost.

**How this differs from a Data Analyst project (keep this framing for
interviews):** a DA is handed data and produces one insight/dashboard from
it, often cleaning by hand. This project builds the automated, tested,
repeatable *system* that produces clean data every day without anyone
touching it -- the dashboard at the end is proof the system works, not
the point of the project. When explaining this project out loud, always
lead with the pipeline/automation/testing, not the chart.

## Data source

**Primary dataset (confirmed):** "Online Retail Data" on Kaggle
(https://www.kaggle.com/datasets/carrie1/ecommerce-data), saved locally as
`seed/raw_kaggle_data/data.csv`. 541,909 rows, one row per order line item:
`InvoiceNo, StockCode, Description, Quantity, InvoiceDate, UnitPrice,
CustomerID, Country`.

**Why this dataset (decision log):** the originally planned "Australian
retail sales data" set on Kaggle turned out to be pre-aggregated business
profiles (500 rows, one per business/location, fields like "Daily Average
Sales" and "Customer Satisfaction: Good/Bad") with no order-level grain at
all -- nothing for dbt/warehouse modeling to do. Switched to this dataset
per the fallback plan below. Confirmed row-level via inspection: 25,900
unique invoices, 135,080 null `CustomerID` (~25%), 1,454 null
`Description`, 5,268 duplicate rows, 9,288 cancelled orders (`InvoiceNo`
starting with `C`), 10,624 negative-quantity rows (returns).

**Known trade-off -- geography mismatch:** this dataset is UK-based (10
countries present, `Country` is overwhelmingly "United Kingdom"), not
Australian, despite the project's "AUSRetail" name. Decision: keep the
dataset (it's the strongest row-level, real-messiness option available)
and adjust the story instead of the data -- see "External API" below and
frame the README as an Australian-based analyst working with a global
online retail dataset, not literally Australian transactions.

Fallback datasets considered if this one is ever swapped again:
"Online Sales Dataset" (https://www.kaggle.com/datasets/yusufdelikkaya/online-sales-dataset).

This is a real, messy, imperfect dataset on purpose -- do not swap it for
synthetic/Faker data. Handling real-world data quality issues honestly is
a stronger portfolio story than clean synthetic data. See "Data quality
handling strategy" below for how to treat nulls, duplicates, and bad rows.

## Why each piece exists (read this before changing architecture)

- **Azure SQL Database (DB #1, "app_db"):** loaded once from the Kaggle CSV,
  standing in for a real production OLTP system. Free forever: 100,000
  vCore-seconds + 32 GB/month, per database.
- **External API (TBD -- pick one matching the UK-dominant data, not an
  Australia-specific API):** demonstrates real-world API integration on top
  of the Kaggle base data. Since the dataset is UK-based, prefer something
  like the Bank of England exchange rate API or a UK bank-holidays API
  over RBA/data.gov.au, so the enrichment is logically coherent with the
  transactions it's joined to.
- **Azure Blob Storage:** raw landing zone (bronze). Never mutate files
  here -- only ever add new dated extracts. This is the audit trail. The
  Kaggle CSV lands here raw and untouched, exactly as downloaded, before
  any cleaning happens.
- **Azure SQL Database (DB #2, "analytics_db"):** the warehouse. Kept as a
  *separate* database from app_db, deliberately, to mirror the real-world
  separation between an operational system and an analytics system.
- **dbt Core (dbt-sqlserver adapter):** transformation layer. staging ->
  intermediate -> marts. This is where cleaning AND business logic live --
  never clean data by hand in the source file. See data quality section.
- **Airflow (Docker, local):** shows orchestration skill and produces DAG
  screenshots for the README. This is NOT what runs the live schedule --
  see below.
- **GitHub Actions scheduled workflow:** the actual free, always-on
  production trigger. Runs the same ingestion -> load -> dbt sequence daily,
  without needing a paid always-on server. Airflow and this workflow should
  stay logically identical -- if you change the pipeline steps, update both.
- **Terraform:** provisions the two Azure SQL DBs and the Blob container.
  Infra should never be created by hand in the Azure portal -- always
  `terraform apply`, so the setup is reproducible and documented.
- **Power BI Desktop + Publish to web:** the dashboard. Publish to web makes
  the report link publicly viewable -- acceptable here since the Kaggle
  dataset is already public. Never publish real personal/private data this way.
- **dbt docs on GitHub Pages:** acts as the project's data catalog
  (governance-lite) and is also a genuinely deployed, live artifact you can
  link from your resume. Document data-quality assumptions here (see below).
- **Azure Data Factory:** intentionally NOT part of the core pipeline. Its
  free tier is only 5 low-frequency activities/month, which a real daily
  pipeline exceeds immediately. If added at all, it must be a small,
  isolated, optional exercise (Phase 11) kept within that free limit, and
  never wired into the main scheduled flow.

## Data quality handling strategy (the Kaggle data WILL be messy)

Do not clean the source file manually before loading it. Handle messiness
inside the pipeline, visibly and repeatably:

1. **Raw layer stays raw.** The Kaggle CSV lands in Blob and app_db exactly
   as downloaded -- nulls, duplicates, bad types and all.
2. **All cleaning happens in dbt staging models**, as explicit SQL, e.g.
   `COALESCE()` for nulls, `ROW_NUMBER()` dedup for duplicate order IDs,
   explicit `CAST`/`TRY_CAST` for type issues. Every cleaning rule should be
   readable in the model SQL, not applied invisibly beforehand.
3. **Quarantine, don't silently drop.** Rows that fail key checks (e.g. no
   customer_id, negative price with no clear explanation) go into a
   `stg_orders_rejected` table with a `rejection_reason` column, instead of
   disappearing. This is a genuinely senior-looking move for an entry-level
   project -- keep it.
4. **Use dbt tests to quantify quality, not just enforce it.** E.g. a test
   that warns (not fails) if more than 5% of rows have a null customer_id,
   so data quality is measured over time, not just pass/fail.
5. **Document assumptions in dbt docs.** E.g. "orders with negative quantity
   were treated as returns, not deleted" -- write these down; they're exactly
   what interviewers ask about.

## Repository structure

```
.
├── infra/                         # Terraform: Azure SQL DBs + Blob container
│   └── main.tf
├── seed/
│   ├── raw_kaggle_data/             # downloaded CSV lives here (gitignored if large)
│   └── load_kaggle_dataset.py       # one-time load: CSV -> app_db, AS-IS (no cleaning)
├── ingestion/
│   ├── extract_oltp.py              # watermark-based extract from app_db -> Blob
│   └── extract_enrichment.py        # external API pull -> Blob
├── loading/
│   └── load_to_warehouse.py         # Blob raw files -> analytics_db staging
├── dbt_project/
│   ├── models/
│   │   ├── staging/                  # cleaning + quarantine logic lives here
│   │   ├── intermediate/
│   │   └── marts/                    # fact_orders, dim_customer, dim_product, dim_date
│   ├── tests/
│   └── dbt_project.yml
├── dags/
│   └── ausretail_pipeline.py        # Airflow DAG (local/demo)
├── .github/
│   └── workflows/
│       ├── ci.yml                    # dbt test + lint on every PR
│       └── scheduled_pipeline.yml    # daily cron: the real deployed orchestrator
├── docker-compose.yml                # local Airflow stack
├── requirements.txt
└── README.md
```

## Conventions

- **Naming:** snake_case everywhere. Table prefixes: `stg_`, `int_`, `fct_`/`dim_`.
- **Idempotency:** every ingestion/load run must be safely re-runnable for the
  same date without duplicating rows. Use a watermark column consistently
  across app_db, Blob file naming, and warehouse loads.
- **Raw data is immutable.** Bronze layer in Blob is append-only, and the
  original Kaggle CSV is never edited in place.
- **Every dbt mart model** needs a `.yml` with `not_null` + `unique` tests on
  its primary key, and a `description:` on every column.
- **Secrets:** connection strings, API keys, and Azure credentials go in a
  `.env` file (gitignored) locally, and in GitHub Actions Secrets for the
  scheduled workflow. Never hardcode credentials, never commit `.env`.
- **Keep Airflow DAG and GitHub Actions workflow in sync.** They represent
  the same pipeline in two contexts (local demo vs. deployed). If one
  changes, check whether the other needs the same change.

## What you need before starting (gather these once, in Phase 0/1)

- Kaggle account + downloaded dataset (see "Data source" above)
- Azure account (free, no card charge if you stay within the documented limits)
- Azure subscription ID, tenant ID (from `az account show`)
- A chosen external API and its base URL / key if it requires one
- GitHub repo created, with Actions enabled
- Docker Desktop installed locally (for the Airflow demo environment)
- Power BI Desktop installed (Windows, or via Azure VM/emulation if on Mac)

## Local development commands

```bash
# Provision Azure resources
cd infra && terraform init && terraform apply

# Load the Kaggle dataset into the OLTP database (one-time, as-is)
python seed/load_kaggle_dataset.py

# Start local Airflow
docker compose up -d

# Run dbt models / tests
cd dbt_project && dbt run
cd dbt_project && dbt test

# Generate and preview data docs locally
cd dbt_project && dbt docs generate && dbt docs serve

# Manual pipeline run (outside Airflow, for local testing)
python ingestion/extract_oltp.py --date 2026-07-01
python ingestion/extract_enrichment.py --date 2026-07-01
python loading/load_to_warehouse.py --date 2026-07-01
```

## If you get stuck / common blockers

- **"The Kaggle dataset looks pre-aggregated, not row-level"** -- check the
  "Data source" section above and swap to a transactional dataset; row-level
  data is required for the fact/dim modeling to make sense.
- **"dbt can't connect to Azure SQL Database"** -- check the ODBC driver is
  installed locally (`dbt-sqlserver` needs `msodbcsql18`); this is the most
  common Phase 4/5 blocker, not a code issue.
- **"GitHub Actions workflow can't reach Azure"** -- confirm the connection
  string/credentials are stored as repo Secrets, not in the workflow file.
- **"Terraform wants to recreate resources every run"** -- check for drift
  caused by manual changes made in the Azure portal; always change infra
  through Terraform, never by hand.
- **"I've been away and forgot where I was"** -- check the phase checklist
  below first, then read the "why each piece exists" section above before
  touching code, to reload context on *why* things are structured this way.

## Current build phase

- [x] Phase 0 -- Design: Kaggle dataset downloaded and grain confirmed
      (row-level, not aggregated) -- Online Retail Data, 541,909 rows, see
      "Data source" above. Still TBD before Phase 0 fully closes: pick the
      external enrichment API and sketch the star schema.
- [x] Phase 1 -- Terraform provisions both Azure SQL DBs + Blob container
      (done 2026-07-09: `rg-ausretail` in australiaeast; server
      `sql-ausretail-me10jr.database.windows.net`; storage account
      `ausretailme10jr` with `raw` container; both DBs on the SQL free offer
      -- `useFreeLimit: true`, exhaustion behavior AutoPause, verified via
      `az sql db show`. Note: DBs are azapi_resource, not
      azurerm_mssql_database, because azurerm doesn't support the free
      offer yet -- see comments in infra/main.tf)
- [x] Phase 2 -- Kaggle dataset loaded into app_db as-is (no manual cleaning)
      (done 2026-07-09: 541,909 rows in `app_db.dbo.orders`, all columns
      NVARCHAR to preserve rawness; verified the known messiness survived --
      135,080 null CustomerID, 1,454 null Description, 9,288 C-prefixed,
      10,624 negative Quantity. Loader: seed/load_kaggle_dataset.py,
      re-runnable via drop-and-recreate. Gotchas hit: CSV is ISO-8859-1 not
      UTF-8; msodbcsql18 had to be installed; home IP changed same-day and
      needed a tfvars update + terraform apply)
- [ ] Phase 3 -- Ingestion scripts landing raw data in Blob
- [ ] Phase 4 -- Raw data loading into analytics_db staging tables
- [ ] Phase 5 -- dbt staging models with explicit cleaning + quarantine table;
      intermediate/marts models built and tested
- [ ] Phase 6 -- Airflow DAG built and demoed locally (screenshots in README)
- [ ] Phase 7 -- GitHub Actions scheduled workflow running the pipeline daily
- [ ] Phase 8 -- GitHub Actions CI running dbt tests on every PR
- [ ] Phase 9 -- Power BI dashboard built and published via Publish to web
- [ ] Phase 10 -- dbt docs generated (with documented data-quality
      assumptions) and deployed to GitHub Pages
- [ ] Phase 11 (optional) -- small ADF exercise, kept within free activity limit