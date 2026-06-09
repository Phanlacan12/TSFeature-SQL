-- =============================================================================
-- 13_nonlinearity_approx.sql
-- Feature: nonlinearity (xấp xỉ Terasvirta test)
-- Tier 3 — xấp xỉ polynomial regression trong SQL
--
-- Công thức gốc (Terasvirta et al.):
-- 1. Fit AR(1): y_t = a + b*y_{t-1} + e_t -> residuals e_t
-- 2. Fit expanded: e_t = b1*y_{t-1} + b2*y_{t-1}^2 + b3*y_{t-1}^3 + e_t
-- 3. LM statistic = n * R^2 của regression (2)
-- 4. nonlinearity = 10 * LM^2 / n (Python tsfeatures scaling)
--
-- Xấp xỉ SQL (đơn giản hoá):
-- Bước 1: AR(1) OLS coefficient b = CORR(y_t, y_{t-1}) * std(y_t)/std(y_{t-1})
-- residual e_t = y_t - (mean_y + b*(y_{t-1} - mean_y_{t-1}))
-- Bước 2: Tính R^2 của regress e_t lên y_{t-1}, y_{t-1}^2, y_{t-1}^3
-- R^2 ~= (CORR(e, y^2) + CORR(e, y^3))^2 / 2 (approximation)
-- Bước 3: nonlinearity = 10 * n * R^2 / n = 10 * R^2
--
-- Lưu ý: đây là xấp xỉ — kết quả có thể lệch với R/Python
-- =============================================================================

WITH ts_input AS (
    SELECT
        CAST({{ entity_col }} AS VARCHAR) AS entity_id,
        CAST({{ ts_col }} AS DATE) AS ts,
        CAST({{ value_col }} AS DOUBLE) AS y
    FROM {{ source_table }}
    {% if filter_clause %}WHERE {{ filter_clause }}{% endif %}
),

ts_ranked AS (
    SELECT
        entity_id, ts, y,
        ROW_NUMBER() OVER (PARTITION BY entity_id ORDER BY ts) AS rn
    FROM ts_input
),

-- Gắn lag y và tính mean/std để fit AR(1)
ar_input AS (
    SELECT
        entity_id,
        rn,
        y,
        LAG(y, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS y_lag1
    FROM ts_ranked
),

-- Tính tham số AR(1) bằng OLS tối giản:
-- b = CORR(y, y_lag1) * STDDEV(y) / STDDEV(y_lag1)
-- a = mean(y) - b * mean(y_lag1)
ar_params AS (
    SELECT
        entity_id,
        AVG(y) AS my,
        AVG(y_lag1) AS my_lag,
        CORR(y, y_lag1) AS rho,
        STDDEV_SAMP(y) AS sdy,
        STDDEV_SAMP(y_lag1) AS sdy_lag,
        CORR(y, y_lag1) * STDDEV_SAMP(y)
            / NULLIF(STDDEV_SAMP(y_lag1), 0) AS b_ar1
    FROM ar_input
    WHERE y_lag1 IS NOT NULL
    GROUP BY entity_id
),

-- Tính residuals từ AR(1)
residuals AS (
    SELECT
        a.entity_id,
        a.rn,
        a.y,
        a.y_lag1,
        a.y - (p.my + p.b_ar1 * (a.y_lag1 - p.my_lag)) AS e
    FROM ar_input a
    JOIN ar_params p USING (entity_id)
    WHERE a.y_lag1 IS NOT NULL
),

-- Tính R^2 của regress e lên y_lag1, y_lag1^2, y_lag1^3
-- Dùng CORR để xấp xỉ: R^2 ~= (r_e_y2^2 + r_e_y3^2) / 2
nl_corr AS (
    SELECT
        entity_id,
        COUNT(*) AS n,
        CORR(e, y_lag1) AS r_e_y1,
        CORR(e, POWER(y_lag1, 2)) AS r_e_y2,
        CORR(e, POWER(y_lag1, 3)) AS r_e_y3
    FROM residuals
    GROUP BY entity_id
)

SELECT
    entity_id,
    n,
    -- Approximate R^2 of the nonlinear expanded regression
    (POWER(COALESCE(r_e_y2, 0), 2) + POWER(COALESCE(r_e_y3, 0), 2)) / 2.0 AS r2_nonlinear,
    -- nonlinearity = 10 * n * R^2 (Terasvirta LM scaling)
    10.0 * n * (POWER(COALESCE(r_e_y2, 0), 2) + POWER(COALESCE(r_e_y3, 0), 2)) / 2.0 AS nonlinearity
FROM nl_corr
ORDER BY entity_id
