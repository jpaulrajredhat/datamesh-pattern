import re
from pyspark.sql import SparkSession
from pyspark.sql.functions import col, lit, when, trim, regexp_replace, lpad, concat, to_date

S3_BUCKET = "mortgage"
RAW_XLS_KEY = "raw-data/single_family/single_family.xlsx"
PARQUET_S3_KEY = "processed-data/single_family.parquet"

MINIO_ENDPOINT = "http://minio:9000"
MINIO_ACCESS_KEY = "minio"
MINIO_SECRET_KEY = "minio123"

ICEBERG_CATALOG = "ice"
ICEBERG_NAMESPACE = "single_family"
ICEBERG_TABLE = "loans"
ICEBERG_WAREHOUSE = "s3a://mortgage/warehouse"

INPUT_PATH = f"s3a://{S3_BUCKET}/{RAW_XLS_KEY}"
PARQUET_OUTPUT_PATH = f"s3a://{S3_BUCKET}/{PARQUET_S3_KEY}"
TARGET_TABLE = f"{ICEBERG_CATALOG}.{ICEBERG_NAMESPACE}.{ICEBERG_TABLE}"

REQUIRED_COLUMNS = [
    "Reference Pool ID", "Loan Identifier", "Monthly Reporting Period", "Channel",
    "Seller Name", "Servicer Name", "Master Servicer", "Original Interest Rate",
    "Current Interest Rate", "Original UPB", "UPB at Issuance", "Current Actual UPB",
    "Original Loan Term", "Origination Date", "First Payment Date", "Loan Age",
    "Remaining Months to Legal Maturity", "Remaining Months To Maturity", "Maturity Date",
    "Original Loan to Value Ratio (LTV)", "Original Combined Loan to Value Ratio (CLTV)",
    "Number of Borrowers", "Debt-To-Income (DTI)", "Borrower Credit Score at Origination",
    "Co-Borrower Credit Score at Origination", "First Time Home Buyer Indicator",
    "Loan Purpose", "Property Type", "Number of Units", "Occupancy Status",
    "Property State", "Metropolitan Statistical Area (MSA)", "Zip Code Short",
    "Mortgage Insurance Percentage", "Amortization Type", "Prepayment Penalty Indicator",
    "Interest Only Loan Indicator", "Interest Only First Principal And Interest Payment Date",
    "Months to Amortization", "Current Loan Delinquency Status", "Loan Payment History",
    "Modification Flag"
]

DATE_COLUMNS_MMYYYY = [
    "Monthly Reporting Period",
    "Origination Date",
    "First Payment Date",
    "Maturity Date",
    "Interest Only First Principal And Interest Payment Date"
]

channel_map = {
    "R": "Retail",
    "B": "Broker",
    "C": "Correspondent",
    "T": "TPO Not Specified",
    "9": "Not Available"
}

first_time_buyer_map = {
    "Y": "Yes",
    "N": "No"
}

loan_purpose_map = {
    "P": "Purchase",
    "C": "Refinance - Cash Out",
    "N": "Refinance - No Cash Out",
    "R": "Refinance - Not Specified",
    "9": "Not Available"
}


def sanitize_column_name(col_name: str) -> str:
    return re.sub(r"\W+", "_", col_name).strip("_").lower()


def apply_mapping(df, column_name, mapping_dict):
    expr = None
    for old_val, new_val in mapping_dict.items():
        cond = trim(col(column_name)) == lit(old_val)
        expr = when(cond, lit(new_val)) if expr is None else expr.when(cond, lit(new_val))
    return df.withColumn(column_name, expr.otherwise(col(column_name)))


def convert_mm_yyyy_column(df, column_name):
    cleaned = regexp_replace(col(column_name).cast("string"), r"[^0-9]", "")
    padded = lpad(cleaned, 6, "0")
    return df.withColumn(column_name, to_date(concat(lit("01"), padded), "ddMMyyyy"))


spark = (
    SparkSession.builder
    .appName("single-family-mortgage-iceberg")
    .config("spark.hadoop.fs.s3a.endpoint", MINIO_ENDPOINT)
    .config("spark.hadoop.fs.s3a.access.key", MINIO_ACCESS_KEY)
    .config("spark.hadoop.fs.s3a.secret.key", MINIO_SECRET_KEY)
    .config("spark.hadoop.fs.s3a.path.style.access", "true")
    .config("spark.hadoop.fs.s3a.impl", "org.apache.hadoop.fs.s3a.S3AFileSystem")
    .config("spark.hadoop.fs.s3a.connection.ssl.enabled", "false")
    .config(f"spark.sql.catalog.{ICEBERG_CATALOG}", "org.apache.iceberg.spark.SparkCatalog")
    .config(f"spark.sql.catalog.{ICEBERG_CATALOG}.type", "hadoop")
    .config(f"spark.sql.catalog.{ICEBERG_CATALOG}.warehouse", ICEBERG_WAREHOUSE)
    .getOrCreate()
)

df = (
    spark.read.format("com.crealytics.spark.excel")
    .option("header", "true")
    .option("inferSchema", "false")
    .option("dataAddress", "'Sheet1'!A1")
    .load(INPUT_PATH)
)

present_cols = [c for c in REQUIRED_COLUMNS if c in df.columns]
df = df.select(*present_cols)

if "Channel" in df.columns:
    df = apply_mapping(df, "Channel", channel_map)

if "First Time Home Buyer Indicator" in df.columns:
    df = apply_mapping(df, "First Time Home Buyer Indicator", first_time_buyer_map)

if "Loan Purpose" in df.columns:
    df = apply_mapping(df, "Loan Purpose", loan_purpose_map)

for c in DATE_COLUMNS_MMYYYY:
    if c in df.columns:
        df = convert_mm_yyyy_column(df, c)

if "Current Loan Delinquency Status" in df.columns:
    df = df.withColumn("Current Loan Delinquency Status", col("Current Loan Delinquency Status").cast("double"))

for old_name in df.columns:
    new_name = sanitize_column_name(old_name)
    if new_name != old_name:
        df = df.withColumnRenamed(old_name, new_name)

df.write.mode("overwrite").parquet(PARQUET_OUTPUT_PATH)

spark.sql(f"CREATE NAMESPACE IF NOT EXISTS {ICEBERG_CATALOG}.{ICEBERG_NAMESPACE}")

if spark.catalog.tableExists(TARGET_TABLE):
    df.writeTo(TARGET_TABLE).append()
    print(f"Appended rows to {TARGET_TABLE}")
else:
    df.writeTo(TARGET_TABLE).create()
    print(f"Created table {TARGET_TABLE}")

spark.stop()