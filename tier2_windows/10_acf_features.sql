-- =============================================================================
-- 10_acf_features.sql
-- Features: x_acf1, x_acf10, diff1_acf1, diff1_acf10, diff2_acf1, diff2_acf10
-- Tier 2 — autocorrelation per entity_id via CORR(y_t, LAG(y, k))
--
-- Công thức ACF lag k: r_k = CORR(y_t, y_{t-k})
-- Trong SQL: CORR trên cặp (y, LAG(y, k)) — hàm CORR tự bỏ NULL
--
-- Mỗi series được tính hoàn toàn độc lập qua PARTITION BY entity_id.
-- dy1 = y_t - y_{t-1} (sai phân bậc 1)
-- dy2 = dy1_t - dy1_{t-1} (sai phân bậc 2)
-- QUAN TRỌNG: dy2 phải tính trong CTE riêng — không thể nest window function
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

-- Sai phân bậc 1: tính riêng từng series qua PARTITION BY entity_id
diff1_series AS (
    SELECT
        entity_id, ts, rn, y,
        y - LAG(y, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS dy1
    FROM ts_ranked
),

-- Sai phân bậc 2: tách ra CTE riêng để tránh nested window function
-- dy2_t = dy1_t - dy1_{t-1}, mỗi series tính độc lập
diff2_series AS (
    SELECT
        entity_id, ts, rn, y, dy1,
        dy1 - LAG(dy1, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS dy2
    FROM diff1_series
),

-- Tạo tất cả lag columns cho y, dy1, dy2 (lag 1..10)
-- PARTITION BY entity_id đảm bảo lag không tràn sang series khác
lag_cols AS (
    SELECT
        entity_id, rn, y, dy1, dy2,
        -- Lags của y gốc
        LAG(y, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l1,
        LAG(y, 2) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l2,
        LAG(y, 3) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l3,
        LAG(y, 4) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l4,
        LAG(y, 5) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l5,
        LAG(y, 6) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l6,
        LAG(y, 7) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l7,
        LAG(y, 8) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l8,
        LAG(y, 9) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l9,
        LAG(y, 10) OVER (PARTITION BY entity_id ORDER BY rn) AS y_l10,
        -- Lags của diff1
        LAG(dy1, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l1,
        LAG(dy1, 2) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l2,
        LAG(dy1, 3) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l3,
        LAG(dy1, 4) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l4,
        LAG(dy1, 5) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l5,
        LAG(dy1, 6) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l6,
        LAG(dy1, 7) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l7,
        LAG(dy1, 8) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l8,
        LAG(dy1, 9) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l9,
        LAG(dy1,10) OVER (PARTITION BY entity_id ORDER BY rn) AS d1_l10,
        -- Lags của diff2
        LAG(dy2, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l1,
        LAG(dy2, 2) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l2,
        LAG(dy2, 3) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l3,
        LAG(dy2, 4) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l4,
        LAG(dy2, 5) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l5,
        LAG(dy2, 6) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l6,
        LAG(dy2, 7) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l7,
        LAG(dy2, 8) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l8,
        LAG(dy2, 9) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l9,
        LAG(dy2,10) OVER (PARTITION BY entity_id ORDER BY rn) AS d2_l10
    FROM diff2_series
),

-- Tính CORR theo từng lag, GROUP BY entity_id -> mỗi series tính riêng
-- CORR() tự bỏ NULL nên các hàng đầu thiếu lag không ảnh hưởng
acf_raw AS (
    SELECT
        entity_id,
        CORR(y, y_l1) AS r_y1,
        CORR(y, y_l2) AS r_y2,
        CORR(y, y_l3) AS r_y3,
        CORR(y, y_l4) AS r_y4,
        CORR(y, y_l5) AS r_y5,
        CORR(y, y_l6) AS r_y6,
        CORR(y, y_l7) AS r_y7,
        CORR(y, y_l8) AS r_y8,
        CORR(y, y_l9) AS r_y9,
        CORR(y, y_l10) AS r_y10,
        CORR(dy1, d1_l1) AS r_d1_1,
        CORR(dy1, d1_l2) AS r_d1_2,
        CORR(dy1, d1_l3) AS r_d1_3,
        CORR(dy1, d1_l4) AS r_d1_4,
        CORR(dy1, d1_l5) AS r_d1_5,
        CORR(dy1, d1_l6) AS r_d1_6,
        CORR(dy1, d1_l7) AS r_d1_7,
        CORR(dy1, d1_l8) AS r_d1_8,
        CORR(dy1, d1_l9) AS r_d1_9,
        CORR(dy1, d1_l10) AS r_d1_10,
        CORR(dy2, d2_l1) AS r_d2_1,
        CORR(dy2, d2_l2) AS r_d2_2,
        CORR(dy2, d2_l3) AS r_d2_3,
        CORR(dy2, d2_l4) AS r_d2_4,
        CORR(dy2, d2_l5) AS r_d2_5,
        CORR(dy2, d2_l6) AS r_d2_6,
        CORR(dy2, d2_l7) AS r_d2_7,
        CORR(dy2, d2_l8) AS r_d2_8,
        CORR(dy2, d2_l9) AS r_d2_9,
        CORR(dy2, d2_l10) AS r_d2_10
    FROM lag_cols
    GROUP BY entity_id
)

SELECT
    entity_id,

    -- Chuỗi gốc
    r_y1 AS x_acf1,
    POWER(COALESCE(r_y1, 0), 2) + POWER(COALESCE(r_y2, 0), 2)
    + POWER(COALESCE(r_y3, 0), 2) + POWER(COALESCE(r_y4, 0), 2)
    + POWER(COALESCE(r_y5, 0), 2) + POWER(COALESCE(r_y6, 0), 2)
    + POWER(COALESCE(r_y7, 0), 2) + POWER(COALESCE(r_y8, 0), 2)
    + POWER(COALESCE(r_y9, 0), 2) + POWER(COALESCE(r_y10, 0), 2) AS x_acf10,

    -- Sai phân bậc 1
    r_d1_1 AS diff1_acf1,
    POWER(COALESCE(r_d1_1, 0), 2) + POWER(COALESCE(r_d1_2, 0), 2)
    + POWER(COALESCE(r_d1_3, 0), 2) + POWER(COALESCE(r_d1_4, 0), 2)
    + POWER(COALESCE(r_d1_5, 0), 2) + POWER(COALESCE(r_d1_6, 0), 2)
    + POWER(COALESCE(r_d1_7, 0), 2) + POWER(COALESCE(r_d1_8, 0), 2)
    + POWER(COALESCE(r_d1_9, 0), 2) + POWER(COALESCE(r_d1_10, 0), 2) AS diff1_acf10,

    -- Sai phân bậc 2
    r_d2_1 AS diff2_acf1,
    POWER(COALESCE(r_d2_1, 0), 2) + POWER(COALESCE(r_d2_2, 0), 2)
    + POWER(COALESCE(r_d2_3, 0), 2) + POWER(COALESCE(r_d2_4, 0), 2)
    + POWER(COALESCE(r_d2_5, 0), 2) + POWER(COALESCE(r_d2_6, 0), 2)
    + POWER(COALESCE(r_d2_7, 0), 2) + POWER(COALESCE(r_d2_8, 0), 2)
    + POWER(COALESCE(r_d2_9, 0), 2) + POWER(COALESCE(r_d2_10, 0), 2) AS diff2_acf10

FROM acf_raw
ORDER BY entity_id
