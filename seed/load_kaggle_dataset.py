# One-time load: seed/raw_kaggle_data/data.csv -> app_db, exactly as-is.
#
# Deliberately NO cleaning here (see CLAUDE.md "Data quality handling
# strategy"): every column lands as text, exactly as it appears in the CSV
# -- nulls, duplicates, cancelled orders and all. Typing, dedup, and
# quarantine all happen later, visibly, in dbt staging models.
#
# Re-runnable: drops and recreates the table, so running twice can't
# duplicate rows.

import math
import sys
import time
from pathlib import Path

import pandas as pd
import pyodbc
from dotenv import dotenv_values

PROJECT_ROOT = Path(__file__).resolve().parents[1]
CSV_PATH = PROJECT_ROOT / "seed" / "raw_kaggle_data" / "data.csv"
BATCH_SIZE = 20_000

# The Kaggle file is not UTF-8; it uses a legacy Western encoding. Reading
# it as UTF-8 crashes partway through on special characters.
CSV_ENCODING = "ISO-8859-1"

CREATE_TABLE_SQL = """
CREATE TABLE dbo.orders (
    InvoiceNo   NVARCHAR(20)  NULL,
    StockCode   NVARCHAR(30)  NULL,
    Description NVARCHAR(200) NULL,
    Quantity    NVARCHAR(20)  NULL,
    InvoiceDate NVARCHAR(30)  NULL,
    UnitPrice   NVARCHAR(20)  NULL,
    CustomerID  NVARCHAR(20)  NULL,
    Country     NVARCHAR(50)  NULL
);
"""

INSERT_SQL = """
INSERT INTO dbo.orders
    (InvoiceNo, StockCode, Description, Quantity, InvoiceDate, UnitPrice, CustomerID, Country)
VALUES (?, ?, ?, ?, ?, ?, ?, ?);
"""


def get_connection(env: dict) -> pyodbc.Connection:
    conn_str = (
        "DRIVER={ODBC Driver 18 for SQL Server};"
        f"SERVER={env['SQL_SERVER']},1433;"
        f"DATABASE={env['SQL_APP_DB']};"
        f"UID={env['SQL_USER']};"
        f"PWD={env['SQL_PASSWORD']};"
        "Encrypt=yes;TrustServerCertificate=no;Connection Timeout=60;"
    )
    # Serverless databases auto-pause when idle; the first connection can
    # fail while Azure resumes the database (~30-60s). Retry a few times.
    last_error = None
    for attempt in range(1, 4):
        try:
            return pyodbc.connect(conn_str)
        except pyodbc.Error as exc:
            last_error = exc
            print(f"Connection attempt {attempt}/3 failed (database may be "
                  f"resuming from auto-pause). Retrying in 30s...")
            time.sleep(30)
    raise last_error


def main() -> None:
    env = dotenv_values(PROJECT_ROOT / ".env")

    if not CSV_PATH.exists():
        sys.exit(f"CSV not found at {CSV_PATH}")

    print(f"Reading {CSV_PATH.name} ...")
    # dtype=str keeps every value exactly as written in the file -- stops
    # pandas from "helpfully" turning CustomerID 17850 into 17850.0 etc.
    df = pd.read_csv(CSV_PATH, dtype=str, encoding=CSV_ENCODING)
    print(f"Read {len(df):,} rows, {len(df.columns)} columns.")

    # pyodbc needs missing values as None, not pandas NaN/NA.
    df = df.astype(object).where(pd.notna(df), None)
    rows = list(df.itertuples(index=False, name=None))

    print("Connecting to app_db ...")
    conn = get_connection(env)
    cursor = conn.cursor()
    cursor.fast_executemany = True

    print("Recreating dbo.orders ...")
    cursor.execute("DROP TABLE IF EXISTS dbo.orders;")
    cursor.execute(CREATE_TABLE_SQL)
    conn.commit()

    print(f"Inserting in batches of {BATCH_SIZE:,} ...")
    total_batches = math.ceil(len(rows) / BATCH_SIZE)
    for i in range(0, len(rows), BATCH_SIZE):
        batch = rows[i:i + BATCH_SIZE]
        cursor.executemany(INSERT_SQL, batch)
        conn.commit()
        print(f"  batch {i // BATCH_SIZE + 1}/{total_batches} done "
              f"({min(i + BATCH_SIZE, len(rows)):,} rows)")

    cursor.execute("SELECT COUNT(*) FROM dbo.orders;")
    count = cursor.fetchone()[0]
    conn.close()

    print(f"\nLoaded {count:,} rows into app_db.dbo.orders "
          f"(source file had {len(df):,}).")
    if count != len(df):
        sys.exit("ROW COUNT MISMATCH -- investigate before proceeding.")


if __name__ == "__main__":
    main()
