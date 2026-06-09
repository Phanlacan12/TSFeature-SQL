-- =============================================================================
-- 09_max_var_shift.sql
-- Features: max_var_shift, max_var_shift_index
-- Tier 2 — sliding rolling variance, diff giữa consecutive variances
--
-- Thuật toán:
-- 1. Tính rolling variance với cửa sổ w = {{ window_size }}
-- 2. Tính |rolling_var[t] - rolling_var[t-1]|
-- 3. max_var_shift = MAX của các hiệu đó
-- 4. max_var_shift_index = vị trí tương ứng
--
-- Lưu ý: Trino không có hàm VAR_SAMP dạng rolling trực tiếp ->
-- tính bằng công thức Var = (SUMy^2 - (SUMy)^2/n) / (n-1) qua sliding sums
-- =============================================================================

{% set window_size = window_size | default(10) %}
{% set ws = window_size %}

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
        ROW_NUMBER() OVER (PARTITION BY entity_id ORDER BY ts) AS rn,
        COUNT(*) OVER (PARTITION BY entity_id) AS n
    FROM ts_input
),

-- Tính rolling sums để suy ra rolling variance: Var = (SUMY^2 - (SUMY)^2/w) / (w-1)
rolling_sums AS (
    SELECT
        entity_id,
        rn,
        n,
        SUM(y) OVER (PARTITION BY entity_id ORDER BY rn ROWS BETWEEN {{ ws - 1 }} PRECEDING AND CURRENT ROW) AS sum_y,
        SUM(y * y) OVER (PARTITION BY entity_id ORDER BY rn ROWS BETWEEN {{ ws - 1 }} PRECEDING AND CURRENT ROW) AS sum_y2,
        COUNT(y) OVER (PARTITION BY entity_id ORDER BY rn ROWS BETWEEN {{ ws - 1 }} PRECEDING AND CURRENT ROW) AS cnt
    FROM ts_ranked
),

-- Rolling variance (sample variance)
rolling_var AS (
    SELECT
        entity_id,
        rn,
        n,
        CASE
            WHEN cnt < 2 THEN NULL
            ELSE (sum_y2 - sum_y * sum_y / cnt) / (cnt - 1)
        END AS rv
    FROM rolling_sums
    WHERE rn >= {{ ws }}
),

-- Hiệu giữa rolling variance liên tiếp
var_diffs AS (
    SELECT
        entity_id,
        rn,
        n,
        ABS(rv - LAG(rv) OVER (PARTITION BY entity_id ORDER BY rn)) AS var_shift
    FROM rolling_var
),

ranked_shifts AS (
    SELECT
        entity_id,
        rn,
        n,
        var_shift,
        RANK() OVER (PARTITION BY entity_id ORDER BY var_shift DESC NULLS LAST) AS rnk
    FROM var_diffs
)

SELECT
    entity_id,
    MAX(var_shift) AS max_var_shift,
    MAX(CASE WHEN rnk = 1 THEN rn END) AS max_var_shift_index,
    MAX(CASE WHEN rnk = 1 THEN rn * 1.0 / NULLIF(n, 0) END) AS max_var_shift_index_norm
FROM ranked_shifts
GROUP BY entity_id
ORDER BY entity_id
