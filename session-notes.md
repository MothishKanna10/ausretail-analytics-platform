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
