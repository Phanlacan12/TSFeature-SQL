-- =============================================================================
-- 03_sparsity.sql
-- Features: sparsity (zero_proportion), nonzero_proportion
-- Tier 1 — COUNT / total
-- Ý nghĩa: tỉ lệ điểm = 0 trong chuỗi; cao -> chuỗi thưa (intermittent demand)
-- =============================================================================

WITH ts_input AS (
    SELECT
        CAST({{ entity_col }} AS VARCHAR) AS entity_id,
        CAST({{ ts_col }} AS DATE) AS ts,
        CAST({{ value_col }} AS DOUBLE) AS y
    FROM {{ source_table }}
    {% if filter_clause %}WHERE {{ filter_clause }}{% endif %}
)

SELECT
    entity_id,
    COUNT(*) AS series_length,
    COUNT(CASE WHEN y = 0 THEN 1 END) AS n_zeros,
    COUNT(CASE WHEN y = 0 THEN 1 END) * 1.0 / NULLIF(COUNT(*), 0) AS sparsity,
    1.0 - COUNT(CASE WHEN y = 0 THEN 1 END) * 1.0 / NULLIF(COUNT(*), 0) AS nonzero_proportion
FROM ts_input
GROUP BY entity_id
ORDER BY entity_id
