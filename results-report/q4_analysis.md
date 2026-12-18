# Q4 scaling analysis

Source: `results-report/q4_scaling.csv` — 81 runs, N in [1000, 500000], variants: distinct, shared, serial.

## Marginal cost per added volume (linear fit)

| variant | memory (B/vol) | file (B/vol) | load (µs/vol) | R² (mem) | slope stability (mem, mean±σ B/vol) |
|---------|---------------:|-------------:|--------------:|---------:|-------------------------------------|
| distinct (no sharing) | 560 | 127 | 7.82 | 1.000 | 560 ± 0 |
| shared (reference counting) | 368 | 76 | 4.09 | 1.000 | 368 ± 0 |
| serial (GeoSerialTransformer) | 0 | 0 | -0.00 | 0.112 | 0 ± 0 |

## Effect of the documented techniques at N = 500,000 (median, % of no-share baseline)

| technique | memory | file size | load time |
|-----------|-------:|----------:|----------:|
| shared (reference counting) | 66% | 60% | 53% |
| serial (GeoSerialTransformer) | 0% | 0% | 0% |

## Median by N

| variant | N | memory (MB) | file (MB) | write (s) | load (ms) |
|---------|--:|------------:|----------:|----------:|----------:|
| distinct | 1000 | 1.1 | 0.32 | 0.56 | 24.0 |
| distinct | 2000 | 1.7 | 0.43 | 0.61 | 34.8 |
| distinct | 5000 | 3.3 | 0.75 | 0.71 | 72.6 |
| distinct | 10000 | 6.0 | 1.29 | 0.83 | 123.0 |
| distinct | 20000 | 11.3 | 2.41 | 0.94 | 185.8 |
| distinct | 50000 | 27.3 | 5.99 | 1.72 | 492.0 |
| distinct | 100000 | 54.0 | 12.05 | 3.00 | 903.6 |
| distinct | 200000 | 107.4 | 24.24 | 5.64 | 1648.0 |
| distinct | 500000 | 267.6 | 60.80 | 12.98 | 3934.4 |
| shared | 1000 | 1.0 | 0.27 | 0.58 | 19.4 |
| shared | 2000 | 1.3 | 0.34 | 0.60 | 33.1 |
| shared | 5000 | 2.3 | 0.53 | 0.64 | 59.2 |
| shared | 10000 | 4.1 | 0.85 | 0.72 | 84.8 |
| shared | 20000 | 7.6 | 1.53 | 0.85 | 120.8 |
| shared | 50000 | 18.2 | 3.70 | 1.40 | 317.7 |
| shared | 100000 | 35.7 | 7.35 | 2.24 | 481.7 |
| shared | 200000 | 70.8 | 14.64 | 4.08 | 915.5 |
| shared | 500000 | 176.1 | 36.52 | 9.52 | 2071.7 |
| serial | 1000 | 0.6 | 0.20 | 0.52 | 10.6 |
| serial | 2000 | 0.6 | 0.20 | 0.52 | 10.4 |
| serial | 5000 | 0.6 | 0.20 | 0.53 | 8.7 |
| serial | 10000 | 0.6 | 0.20 | 0.56 | 11.8 |
| serial | 20000 | 0.6 | 0.20 | 0.54 | 11.1 |
| serial | 50000 | 0.6 | 0.20 | 0.52 | 13.1 |
| serial | 100000 | 0.6 | 0.20 | 0.53 | 10.1 |
| serial | 200000 | 0.6 | 0.20 | 0.55 | 8.9 |
| serial | 500000 | 0.6 | 0.20 | 0.55 | 8.6 |

## One-line classification

- distinct & shared: **O(N)** on all three measures (R² ≈ 1.000); shared reduces the per-volume slope but does not change the order.
- serial: **O(1)** — slope ≈ 0.0 B/vol memory, 0.0 B/vol file (R² mem 0.112, i.e. no trend).
