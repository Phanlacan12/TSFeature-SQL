-- =============================================================================
-- _template.sql — Input CTE template (copy vào đầu mọi script)
--
-- Jinja2 parameters (bắt buộc):
-- {{ source_table }} — tên bảng nguồn, e.g. catalog.schema.admin_violations
-- {{ entity_col }} — tên cột series id, e.g. ma_xa | series_id | MaSoThue
-- {{ ts_col }} — tên cột thời gian, e.g. thoi_gian | timestamp | ngay
-- {{ value_col }} — tên cột giá trị, e.g. So_luong | NoThue | GiaTri
--
-- Jinja2 parameters (tuỳ chọn):
-- {{ filter_clause }} — điều kiện WHERE, e.g. nam = 2023
-- {{ window_size }} — kích thước tiled window (default 10; dùng 12 monthly, 7 daily)
--
-- Input tối thiểu 3 cột: entity_id (VARCHAR) | ts (DATE/TIMESTAMP) | y (DOUBLE)
-- Output chuẩn: entity_id (VARCHAR) | <feature_columns>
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
        entity_id,
        ts,
        y,
        ROW_NUMBER() OVER (PARTITION BY entity_id ORDER BY ts) AS rn,
        COUNT(*) OVER (PARTITION BY entity_id) AS n
    FROM ts_input
)

-- Thêm feature CTEs sau đây, kết thúc bằng SELECT entity_id, <features> FROM ...
