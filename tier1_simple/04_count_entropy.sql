-- =============================================================================
-- 04_count_entropy.sql
-- Feature: count_entropy
-- Tier 1 — Shannon entropy trên phân phối tần suất của giá trị
--
-- Công thức: H = -SUM p_i * ln(p_i) với p_i = count(y = v_i) / n
-- Ý nghĩa: độ đa dạng giá trị trong chuỗi; entropy thấp -> chuỗi lặp lại nhiều
-- Lưu ý: đây là count entropy (tần suất giá trị) khác spectral entropy
-- =============================================================================

WITH ts_input AS (
    SELECT
        CAST({{ entity_col }} AS VARCHAR) AS entity_id,
        CAST({{ ts_col }} AS DATE) AS ts,
        CAST({{ value_col }} AS DOUBLE) AS y
    FROM {{ source_table }}
    {% if filter_clause %}WHERE {{ filter_clause }}{% endif %}
),

-- Đếm tần suất từng giá trị trong mỗi series
value_counts AS (
    SELECT
        entity_id,
        y,
        COUNT(*) AS cnt
    FROM ts_input
    GROUP BY entity_id, y
),

-- Tính xác suất và entropy contribution từng giá trị
entropy_parts AS (
    SELECT
        entity_id,
        cnt,
        SUM(cnt) OVER (PARTITION BY entity_id) AS total,
        cnt * 1.0 / SUM(cnt) OVER (PARTITION BY entity_id) AS p
    FROM value_counts
)

SELECT
    entity_id,
    -- count_entropy: chỉ tính trên giá trị > 0 (theo Python tsfeatures convention)
    -SUM(CASE WHEN p > 0 THEN p * LN(p) ELSE 0 END) AS count_entropy
FROM entropy_parts
GROUP BY entity_id
ORDER BY entity_id
