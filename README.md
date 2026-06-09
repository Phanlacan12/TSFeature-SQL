# sql_package — tsfeature SQL Scripts

Port các time series features từ thư viện R [`tsfeatures`](https://github.com/robjhyndman/tsfeatures) và Python [`tsfeatures`](https://github.com/Nixtla/tsfeatures) sang SQL thuần (Trino/Presto-compatible, ANSI SQL).

---

## Cấu trúc thư mục

```
sql_package/
├── _template.sql               # Input CTE template (copy vào đầu mọi script)
├── tier1_simple/
│   ├── 01_summary_statistics.sql   # mean, var, std, median, min, max, quantiles, skewness, kurtosis
│   ├── 02_series_length.sql        # series_length, n_missing, ts_start, ts_end
│   ├── 03_sparsity.sql             # sparsity (zero_proportion), nonzero_proportion
│   ├── 04_count_entropy.sql        # count_entropy (Shannon entropy trên value distribution)
│   ├── 05_crossing_points.sql      # crossing_points (lần chuỗi cắt median)
│   └── 06_flat_spots.sql           # flat_spots (run dài nhất trong 10 bins)
├── tier2_windows/
│   ├── 07_lumpiness_stability.sql  # lumpiness, stability (non-overlapping tiled windows)
│   ├── 08_max_level_shift.sql      # max_level_shift + index (rolling mean diff)
│   ├── 09_max_var_shift.sql        # max_var_shift + index (rolling variance diff)
│   ├── 10_acf_features.sql         # x_acf1, x_acf10, diff1_acf1/10, diff2_acf1/10
│   └── 11_intervals.sql            # intervals_mean, intervals_sd (intermittent series)
├── tier3_approx/
│   ├── 12_arch_stat.sql            # arch_lm (ARCH LM test, SQL approximation)
│   └── 13_nonlinearity_approx.sql  # nonlinearity (Teräsvirta test, SQL approximation)
└── combined/
    └── all_features.sql            # Master query: toàn bộ features trong một lần chạy
```

---

## Input Contract

Mọi script đều nhận input **tối thiểu 3 cột**:

| Vai trò | Tên chuẩn hoá | Ví dụ tên thực tế |
|---------|--------------|------------------|
| Series identifier | `entity_id` | `ma_xa`, `series_id`, `MaSoThue` |
| Time index | `ts` | `thoi_gian`, `timestamp`, `ngay` |
| Target value | `y` | `So_luong`, `NoThue`, `GiaTri` |

---

## Sử dụng

### Cách 1: Chạy từng feature riêng (Jinja2 render)

```python
from jinja2 import Template

with open("tier1_simple/05_crossing_points.sql") as f:
    sql = Template(f.read()).render(
        source_table  = "catalog.schema.admin_violations",
        entity_col    = "ma_xa",
        ts_col        = "thoi_gian",
        value_col     = "So_luong",
        filter_clause = "nam = 2023",
    )
conn.execute(sql)
```

### Cách 2: Chạy toàn bộ features (all_features.sql)

```python
from jinja2 import Template

with open("combined/all_features.sql") as f:
    sql = Template(f.read()).render(
        source_table  = "catalog.schema.admin_violations",
        entity_col    = "ma_xa",
        ts_col        = "thoi_gian",
        value_col     = "So_luong",
        window_size   = 12,   # monthly data
        arch_lags     = 12,
    )
df_features = conn.execute(sql).fetchdf()
```

### Tham số Jinja2

| Tham số | Bắt buộc | Mặc định | Mô tả |
|---------|----------|----------|-------|
| `{{ source_table }}` | ✓ | — | Tên bảng nguồn |
| `{{ entity_col }}` | ✓ | — | Tên cột series id |
| `{{ ts_col }}` | ✓ | — | Tên cột thời gian |
| `{{ value_col }}` | ✓ | — | Tên cột giá trị |
| `{{ filter_clause }}` | | `""` | Điều kiện WHERE |
| `{{ window_size }}` | | `10` | Kích thước tiled window (dùng `12` cho monthly, `7` cho daily) |
| `{{ arch_lags }}` | | `12` | Số lags cho ARCH test |

---

## Features Được Implement (34 features)

| Feature | Script | Tier | Mô tả |
|---------|--------|------|-------|
| `series_length` | 02 | 1 | Số điểm trong chuỗi |
| `n_missing` | 02 | 1 | Số điểm NULL |
| `mean` | 01 | 1 | Trung bình |
| `variance` | 01 | 1 | Phương sai mẫu |
| `std` | 01 | 1 | Độ lệch chuẩn mẫu |
| `y_min`, `y_max` | 01 | 1 | Min/Max |
| `range` | 01 | 1 | Max - Min |
| `median` | 01 | 1 | Trung vị |
| `q5`, `q25`, `q75`, `q95` | 01 | 1 | Phân vị |
| `iqr` | 01 | 1 | Interquartile range |
| `skewness` | 01 | 1 | Độ lệch phân phối |
| `excess_kurtosis` | 01 | 1 | Độ nhọn dư (Fisher) |
| `sparsity` | 03 | 1 | Tỉ lệ điểm = 0 |
| `count_entropy` | 04 | 1 | Shannon entropy trên distribution |
| `crossing_points` | 05 | 1 | Số lần cắt median |
| `flat_spots` | 06 | 1 | Run dài nhất trong 10 bins |
| `lumpiness` | 07 | 2 | Var của variances qua tiled windows |
| `stability` | 07 | 2 | Var của means qua tiled windows |
| `max_level_shift` | 08 | 2 | Jump lớn nhất trong rolling mean |
| `max_level_shift_index_norm` | 08 | 2 | Vị trí jump (chuẩn hoá) |
| `max_var_shift` | 09 | 2 | Jump lớn nhất trong rolling variance |
| `max_var_shift_index_norm` | 09 | 2 | Vị trí jump (chuẩn hoá) |
| `x_acf1` | 10 | 2 | ACF lag 1 chuỗi gốc |
| `x_acf10` | 10 | 2 | Σ ACF² lag 1..10 chuỗi gốc |
| `diff1_acf1` | 10 | 2 | ACF lag 1 sai phân bậc 1 |
| `diff1_acf10` | 10 | 2 | Σ ACF² lag 1..10 sai phân bậc 1 |
| `diff2_acf1` | 10 | 2 | ACF lag 1 sai phân bậc 2 |
| `diff2_acf10` | 10 | 2 | Σ ACF² lag 1..10 sai phân bậc 2 |
| `intervals_mean` | 11 | 2 | ADI — trung bình khoảng cách giữa non-zero |
| `intervals_sd` | 11 | 2 | Độ lệch chuẩn khoảng cách |
| `arch_lm` | 12 | 3* | ARCH LM test (approximation) |
| `nonlinearity` | 13 | 3* | Teräsvirta nonlinearity test (approximation) |

*Tier 3 = xấp xỉ SQL, kết quả gần đúng với Python tsfeatures

---

## Features Không Implement (yêu cầu thuật toán iterative)

| Feature | Lý do |
|---------|-------|
| `stl_features` | LOESS decomposition — không khả thi trong SQL |
| `hurst` | Fractional differencing iterative — không khả thi |
| `guerrero` | Box-Cox λ optimization — không khả thi |
| `holt_parameters`, `hw_parameters` | Exponential smoothing fitting — không khả thi |
| `heterogeneity` | GARCH(1,1) fitting — không khả thi |
| `unitroot_kpss`, `unitroot_pp` | Statistical hypothesis tests — không khả thi |
| `pacf_features` | Yule-Walker iteration — không khả thi |

Tính các features này trong Python rồi JOIN kết quả vào SQL output.

---

## Verification

So sánh kết quả SQL với Python tsfeatures:

```python
from tsfeatures import tsfeatures
import pandas as pd

df = pd.read_parquet("your_data.parquet")
py_features = tsfeatures(df, features=[
    acf_features, crossing_points, flat_spots,
    lumpiness, stability, series_length, sparsity
])

sql_features = conn.execute(rendered_sql).fetchdf()

# So sánh
diff = py_features.merge(sql_features, on="unique_id").eval(
    "acf1_diff = x_acf1_x - x_acf1_y"
)
```
