-- =============================================================================
-- 12_arch_stat.sql
-- Feature: arch_lm (ARCH LM test statistic — approximation)
-- Tier 3 — xấp xỉ trong SQL
--
-- Công thức gốc (Engle 1982):
-- 1. Fit AR(p) lên y, lấy residuals e_t
-- 2. Regress e_t^2 lên LAG(e_t^2, 1..lags)
-- 3. arch_lm = R^2 của regression đó
--
-- Xấp xỉ SQL (simplified, không fit AR):
-- 1. Dùng y trực tiếp thay AR residuals (pre-whitened = y - mean)
-- 2. Lấy z_t = (y_t - mean)^2
-- 3. Regress z_t lên z_{t-1}, ..., z_{t-lags}
-- 4. R^2 = 1 - VAR(residuals) / VAR(z)
-- Với OLS 1 biến: R^2 ~= CORR(z_t, z_{t-1})^2 (nếu lags=1)
-- Với nhiều lag: sum(corr(z_t, z_{t-k})^2) / lags (approximate)
--
-- Lưu ý: đây là approximation — kết quả gần đúng với Python tsfeatures
-- nếu chuỗi đã stationary/mean-zero.
-- =============================================================================

{% set arch_lags = arch_lags | default(12) %}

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

-- Tính mean và z_t = (y_t - mean)^2
centered AS (
    SELECT
        entity_id,
        rn,
        POWER(y - AVG(y) OVER (PARTITION BY entity_id), 2) AS z
    FROM ts_ranked
),

-- Tạo lagged z
z_lagged AS (
    SELECT
        entity_id, rn, z,
        LAG(z, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l1,
        LAG(z, 2) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l2,
        LAG(z, 3) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l3,
        LAG(z, 4) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l4,
        LAG(z, 5) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l5,
        LAG(z, 6) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l6,
        LAG(z, 7) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l7,
        LAG(z, 8) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l8,
        LAG(z, 9) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l9,
        LAG(z, 10) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l10,
        LAG(z, 11) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l11,
        LAG(z, 12) OVER (PARTITION BY entity_id ORDER BY rn) AS z_l12
    FROM centered
),

-- Tính correlation giữa z và các lag của z
arch_corr AS (
    SELECT
        entity_id,
        CORR(z, z_l1) AS r1,
        CORR(z, z_l2) AS r2,
        CORR(z, z_l3) AS r3,
        CORR(z, z_l4) AS r4,
        CORR(z, z_l5) AS r5,
        CORR(z, z_l6) AS r6,
        CORR(z, z_l7) AS r7,
        CORR(z, z_l8) AS r8,
        CORR(z, z_l9) AS r9,
        CORR(z, z_l10) AS r10,
        CORR(z, z_l11) AS r11,
        CORR(z, z_l12) AS r12
    FROM z_lagged
    GROUP BY entity_id
)

SELECT
    entity_id,
    -- R^2 xấp xỉ = trung bình bình phương các correlation coefficient
    (
        POWER(COALESCE(r1, 0), 2) + POWER(COALESCE(r2, 0), 2)
      + POWER(COALESCE(r3, 0), 2) + POWER(COALESCE(r4, 0), 2)
      + POWER(COALESCE(r5, 0), 2) + POWER(COALESCE(r6, 0), 2)
      + POWER(COALESCE(r7, 0), 2) + POWER(COALESCE(r8, 0), 2)
      + POWER(COALESCE(r9, 0), 2) + POWER(COALESCE(r10, 0), 2)
      + POWER(COALESCE(r11, 0), 2) + POWER(COALESCE(r12, 0), 2)
    ) / {{ arch_lags }} AS arch_lm
FROM arch_corr
ORDER BY entity_id
