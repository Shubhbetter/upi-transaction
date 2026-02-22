-- UPI Transactions Database Script (PostgreSQL)
-- Source CSV files:
--   customer_master.csv, upi_account_details.csv, merchant_info.csv,
--   customer_feedback_surveys.csv, fraud_alert_history.csv,
--   upi_transaction_history.csv, device_info.csv
--
-- This script includes:
-- 1) DDL (tables + constraints)
-- 2) Data load commands from CSV files
-- 3) Sample JOIN queries

BEGIN;

CREATE SCHEMA IF NOT EXISTS upi_analytics;
SET search_path TO upi_analytics;

-- Drop in dependency-safe order
DROP TABLE IF EXISTS fraud_alert_history CASCADE;
DROP TABLE IF EXISTS customer_feedback_surveys CASCADE;
DROP TABLE IF EXISTS upi_transaction_history CASCADE;
DROP TABLE IF EXISTS device_info CASCADE;
DROP TABLE IF EXISTS upi_account_details CASCADE;
DROP TABLE IF EXISTS merchant_info CASCADE;
DROP TABLE IF EXISTS customer_master CASCADE;

CREATE TABLE customer_master (
    customer_id        VARCHAR(20) PRIMARY KEY,
    full_name          VARCHAR(150) NOT NULL,
    mobile_number      VARCHAR(15)  NOT NULL UNIQUE,
    age                SMALLINT     NOT NULL CHECK (age BETWEEN 18 AND 120),
    gender             VARCHAR(20)  NOT NULL CHECK (lower(gender) IN ('male','female','other')),
    region             VARCHAR(20)  NOT NULL CHECK (lower(region) IN ('north','south','east','west','central')),
    date_joined        DATE         NOT NULL,
    is_business_user   BOOLEAN      NOT NULL,
    risk_score         NUMERIC(4,2) NOT NULL CHECK (risk_score BETWEEN 0 AND 1)
);

CREATE TABLE merchant_info (
    merchant_id        VARCHAR(20) PRIMARY KEY,
    merchant_name      VARCHAR(200) NOT NULL,
    merchant_type      VARCHAR(50)  NOT NULL,
    region             VARCHAR(20)  NOT NULL CHECK (lower(region) IN ('north','south','east','west','central')),
    onboard_date       DATE         NOT NULL,
    risk_score         NUMERIC(4,2) NOT NULL CHECK (risk_score BETWEEN 0 AND 1)
);

CREATE TABLE upi_account_details (
    upi_id             VARCHAR(100) PRIMARY KEY,
    customer_id        VARCHAR(20) NOT NULL REFERENCES customer_master(customer_id) ON DELETE CASCADE,
    bank_name          VARCHAR(50) NOT NULL,
    account_type       VARCHAR(20) NOT NULL CHECK (lower(account_type) IN ('savings','current')),
    date_added         DATE        NOT NULL,
    status             VARCHAR(20) NOT NULL CHECK (lower(status) IN ('active','inactive','blocked'))
);

CREATE TABLE device_info (
    device_id          VARCHAR(20) PRIMARY KEY,
    customer_id        VARCHAR(20) NOT NULL REFERENCES customer_master(customer_id) ON DELETE CASCADE,
    device_type        VARCHAR(30) NOT NULL CHECK (lower(device_type) IN ('android','ios','feature_phone')),
    app_version        VARCHAR(20) NOT NULL,
    is_rooted          BOOLEAN     NOT NULL,
    last_active        TIMESTAMP   NOT NULL,
    UNIQUE (customer_id, device_id)
);

CREATE TABLE upi_transaction_history (
    transaction_id     VARCHAR(20) PRIMARY KEY,
    upi_id             VARCHAR(100) NOT NULL REFERENCES upi_account_details(upi_id),
    customer_id        VARCHAR(20)  NOT NULL REFERENCES customer_master(customer_id),
    -- CSV has values like 36:19.6, so keeping raw text instead of TIMESTAMP
    transaction_time_raw VARCHAR(30) NOT NULL,
    amount             NUMERIC(12,2) NOT NULL CHECK (amount >= 0),
    transaction_type   VARCHAR(20)   NOT NULL CHECK (lower(transaction_type) IN ('send','receive')),
    merchant_id        VARCHAR(20)   NULL REFERENCES merchant_info(merchant_id),
    counterparty_upi   VARCHAR(100)  NULL,
    status             VARCHAR(20)   NOT NULL CHECK (lower(status) IN ('success','failed','pending')),
    device_id          VARCHAR(20)   NOT NULL REFERENCES device_info(device_id),
    device_type        VARCHAR(30)   NOT NULL CHECK (lower(device_type) IN ('android','ios','feature_phone')),
    channel            VARCHAR(20)   NOT NULL CHECK (lower(channel) IN ('app','qr','intent','collect')),
    fraud_flag         BOOLEAN       NOT NULL,
    reversal_flag      BOOLEAN       NOT NULL,
    failure_reason     TEXT          NULL,
    CHECK (
        (lower(status) = 'failed' AND failure_reason IS NOT NULL)
        OR
        (lower(status) <> 'failed')
    )
);

CREATE TABLE fraud_alert_history (
    alert_id           VARCHAR(20) PRIMARY KEY,
    transaction_id     VARCHAR(20) NOT NULL REFERENCES upi_transaction_history(transaction_id) ON DELETE CASCADE,
    alert_type         VARCHAR(50) NOT NULL,
    alert_date         TIMESTAMP   NOT NULL,
    resolved           BOOLEAN     NOT NULL,
    resolution_date    TIMESTAMP   NULL,
    remarks            TEXT,
    CHECK (
        (resolved = TRUE AND resolution_date IS NOT NULL)
        OR
        (resolved = FALSE)
    )
);

CREATE TABLE customer_feedback_surveys (
    feedback_id        VARCHAR(20) PRIMARY KEY,
    customer_id        VARCHAR(20) NOT NULL REFERENCES customer_master(customer_id) ON DELETE CASCADE,
    date_submitted     DATE        NOT NULL,
    feedback_text      TEXT,
    satisfaction_score SMALLINT    NOT NULL CHECK (satisfaction_score BETWEEN 1 AND 5),
    issue_type         VARCHAR(30) NOT NULL,
    resolved           BOOLEAN     NOT NULL
);

-- Helpful indexes
CREATE INDEX idx_txn_customer_id      ON upi_transaction_history(customer_id);
CREATE INDEX idx_txn_merchant_id      ON upi_transaction_history(merchant_id);
CREATE INDEX idx_txn_status           ON upi_transaction_history(status);
CREATE INDEX idx_alert_transaction_id ON fraud_alert_history(transaction_id);
CREATE INDEX idx_feedback_customer_id ON customer_feedback_surveys(customer_id);

COMMIT;

-- ==========================
-- Data Load (run in psql)
-- ==========================
-- NOTE: Execute from the folder where CSV files are located.
-- Boolean fields should map from True/False and FALSE/TRUE automatically in PostgreSQL.

\copy upi_analytics.customer_master FROM 'customer_master.csv' WITH (FORMAT csv, HEADER true);
\copy upi_analytics.upi_account_details FROM 'upi_account_details.csv' WITH (FORMAT csv, HEADER true);
\copy upi_analytics.merchant_info FROM 'merchant_info.csv' WITH (FORMAT csv, HEADER true);
\copy upi_analytics.customer_feedback_surveys FROM 'customer_feedback_surveys.csv' WITH (FORMAT csv, HEADER true);
\copy upi_analytics.device_info FROM 'device_info.csv' WITH (FORMAT csv, HEADER true);
\copy upi_analytics.upi_transaction_history (
    transaction_id, upi_id, customer_id, transaction_time_raw, amount, transaction_type,
    merchant_id, counterparty_upi, status, device_id, device_type, channel,
    fraud_flag, reversal_flag, failure_reason
) FROM 'upi_transaction_history.csv' WITH (FORMAT csv, HEADER true);
\copy upi_analytics.fraud_alert_history FROM 'fraud_alert_history.csv' WITH (FORMAT csv, HEADER true);

-- ==========================
-- Sample JOIN Queries
-- ==========================

-- 1) Customer-wise transaction summary with success/failure split
SELECT
    c.customer_id,
    c.full_name,
    COUNT(t.transaction_id) AS total_transactions,
    SUM(CASE WHEN lower(t.status) = 'success' THEN 1 ELSE 0 END) AS success_count,
    SUM(CASE WHEN lower(t.status) = 'failed' THEN 1 ELSE 0 END) AS failed_count,
    ROUND(COALESCE(SUM(t.amount),0),2) AS total_amount
FROM upi_analytics.customer_master c
LEFT JOIN upi_analytics.upi_transaction_history t
       ON c.customer_id = t.customer_id
GROUP BY c.customer_id, c.full_name
ORDER BY total_transactions DESC
LIMIT 20;

-- 2) Merchant risk view with fraud-flagged transactions
SELECT
    m.merchant_id,
    m.merchant_name,
    m.merchant_type,
    m.risk_score,
    COUNT(t.transaction_id) AS txn_count,
    SUM(CASE WHEN t.fraud_flag THEN 1 ELSE 0 END) AS fraud_flagged_txns,
    ROUND(AVG(t.amount),2) AS avg_txn_amount
FROM upi_analytics.merchant_info m
JOIN upi_analytics.upi_transaction_history t
  ON m.merchant_id = t.merchant_id
GROUP BY m.merchant_id, m.merchant_name, m.merchant_type, m.risk_score
ORDER BY fraud_flagged_txns DESC, txn_count DESC;

-- 3) Fraud alerts joined with transaction + customer details
SELECT
    a.alert_id,
    a.alert_type,
    a.alert_date,
    a.resolved,
    t.transaction_id,
    t.amount,
    t.status AS txn_status,
    c.customer_id,
    c.full_name,
    c.risk_score AS customer_risk_score
FROM upi_analytics.fraud_alert_history a
JOIN upi_analytics.upi_transaction_history t
  ON a.transaction_id = t.transaction_id
JOIN upi_analytics.customer_master c
  ON t.customer_id = c.customer_id
ORDER BY a.alert_date DESC
LIMIT 100;
