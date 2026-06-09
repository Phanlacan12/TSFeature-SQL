-- =============================================================================
-- 02_series_length.sql
-- Features: series_length (n), n_missing (if gaps expected in ts)
-- Tier 1 — COUNT aggregation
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
    COUNT(CASE WHEN y IS NULL THEN 1 END) AS n_missing,
    COUNT(CASE WHEN y IS NOT NULL THEN 1 END) AS n_valid,
    MIN(ts) AS ts_start,
    MAX(ts) AS ts_end
FROM ts_input
GROUP BY entity_id
ORDER BY entity_id
