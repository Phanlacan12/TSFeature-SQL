-- =============================================================================
-- combined/all_features.sql
-- Master query: tính toàn bộ tsfeature (Tier 1 + 2 + 3) trong một lần chạy
--
-- Jinja2 parameters (bắt buộc):
-- {{ source_table }} — e.g. catalog.schema.admin_violations
-- {{ entity_col }} — e.g. ma_xa | series_id | MaSoThue
-- {{ ts_col }} — e.g. thoi_gian | timestamp
-- {{ value_col }} — e.g. So_luong | NoThue | GiaTri
--
-- Jinja2 parameters (tuỳ chọn):
-- {{ filter_clause }} — e.g. nam = 2023
-- {{ window_size }} — default 10; dùng 12 cho monthly, 7 cho daily
-- {{ arch_lags }} — default 12
--
-- Output: wide format, 1 row per entity_id
--
-- Đảm bảo tính riêng từng series:
-- - Mọi window function đều có PARTITION BY entity_id
-- - Không có JOIN many-to-many giữa các series
-- - dy2 được tính trong CTE riêng (không nested window function)
-- =============================================================================

{% set ws = window_size | default(10) %}
{% set lags = arch_lags | default(12) %}

WITH

-- --- INPUT --------------------------------------------------------------------
ts_input AS (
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

-- --- TIER 1: SUMMARY STATISTICS -----------------------------------------------
-- Dùng window function để tính mean/std PER ROW trước rồi aggregate sau
-- -> tránh bug many-to-many JOIN khi tính skewness/kurtosis
stats_per_row AS (
    SELECT
        entity_id, y,
        AVG(y) OVER (PARTITION BY entity_id) AS mu,
        STDDEV_SAMP(y) OVER (PARTITION BY entity_id) AS sigma,
        VAR_SAMP(y) OVER (PARTITION BY entity_id) AS sigma2
    FROM ts_input
),

base_stats AS (
    SELECT
        entity_id,
        COUNT(*) AS series_length,
        MAX(mu) AS mean,
        MAX(sigma2) AS variance,
        MAX(sigma) AS std,
        MIN(y) AS y_min,
        MAX(y) AS y_max,
        MAX(y) - MIN(y) AS range,
        APPROX_PERCENTILE(y, 0.5) AS median,
        APPROX_PERCENTILE(y, 0.05) AS q5,
        APPROX_PERCENTILE(y, 0.25) AS q25,
        APPROX_PERCENTILE(y, 0.75) AS q75,
        APPROX_PERCENTILE(y, 0.95) AS q95,
        APPROX_PERCENTILE(y, 0.75)
            - APPROX_PERCENTILE(y, 0.25) AS iqr,
        COUNT(CASE WHEN y = 0 THEN 1 END) * 1.0
            / NULLIF(COUNT(*), 0) AS sparsity,
        COUNT(CASE WHEN y IS NULL THEN 1 END) AS n_missing,
        -- Skewness: E[(y-mu)^3] / sigma^3, mỗi series tính độc lập
        AVG(POWER(y - mu, 3))
            / NULLIF(POWER(MAX(sigma), 3), 0) AS skewness,
        -- Excess kurtosis: E[(y-mu)^4] / sigma^4 - 3
        AVG(POWER(y - mu, 4))
            / NULLIF(POWER(MAX(sigma2), 2), 0) - 3 AS excess_kurtosis
    FROM stats_per_row
    GROUP BY entity_id
),

-- --- TIER 1: COUNT ENTROPY ----------------------------------------------------
value_counts AS (
    SELECT entity_id, y, COUNT(*) AS cnt
    FROM ts_input
    GROUP BY entity_id, y
),
entropy_parts AS (
    SELECT entity_id,
        cnt * 1.0 / SUM(cnt) OVER (PARTITION BY entity_id) AS p
    FROM value_counts
),
count_entropy_cte AS (
    SELECT entity_id,
        -SUM(CASE WHEN p > 0 THEN p * LN(p) ELSE 0 END) AS count_entropy
    FROM entropy_parts
    GROUP BY entity_id
),

-- --- TIER 1: CROSSING POINTS --------------------------------------------------
median_cte AS (
    SELECT entity_id, APPROX_PERCENTILE(y, 0.5) AS med
    FROM ts_input GROUP BY entity_id
),
signed AS (
    SELECT t.entity_id, t.ts,
        SIGN(t.y - m.med) AS s
    FROM ts_input t JOIN median_cte m USING (entity_id)
),
lagged_signs AS (
    SELECT entity_id, s,
        LAG(s) OVER (PARTITION BY entity_id ORDER BY ts) AS s_prev
    FROM signed
),
crossing_points_cte AS (
    SELECT entity_id,
        COUNT(CASE WHEN s != s_prev AND s != 0 AND s_prev != 0
                        AND s_prev IS NOT NULL THEN 1 END) AS crossing_points
    FROM lagged_signs
    GROUP BY entity_id
),

-- --- TIER 1: FLAT SPOTS -------------------------------------------------------
-- Chia range của từng series thành 10 bins, tìm run dài nhất
binned AS (
    SELECT t.entity_id, t.ts,
        ROW_NUMBER() OVER (PARTITION BY t.entity_id ORDER BY t.ts) AS rn,
        LEAST(10, FLOOR(
            (t.y - b.y_min) / NULLIF((b.y_max - b.y_min) / 10.0, 0)
        ) + 1) AS bin_id
    FROM ts_input t JOIN base_stats b USING (entity_id)
),
run_flags AS (
    SELECT entity_id, rn, bin_id,
        CASE WHEN bin_id != LAG(bin_id) OVER (PARTITION BY entity_id ORDER BY rn)
              OR LAG(bin_id) OVER (PARTITION BY entity_id ORDER BY rn) IS NULL
             THEN 1 ELSE 0 END AS is_new_run
    FROM binned
),
run_ids AS (
    SELECT entity_id, rn,
        SUM(is_new_run) OVER (PARTITION BY entity_id ORDER BY rn) AS run_id
    FROM run_flags
),
flat_spots_cte AS (
    SELECT entity_id, MAX(cnt) AS flat_spots
    FROM (SELECT entity_id, run_id, COUNT(*) AS cnt FROM run_ids GROUP BY entity_id, run_id)
    GROUP BY entity_id
),

-- --- TIER 2: LUMPINESS & STABILITY -------------------------------------------
-- window_id = FLOOR((rn-1) / ws) -> tile series thành các cửa sổ không chồng
windowed AS (
    SELECT entity_id, y,
        FLOOR((rn - 1) / {{ ws }}) AS window_id
    FROM ts_ranked
),
window_stats AS (
    SELECT entity_id, window_id,
        AVG(y) AS w_mean, VAR_SAMP(y) AS w_var
    FROM windowed GROUP BY entity_id, window_id
),
lump_stab_cte AS (
    SELECT entity_id,
        VAR_SAMP(w_var) AS lumpiness,
        VAR_SAMP(w_mean) AS stability
    FROM window_stats GROUP BY entity_id
),

-- --- TIER 2: MAX LEVEL SHIFT -------------------------------------------------
rolling_mean_cte AS (
    SELECT entity_id, rn, n,
        AVG(y) OVER (
            PARTITION BY entity_id ORDER BY rn
            ROWS BETWEEN {{ ws - 1 }} PRECEDING AND CURRENT ROW
        ) AS rm
    FROM ts_ranked
),
level_diffs AS (
    SELECT entity_id, rn, n,
        ABS(rm - LAG(rm) OVER (PARTITION BY entity_id ORDER BY rn)) AS level_shift
    FROM rolling_mean_cte
    WHERE rn >= {{ ws }}
),
max_level_shift_cte AS (
    SELECT entity_id,
        MAX(level_shift) AS max_level_shift,
        MAX(CASE
            WHEN RANK() OVER (PARTITION BY entity_id ORDER BY level_shift DESC NULLS LAST) = 1
            THEN rn * 1.0 / NULLIF(n, 0)
        END) AS max_level_shift_index_norm
    FROM level_diffs
    GROUP BY entity_id
),

-- --- TIER 2: MAX VAR SHIFT ----------------------------------------------------
rolling_var_sums AS (
    SELECT entity_id, rn, n,
        SUM(y) OVER (PARTITION BY entity_id ORDER BY rn ROWS BETWEEN {{ ws - 1 }} PRECEDING AND CURRENT ROW) AS sy,
        SUM(y * y) OVER (PARTITION BY entity_id ORDER BY rn ROWS BETWEEN {{ ws - 1 }} PRECEDING AND CURRENT ROW) AS sy2,
        COUNT(y) OVER (PARTITION BY entity_id ORDER BY rn ROWS BETWEEN {{ ws - 1 }} PRECEDING AND CURRENT ROW) AS cnt
    FROM ts_ranked
),
rolling_var_cte AS (
    SELECT entity_id, rn, n,
        CASE WHEN cnt < 2 THEN NULL
             ELSE (sy2 - sy * sy / cnt) / (cnt - 1) END AS rv
    FROM rolling_var_sums WHERE rn >= {{ ws }}
),
var_diffs AS (
    SELECT entity_id, rn, n,
        ABS(rv - LAG(rv) OVER (PARTITION BY entity_id ORDER BY rn)) AS var_shift
    FROM rolling_var_cte
),
max_var_shift_cte AS (
    SELECT entity_id,
        MAX(var_shift) AS max_var_shift,
        MAX(CASE
            WHEN RANK() OVER (PARTITION BY entity_id ORDER BY var_shift DESC NULLS LAST) = 1
            THEN rn * 1.0 / NULLIF(n, 0)
        END) AS max_var_shift_index_norm
    FROM var_diffs
    GROUP BY entity_id
),

-- --- TIER 2: ACF FEATURES -----------------------------------------------------
-- dy2 tách thành 2 CTE riêng — không thể nest window function trong SQL
diff1_series AS (
    SELECT entity_id, ts, rn, y,
        y - LAG(y, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS dy1
    FROM ts_ranked
),
diff2_series AS (
    SELECT entity_id, ts, rn, y, dy1,
        dy1 - LAG(dy1, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS dy2
    FROM diff1_series
),
lag_cols AS (
    SELECT entity_id, rn, y, dy1, dy2,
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
acf_raw AS (
    SELECT entity_id,
        CORR(y, y_l1) AS ry1, CORR(y, y_l2) AS ry2, CORR(y, y_l3) AS ry3,
        CORR(y, y_l4) AS ry4, CORR(y, y_l5) AS ry5, CORR(y, y_l6) AS ry6,
        CORR(y, y_l7) AS ry7, CORR(y, y_l8) AS ry8, CORR(y, y_l9) AS ry9,
        CORR(y, y_l10) AS ry10,
        CORR(dy1, d1_l1) AS rd1_1, CORR(dy1, d1_l2) AS rd1_2,
        CORR(dy1, d1_l3) AS rd1_3, CORR(dy1, d1_l4) AS rd1_4,
        CORR(dy1, d1_l5) AS rd1_5, CORR(dy1, d1_l6) AS rd1_6,
        CORR(dy1, d1_l7) AS rd1_7, CORR(dy1, d1_l8) AS rd1_8,
        CORR(dy1, d1_l9) AS rd1_9, CORR(dy1, d1_l10) AS rd1_10,
        CORR(dy2, d2_l1) AS rd2_1, CORR(dy2, d2_l2) AS rd2_2,
        CORR(dy2, d2_l3) AS rd2_3, CORR(dy2, d2_l4) AS rd2_4,
        CORR(dy2, d2_l5) AS rd2_5, CORR(dy2, d2_l6) AS rd2_6,
        CORR(dy2, d2_l7) AS rd2_7, CORR(dy2, d2_l8) AS rd2_8,
        CORR(dy2, d2_l9) AS rd2_9, CORR(dy2, d2_l10) AS rd2_10
    FROM lag_cols GROUP BY entity_id
),
acf_cte AS (
    SELECT entity_id,
        ry1 AS x_acf1,
        POWER(COALESCE(ry1,0),2)+POWER(COALESCE(ry2,0),2)+POWER(COALESCE(ry3,0),2)
        +POWER(COALESCE(ry4,0),2)+POWER(COALESCE(ry5,0),2)+POWER(COALESCE(ry6,0),2)
        +POWER(COALESCE(ry7,0),2)+POWER(COALESCE(ry8,0),2)+POWER(COALESCE(ry9,0),2)
        +POWER(COALESCE(ry10,0),2) AS x_acf10,
        rd1_1 AS diff1_acf1,
        POWER(COALESCE(rd1_1,0),2)+POWER(COALESCE(rd1_2,0),2)+POWER(COALESCE(rd1_3,0),2)
        +POWER(COALESCE(rd1_4,0),2)+POWER(COALESCE(rd1_5,0),2)+POWER(COALESCE(rd1_6,0),2)
        +POWER(COALESCE(rd1_7,0),2)+POWER(COALESCE(rd1_8,0),2)+POWER(COALESCE(rd1_9,0),2)
        +POWER(COALESCE(rd1_10,0),2) AS diff1_acf10,
        rd2_1 AS diff2_acf1,
        POWER(COALESCE(rd2_1,0),2)+POWER(COALESCE(rd2_2,0),2)+POWER(COALESCE(rd2_3,0),2)
        +POWER(COALESCE(rd2_4,0),2)+POWER(COALESCE(rd2_5,0),2)+POWER(COALESCE(rd2_6,0),2)
        +POWER(COALESCE(rd2_7,0),2)+POWER(COALESCE(rd2_8,0),2)+POWER(COALESCE(rd2_9,0),2)
        +POWER(COALESCE(rd2_10,0),2) AS diff2_acf10
    FROM acf_raw
),

-- --- TIER 2: INTERVALS -------------------------------------------------------
active_points AS (
    SELECT entity_id, rn FROM ts_ranked WHERE y > 0
),
interval_gaps AS (
    SELECT entity_id,
        rn - LAG(rn) OVER (PARTITION BY entity_id ORDER BY rn) AS gap
    FROM active_points
),
intervals_cte AS (
    SELECT entity_id,
        AVG(gap) AS intervals_mean,
        STDDEV_SAMP(gap) AS intervals_sd
    FROM interval_gaps
    WHERE gap IS NOT NULL
    GROUP BY entity_id
),

-- --- TIER 3: ARCH STAT --------------------------------------------------------
centered AS (
    SELECT entity_id, rn,
        POWER(y - AVG(y) OVER (PARTITION BY entity_id), 2) AS z
    FROM ts_ranked
),
z_lagged AS (
    SELECT entity_id, rn, z,
        LAG(z, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS zl1,
        LAG(z, 2) OVER (PARTITION BY entity_id ORDER BY rn) AS zl2,
        LAG(z, 3) OVER (PARTITION BY entity_id ORDER BY rn) AS zl3,
        LAG(z, 4) OVER (PARTITION BY entity_id ORDER BY rn) AS zl4,
        LAG(z, 5) OVER (PARTITION BY entity_id ORDER BY rn) AS zl5,
        LAG(z, 6) OVER (PARTITION BY entity_id ORDER BY rn) AS zl6,
        LAG(z, 7) OVER (PARTITION BY entity_id ORDER BY rn) AS zl7,
        LAG(z, 8) OVER (PARTITION BY entity_id ORDER BY rn) AS zl8,
        LAG(z, 9) OVER (PARTITION BY entity_id ORDER BY rn) AS zl9,
        LAG(z, 10) OVER (PARTITION BY entity_id ORDER BY rn) AS zl10,
        LAG(z, 11) OVER (PARTITION BY entity_id ORDER BY rn) AS zl11,
        LAG(z, 12) OVER (PARTITION BY entity_id ORDER BY rn) AS zl12
    FROM centered
),
arch_cte AS (
    SELECT entity_id,
        (POWER(COALESCE(CORR(z,zl1),0),2)+POWER(COALESCE(CORR(z,zl2),0),2)
        +POWER(COALESCE(CORR(z,zl3),0),2)+POWER(COALESCE(CORR(z,zl4),0),2)
        +POWER(COALESCE(CORR(z,zl5),0),2)+POWER(COALESCE(CORR(z,zl6),0),2)
        +POWER(COALESCE(CORR(z,zl7),0),2)+POWER(COALESCE(CORR(z,zl8),0),2)
        +POWER(COALESCE(CORR(z,zl9),0),2)+POWER(COALESCE(CORR(z,zl10),0),2)
        +POWER(COALESCE(CORR(z,zl11),0),2)+POWER(COALESCE(CORR(z,zl12),0),2)
        ) / {{ lags }} AS arch_lm
    FROM z_lagged GROUP BY entity_id
),

-- --- TIER 3: NONLINEARITY -----------------------------------------------------
-- AR(1) fit per entity: b = CORR(y, y_lag1) * std(y) / std(y_lag1)
-- residual = y - (mean + b * (y_lag1 - mean_lag))
ar_input AS (
    SELECT entity_id, rn, y,
        LAG(y, 1) OVER (PARTITION BY entity_id ORDER BY rn) AS y_lag1
    FROM ts_ranked
),
ar_params AS (
    SELECT entity_id,
        AVG(y) AS my,
        AVG(y_lag1) AS my_lag,
        CORR(y, y_lag1) * STDDEV_SAMP(y) / NULLIF(STDDEV_SAMP(y_lag1), 0) AS b_ar1
    FROM ar_input WHERE y_lag1 IS NOT NULL GROUP BY entity_id
),
residuals_nl AS (
    SELECT a.entity_id, a.rn, a.y_lag1,
        a.y - (p.my + p.b_ar1 * (a.y_lag1 - p.my_lag)) AS e
    FROM ar_input a JOIN ar_params p USING (entity_id)
    WHERE a.y_lag1 IS NOT NULL
),
nonlinearity_cte AS (
    SELECT entity_id,
        COUNT(*) AS n_obs,
        10.0 * COUNT(*) *
            (POWER(COALESCE(CORR(e, POWER(y_lag1, 2)), 0), 2)
           + POWER(COALESCE(CORR(e, POWER(y_lag1, 3)), 0), 2)) / 2.0 AS nonlinearity
    FROM residuals_nl GROUP BY entity_id
)

-- --- FINAL JOIN — LEFT JOIN để giữ lại series không có intervals (non-sparse) -
SELECT
    b.entity_id,

    -- Series metadata
    b.series_length,
    b.n_missing,

    -- Summary statistics (tính riêng từng series)
    b.mean,
    b.variance,
    b.std,
    b.y_min,
    b.y_max,
    b.range,
    b.median,
    b.q5,
    b.q25,
    b.q75,
    b.q95,
    b.iqr,
    b.sparsity,
    b.skewness,
    b.excess_kurtosis,

    -- Tier 1 features
    e.count_entropy,
    cp.crossing_points,
    fs.flat_spots,

    -- Tier 2: window features (per series)
    ls.lumpiness,
    ls.stability,
    ml.max_level_shift,
    ml.max_level_shift_index_norm,
    mv.max_var_shift,
    mv.max_var_shift_index_norm,

    -- Tier 2: ACF features (per series)
    ac.x_acf1,
    ac.x_acf10,
    ac.diff1_acf1,
    ac.diff1_acf10,
    ac.diff2_acf1,
    ac.diff2_acf10,

    -- Tier 2: intervals (chỉ có giá trị cho sparse series, NULL cho dense)
    iv.intervals_mean,
    iv.intervals_sd,

    -- Tier 3: approximations (per series)
    ar.arch_lm,
    nl.nonlinearity

FROM base_stats b
LEFT JOIN count_entropy_cte e USING (entity_id)
LEFT JOIN crossing_points_cte cp USING (entity_id)
LEFT JOIN flat_spots_cte fs USING (entity_id)
LEFT JOIN lump_stab_cte ls USING (entity_id)
LEFT JOIN max_level_shift_cte ml USING (entity_id)
LEFT JOIN max_var_shift_cte mv USING (entity_id)
LEFT JOIN acf_cte ac USING (entity_id)
LEFT JOIN intervals_cte iv USING (entity_id)
LEFT JOIN arch_cte ar USING (entity_id)
LEFT JOIN nonlinearity_cte nl USING (entity_id)
ORDER BY b.entity_id
