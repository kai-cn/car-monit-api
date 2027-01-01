# 沙箱基准 v2 — 2027-01-01 14:28:55 +0800

## 环境
- boot_id: `7e065374-412a-432b-9112-de373dbfc316`
- CPU: AMD EPYC 9K84 96-Core Processor（宿主 32 核），**cgroup 配额 4.0 核**
- 内存: 宿主 None kB，**cgroup 上限 8.0 GiB**
- IO 目标: dev=None fs=None upperdir=/var/run/cloudstudio/warm-fb696c49-0e89-410e-9edc-8cbbf8ba7cad_fb696c49-0e89-410e-9edc-8cbbf8ba7cad/uupper/diff 可用=None GiB
- /dev/shm: 8.0 GiB；Docker 容器: ['cmt-es Up 19 minutes', 'cmt-kafka Up 19 minutes', 'cmt-pg18 Up 19 minutes', 'redis-single Up 13 minutes']
- fio: /usr/bin/fio（fio-3.36）

## CPU
- 单线程: 3,283,244 ops/s
- 4 线程: 11,029,521 ops/s（实测占用 4.005 核，限流 49 次）

## 内存
- memcpy: 17.3 GiB/s（工作集 1590 MB）

## 磁盘 IO（fio，direct=True，rounds=2，每轮 10s）

| case | 关键指标 | p99.9 ms | p99.99 ms |
|---|---|---|---|
| seq_read_1m_qd16 | 1342 IOPS / 1341.74 MiB/s | 19.792 | 24.773 |
| seq_write_1m_qd16 | 401 IOPS / 401.46 MiB/s | 2711.618 | 2749.366 |
| rand_read_4k_qd1 | 951 IOPS / 3.72 MiB/s | 1.179 | 4.784 |
| rand_read_4k_qd32x4 | 40165 IOPS / 156.895 MiB/s | 385.278 | 478.527 |
| rand_write_4k_qd1 | 941 IOPS / 3.675 MiB/s | 1.229 | 3.293 |
| rand_write_4k_qd32x4 | 38211 IOPS / 149.26 MiB/s | 160.432 | 3663.2 |
| rand_mix_4k_qd32x4 | 读 48520 / 写 20757 IOPS | 读 32.129 / 写 84.918 | 读 219.152 / 写 220.201 |
| fsync_4k_qd1 | 131 IOPS / 0.51 MiB/s | 1.18 | 1.212 |

## 基准期压力
- cpu_cores_avg=0.527, throttled=51 次
- mem_events_max_delta=151, oom_kill_delta=0
- psi_io_total_delta=0, psi_cpu_total_delta=0

JSON: `/workspace/car-monit-api/docs/flink/evidence/20270101-sandbox-baseline-v2/sandbox_perf_baseline_20270101_142855.json`