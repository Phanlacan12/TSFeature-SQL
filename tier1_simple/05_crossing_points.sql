-- =============================================================================
-- 05_crossing_points.sql
-- Feature: crossing_points
-- Tier 1/2 — đếm số lần chuỗi cắt qua median
--
-- Công thức: count của t sao cho (y_t - med) và (y_{t-1} - med) khác dấu
-- Bỏ qua các điểm y == median (sign = 0)
-- Ý nghĩa: chuỗi có nhiều crossing points -> mean-reverting, ít có xu hướng
-- =============================================================================

WITH ts_input AS (
    SELECT
        CAST({{ entity_col }} AS VARCHAR) AS entity_id,
        CAST({{ ts_col }} AS DATE) AS ts,
        CAST({{ value_col }} AS DOUBLE) AS y
    FROM {{ source_table }}
    {% if filter_clause %}WHERE {{ filter_clause }}{% endif %}
),

-- Tính median cho từng series
median_cte AS (
    SELECT
        entity_id,
        APPROX_PERCENTILE(y, 0.5) AS med
    FROM ts_input
    GROUP BY entity_id
),

-- Gắn median vào từng điểm và tính sign của (y - median)
signed AS (
    SELECT
        t.entity_id,
        t.ts,
        SIGN(t.y - m.med) AS s
    FROM ts_input t
    JOIN median_cte m USING (entity_id)
),

-- LAG để so sánh sign liên tiếp
lagged AS (
    SELECT
        entity_id,
        ts,
        s,
        LAG(s) OVER (PARTITION BY entity_id ORDER BY ts) AS s_prev
    FROM signed
)

SELECT
    entity_id,
    COUNT(
        CASE
            WHEN s != s_prev -- sign thay đổi
             AND s != 0 -- không đứng đúng tại median
             AND s_prev != 0 -- điểm trước cũng không đứng tại median
             AND s_prev IS NOT NULL -- không phải điểm đầu tiên
            THEN 1
        END
    ) AS crossing_points
FROM lagged
GROUP BY entity_id
ORDER BY entity_id
