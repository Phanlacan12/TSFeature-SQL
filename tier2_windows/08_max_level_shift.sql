-- =============================================================================
-- 08_max_level_shift.sql
-- Features: max_level_shift, max_level_shift_index
-- Tier 2 — sliding rolling mean, diff giữa consecutive means
--
-- Thuật toán:
-- 1. Tính rolling mean với cửa sổ w = {{ window_size }}
-- 2. Tính |rolling_mean[t] - rolling_mean[t-1]|
-- 3. max_level_shift = MAX của các hiệu đó
-- 4. max_level_shift_index = rn tại điểm có shift lớn nhất
--
-- Ý nghĩa: phát hiện jump trong level của chuỗi (change-point detection đơn giản)
-- =============================================================================

{% set window_size = window_size | default(10) %}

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

-- Rolling mean với sliding window
rolling_mean AS (
    SELECT
        entity_id,
        ts,
        rn,
        n,
        AVG(y) OVER (
            PARTITION BY entity_id
            ORDER BY rn
            ROWS BETWEEN {{ window_size - 1 }} PRECEDING AND CURRENT ROW
        ) AS rm
    FROM ts_ranked
),

-- Hiệu giữa rolling mean liên tiếp
mean_diffs AS (
    SELECT
        entity_id,
        rn,
        n,
        ABS(rm - LAG(rm) OVER (PARTITION BY entity_id ORDER BY rn)) AS level_shift
    FROM rolling_mean
    -- Bỏ các điểm chưa đủ window (rn < window_size) và điểm đầu không có LAG
    WHERE rn >= {{ window_size }}
),

-- Tìm điểm có shift lớn nhất
ranked_shifts AS (
    SELECT
        entity_id,
        rn,
        n,
        level_shift,
        RANK() OVER (PARTITION BY entity_id ORDER BY level_shift DESC NULLS LAST) AS rnk
    FROM mean_diffs
)

SELECT
    entity_id,
    MAX(level_shift) AS max_level_shift,
    MAX(CASE WHEN rnk = 1 THEN rn END) AS max_level_shift_index,
    -- Chuẩn hoá index về [0,1] để so sánh giữa các series có độ dài khác nhau
    MAX(CASE WHEN rnk = 1 THEN rn * 1.0 / NULLIF(n, 0) END) AS max_level_shift_index_norm
FROM ranked_shifts
GROUP BY entity_id
ORDER BY entity_id
