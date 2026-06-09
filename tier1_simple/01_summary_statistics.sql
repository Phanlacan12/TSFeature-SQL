-- =============================================================================
-- 01_summary_statistics.sql
-- Features: mean, variance, std, min, max, median, q5, q25, q75, q95,
-- range, iqr, skewness, excess_kurtosis
-- Tier 1 — pure aggregation, tính riêng từng entity_id
-- =============================================================================

WITH ts_input AS (
    SELECT
        CAST({{ entity_col }} AS VARCHAR) AS entity_id,
        CAST({{ ts_col }} AS DATE) AS ts,
        CAST({{ value_col }} AS DOUBLE) AS y
    FROM {{ source_table }}
    {% if filter_clause %}WHERE {{ filter_clause }}{% endif %}
),

-- Tính mean/std/var PER ROW qua window function để dùng cho skewness/kurtosis
-- mà không cần JOIN lại (tránh bug many-to-many)
stats_per_row AS (
    SELECT
        entity_id,
        y,
        AVG(y) OVER (PARTITION BY entity_id) AS mu,
        STDDEV_SAMP(y) OVER (PARTITION BY entity_id) AS sigma,
        VAR_SAMP(y) OVER (PARTITION BY entity_id) AS sigma2
    FROM ts_input
)

SELECT
    entity_id,

    -- Central tendency
    MAX(mu) AS mean,
    APPROX_PERCENTILE(y, 0.5) AS median,

    -- Dispersion
    MAX(sigma2) AS variance,
    MAX(sigma) AS std,
    MAX(y) - MIN(y) AS range,

    -- Extremes
    MIN(y) AS y_min,
    MAX(y) AS y_max,

    -- Quantiles
    APPROX_PERCENTILE(y, 0.05) AS q5,
    APPROX_PERCENTILE(y, 0.25) AS q25,
    APPROX_PERCENTILE(y, 0.75) AS q75,
    APPROX_PERCENTILE(y, 0.95) AS q95,

    -- IQR
    APPROX_PERCENTILE(y, 0.75)
        - APPROX_PERCENTILE(y, 0.25) AS iqr,

    -- Skewness: E[(y-mu)^3] / sigma^3
    -- Mỗi series tính độc lập qua PARTITION BY entity_id ở bước trên
    AVG(POWER(y - mu, 3))
        / NULLIF(POWER(MAX(sigma), 3), 0) AS skewness,

    -- Excess kurtosis: E[(y-mu)^4] / sigma^4 - 3
    AVG(POWER(y - mu, 4))
        / NULLIF(POWER(MAX(sigma2), 2), 0) - 3 AS excess_kurtosis

FROM stats_per_row
GROUP BY entity_id
ORDER BY entity_id
