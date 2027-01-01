| 轮次 | 说明 | t995(s) | e2e catchup(s) | producer(s) | trails/s (t995) | trails/s (e2e) | 追平纯trails/s(至t995) | ODS行/s(e2e) | 追平ODS中位/s | patch | max cgroup GB |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| B5_debounce10s_flush1s | 组合：B4 防抖10s + B2 flush 1000ms（其余同 B0 | 257.6 | 273.5 | 138.5 | 781.3 | 735.9 | 886.0 | 10290.2 | 12335 | 11832 | 8.59 |
| B6_debounce20s | 剂量：相对 B0 仅加闭合防抖 trail.close.debounce | 262.3 | 278.1 | 138.5 | 767.0 | 723.5 | 901.7 | 10097.9 | 13333 | 10875 | 8.59 |
