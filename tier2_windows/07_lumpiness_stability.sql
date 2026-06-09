-- =============================================================================
-- 07_lumpiness_stability.sql
-- Features: lumpiness, stability
-- Tier 2 — tiled (non-overlapping) windows
--
-- Thuật toán:
-- Chia chuỗi thành W = CEIL(n / window_size) cửa sổ không chồng lấp,
-- mỗi cửa sổ rộng {{ window_size }} điểm (mặc định 10).
-- window_id = FLOOR((rn - 1) / window_size)
--
-- lumpiness = VAR_SAMP của {VAR_SAMP trong từng cửa sổ}
-- stability = VAR_SAMP của {AVG trong từng cửa sổ}
--
-- Ý nghĩa:
-- lumpiness cao -> phương sai không đều, chuỗi "lồi lõm"
-- stability cao -> trung bình thay đổi nhiều theo thời gian (phi tuyến)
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
        ROW_NUMBER() OVER (PARTITION BY entity_id ORDER BY ts) AS rn
    FROM ts_input
),

-- Gán window_id cho từng điểm (non-overlapping)
windowed AS (
    SELECT
        entity_id,
        y,
        FLOOR((rn - 1) / {{ window_size }}) AS window_id
    FROM ts_ranked
),

-- Tính mean và variance trong mỗi cửa sổ
window_stats AS (
    SELECT
        entity_id,
        window_id,
        AVG(y) AS w_mean,
        VAR_SAMP(y) AS w_var
    FROM windowed
    GROUP BY entity_id, window_id
)

SELECT
    entity_id,
    VAR_SAMP(w_var) AS lumpiness,
    VAR_SAMP(w_mean) AS stability
FROM window_stats
GROUP BY entity_id
ORDER BY entity_id
