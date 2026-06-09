-- =============================================================================
-- 11_intervals.sql
-- Features: intervals_mean, intervals_sd
-- Tier 2 — khoảng cách giữa các lần có giá trị (dành cho chuỗi thưa/intermittent)
--
-- Thuật toán:
-- 1. Xác định các điểm "active" (y > 0 hoặc y IS NOT NULL)
-- 2. Tính khoảng cách (theo step) giữa hai điểm active liên tiếp
-- 3. intervals_mean = trung bình khoảng cách
-- 4. intervals_sd = độ lệch chuẩn khoảng cách
--
-- Ý nghĩa: cho chuỗi demand thưa — intervals_mean là ADI (Average Demand Interval)
-- Nếu ADI > 1.32 -> intermittent demand (Croston criterion)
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

-- Chỉ lấy các điểm active (y > 0)
active_points AS (
    SELECT
        entity_id,
        rn
    FROM ts_ranked
    WHERE y > 0
),

-- Tính khoảng cách giữa hai điểm active liên tiếp
intervals AS (
    SELECT
        entity_id,
        rn - LAG(rn) OVER (PARTITION BY entity_id ORDER BY rn) AS gap
    FROM active_points
)

SELECT
    entity_id,
    COUNT(gap) AS n_intervals,
    AVG(gap) AS intervals_mean,
    STDDEV_SAMP(gap) AS intervals_sd,
    MIN(gap) AS intervals_min,
    MAX(gap) AS intervals_max
FROM intervals
WHERE gap IS NOT NULL
GROUP BY entity_id
ORDER BY entity_id
