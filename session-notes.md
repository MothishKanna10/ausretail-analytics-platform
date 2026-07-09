# Session Notes -- 2026-07-09

## What we did today

1. **Untangled the Azure account confusion.** The "subscription disabled /
   read-only" error turned out to be a leftover guest subscription
   ("agentcamp - brisbane") in the "Global AI Community" tenant, from a
   past workshop -- not our subscription at all. Switching directories in
   the portal revealed the real one.

2. **Confirmed the working subscription** (QUT-email account, kept
   deliberately despite the graduation-longevity risk -- decided trade-off,
   don't re-litigate):
   - Subscription: `Azure subscription 1` (`5ccacd04-f66c-4951-976c-517b0c9f7e59`)
   - Tenant: Queensland University of Technology (`dc0b52a3-68c5-44f7-881d-9383d8850b96`)
   - Free Trial credit: ~$289, **expires 8 Aug 2026** -- see "deadlines" below.

3. **Installed and configured the toolchain:**
   - Azure CLI v2.88.0 via winget; `az login --use-device-code` is the
     reliable login method for this account (plain `az login` browser flow
     kept misfiring). Ignore auth failures against the "Global AI
     Community" tenant during login -- that's the dead workshop tenant.
   - Terraform v1.15.8 via winget.

4. **Created the GitHub repo and pushed:**
   https://github.com/MothishKanna10/ausretail-analytics-platform

5. **Wrote the real `infra/main.tf`** (Phase 1): resource group, storage
   account + `raw` container (bronze landing zone), SQL logical server,
   two firewall rules (Azure services + home IP), and both databases on
   the Azure SQL free offer (serverless GP_S_Gen5_2, 60-min auto-pause,
   AutoPause on free-limit exhaustion => structurally $0/month).

6. **Hit and solved a real provider gap:** azurerm does NOT support the
   SQL free offer (`use_free_limit`) -- the PR (#32055) is still unmerged.
   The two databases are `azapi_resource` blocks (Azure/azapi provider)
   instead of `azurerm_mssql_database`. The free offer can only be set at
   creation time -- never "simplify" these back to azurerm resources.
   Good interview story: bridged a provider gap with azapi.

7. **`terraform apply` succeeded -- Phase 1 complete.** 9 resources in
   `rg-ausretail` (australiaeast):
   - SQL server: `sql-ausretail-me10jr.database.windows.net`
   - Databases: `app_db`, `analytics_db` -- both verified
     `useFreeLimit: true` via `az sql db show` after apply
   - Storage account: `ausretailme10jr`, container: `raw`
   - Secrets live in `infra/terraform.tfvars` (gitignored, verified with
     `git check-ignore`); committed a `terraform.tfvars.example` template
     for repo reproducibility.

8. **Committed and pushed Phase 1** (`c9ebdb1`), updated Claude.md's phase
   checklist.

## Deadlines / deferred items (user's explicit choices, don't nag)

- **Upgrade Free Trial -> Pay-As-You-Go before 8 Aug 2026** -- otherwise
  the entire subscription auto-disables (goes read-only) and everything
  breaks at once. User acknowledged; deferred. Raise proactively if it's
  close to the date and still not done.
- **Budget alert** -- user chose to set it up after the upgrade, not now.
- Home IP (`203.153.16.173` in terraform.tfvars) is a dynamic ISP address.
  If DB connections start failing with firewall errors later, update
  `my_ip_address` and re-apply.

## Phase 2 (same day, later): Kaggle CSV loaded into app_db

9. **Installed the Phase 2 toolchain:** ODBC Driver 18 (`msodbcsql18` via
   winget -- was indeed missing, exactly the blocker Claude.md predicted),
   plus pandas/pyodbc/python-dotenv. Deliberately did NOT
   `pip install -r requirements.txt` -- apache-airflow doesn't install on
   Windows; it runs in Docker in Phase 6 anyway.

10. **Created `.env`** (gitignored) with SQL server/DB/credentials and
    storage account details.

11. **Wrote the real `seed/load_kaggle_dataset.py`:** reads the CSV with
    `dtype=str` + `encoding="ISO-8859-1"` (file is NOT UTF-8), loads all 8
    columns as NVARCHAR into `app_db.dbo.orders` -- raw stays raw, typing
    happens later in dbt. Drop-and-recreate for idempotency; retry loop for
    serverless auto-pause resume; batch insert via fast_executemany.

12. **First run failed -- and it was the dynamic-IP gotcha, same day:**
    ISP reassigned the home IP (203.153.16.173 -> 101.188.205.86), Azure
    firewall rejected with error 40615. Fixed through Terraform (tfvars
    update + apply), not the portal. Also fixed a perpetual-diff issue:
    Azure canonicalizes sku "GP_S_Gen5_2" as name "GP_S_Gen5" +
    capacity 2, so main.tf now uses the canonical spelling.

13. **Load succeeded and verified:** 541,909/541,909 rows. Messiness
    fingerprint matches Phase 0 inspection exactly (135,080 null
    CustomerID; 1,454 null Description; 9,288 C-prefix cancelled; 10,624
    negative Quantity). Phase 2 checked off in Claude.md.

## Where we left off

Phases 1 AND 2 done. **Next step: Phase 3 -- ingestion scripts landing
raw data in Blob** (`ingestion/extract_oltp.py` watermark-based extract
from app_db -> Blob `raw` container, plus picking + wiring the external
enrichment API -- still leaning Bank of England exchange rates). Also
still open: the enrichment API decision, and the two deferred Azure items
(PAYG upgrade before 8 Aug, budget alert).

---

# Session Notes -- 2026-07-02

## What we did today

1. **Read Claude.md** to understand the project design, architecture, and
   phase checklist.

2. **Scaffolded the repo structure** matching Claude.md's layout: `infra/`,
   `seed/`, `ingestion/`, `loading/`, `dbt_project/` (staging/intermediate/
   marts), `dags/`, `.github/workflows/`, plus `.gitignore`, `requirements.txt`,
   `README.md`. All pipeline scripts are currently stubs with
   `NotImplementedError` -- no real logic written yet.

3. **Inspected the original Kaggle dataset** ("Australian retail sales
   data") and found it was pre-aggregated business profiles (500 rows, one
   per business/location, fields like "Daily Average Sales" and "Customer
   Satisfaction: Good/Bad") -- not row-level transactions. No order ID, no
   line items, nothing for dbt/warehouse modeling to do with it.

4. **Switched to "Online Retail Data" (UK)** from Kaggle
   (https://www.kaggle.com/datasets/carrie1/ecommerce-data), saved as
   `seed/raw_kaggle_data/data.csv`. Confirmed row-level via inspection:
   - 541,909 rows, one row per order line item
   - Columns: `InvoiceNo, StockCode, Description, Quantity, InvoiceDate,
     UnitPrice, CustomerID, Country`
   - 135,080 null `CustomerID` (~25%), 1,454 null `Description`
   - 5,268 duplicate rows
   - 9,288 cancelled orders (`InvoiceNo` starting with `C`)
   - 10,624 negative-quantity rows (returns)
   - Mostly UK, but 10 countries present including Australia

5. **Flagged a naming/geography trade-off**: the project is called
   "AUSRetail" but this dataset is UK-based. Decision: keep the dataset (it's
   the strongest row-level, real-messiness option) and adjust the framing
   instead -- an Australian-based analyst working with a global online
   retail dataset, not literally Australian transactions.

6. **Updated Claude.md** with a decision log documenting all of the above,
   checked off Phase 0's dataset step, and flagged the external enrichment
   API choice needs to move away from Australia-specific options (RBA,
   data.gov.au) toward something UK-relevant.

7. **Sketched the star schema** (not yet built):
   - `dim_date` -- from `InvoiceDate`
   - `dim_customer` -- from `CustomerID`, with nulls mapped to a synthetic
     `'GUEST'` key rather than dropped
   - `dim_product` -- from `StockCode`/`Description`
   - `fact_orders` -- one row per order line, with an `is_cancelled` flag
     for `C`-prefixed invoices instead of deleting those rows
   - `Country` lives as an attribute on `dim_customer`, not its own
     dimension

8. **Discussed the enrichment API choice** (still undecided, low priority):
   - Bank of England exchange rate API (daily GBP rate) -- leaning this way
     since it's a daily-changing feed, closer to the real ingestion pattern
   - UK Bank Holidays API (gov.uk) -- simpler, but a static list
   - Decided to defer this choice and prioritize Azure/Terraform setup

## Where we left off

Phase 0 is functionally done (dataset confirmed row-level, star schema
sketched). Enrichment API pick is still open but non-blocking.

**Next step: Phase 1 -- Azure + Terraform setup.**
1. Create an Azure account (free tier)
2. Install Azure CLI, run `az login`
3. Get subscription/tenant IDs via `az account show`
4. Install Terraform
5. Write `infra/main.tf` (still just a stub comment right now) -- defines
   `app_db`, `analytics_db`, and the Blob storage container
6. `terraform init` -> `terraform plan` -> `terraform apply`
7. Save connection strings into a local `.env` (gitignored)

Nothing in Azure has been created yet -- this is the very next piece of
actual work.
