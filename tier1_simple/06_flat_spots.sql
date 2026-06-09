-- =============================================================================
-- 06_flat_spots.sql
-- Feature: flat_spots
-- Tier 2 — độ dài run dài nhất khi chia range thành 10 bins bằng nhau
--
-- Thuật toán:
-- 1. Chia range [min, max] thành 10 khoảng bằng nhau -> bin_id in [1..10]
-- 2. Với mỗi điểm theo thứ tự thời gian: gán bin_id
-- 3. Tìm run dài nhất của cùng bin_id liên tiếp -> flat_spots
-- Ý nghĩa: giá trị cao -> chuỗi bị "kẹt" ở một vùng giá trị trong thời gian dài
-- =============================================================================

WITH ts_input AS (
    SELECT
        CAST({{ entity_col }} AS VARCHAR) AS entity_id,
        CAST({{ ts_col }} AS DATE) AS ts,
        CAST({{ value_col }} AS DOUBLE) AS y
    FROM {{ source_table }}
    {% if filter_clause %}WHERE {{ filter_clause }}{% endif %}
),

-- Tính min/max để xác định bin boundaries
range_cte AS (
    SELECT
        entity_id,
        MIN(y) AS y_min,
        MAX(y) AS y_max
    FROM ts_input
    GROUP BY entity_id
),

-- Gán bin_id: FLOOR((y - y_min) / bin_width) clamped về [1, 10]
binned AS (
    SELECT
        t.entity_id,
        t.ts,
        t.y,
        ROW_NUMBER() OVER (PARTITION BY t.entity_id ORDER BY t.ts) AS rn,
        -- bin_id từ 1..10; điểm tại max -> bin 10
        LEAST(10,
            FLOOR(
                (t.y - r.y_min)
                / NULLIF((r.y_max - r.y_min) / 10.0, 0)
            ) + 1
        ) AS bin_id
    FROM ts_input t
    JOIN range_cte r USING (entity_id)
),

-- Phát hiện điểm bắt đầu run mới: khi bin_id thay đổi so với trước
run_flags AS (
    SELECT
        entity_id,
        rn,
        bin_id,
        CASE
            WHEN bin_id != LAG(bin_id) OVER (PARTITION BY entity_id ORDER BY rn)
              OR LAG(bin_id) OVER (PARTITION BY entity_id ORDER BY rn) IS NULL
            THEN 1 ELSE 0
        END AS is_new_run
    FROM binned
),

-- Đánh số run_id cho mỗi entity
run_ids AS (
    SELECT
        entity_id,
        rn,
        bin_id,
        SUM(is_new_run) OVER (PARTITION BY entity_id ORDER BY rn) AS run_id
    FROM run_flags
),

-- Đếm độ dài mỗi run
run_lengths AS (
    SELECT
        entity_id,
        run_id,
        COUNT(*) AS run_len
    FROM run_ids
    GROUP BY entity_id, run_id
)

SELECT
    entity_id,
    MAX(run_len) AS flat_spots
FROM run_lengths
GROUP BY entity_id
ORDER BY entity_id
