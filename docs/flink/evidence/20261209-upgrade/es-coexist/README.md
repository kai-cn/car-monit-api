# ES 与全栈共存压测（2026-12-09）

对应文档：`docs/flink/23-组件升级与造数性能影响.md` §9.3。

§6.6 只做了 ES 的**组件级** bulk 对比（单跑 ES，Flink 停着），并注了一句「8 GiB 下无法共存」。
本目录补的是**真共存**：PG19 + Kafka + Redis + Flink(JM/TM) + ES 同时在 8 GiB 里，
一边跑主链路造数基准，一边给 ES 灌 bulk 流量。

## 结论

| 场景 | ES 堆 | 主链路中位（3 轮） | ES bulk | 结果 |
|---|---|---:|---:|---|
| 无 ES（基线，同日同 jar） | — | **5,942 ev/s** | — | — |
| ES 1G 堆 + 全栈 | 1G | 2,882（仅 1 轮有效） | — | **ES 被 OOM kill** |
| ES 512m 常驻、无外部负载 | 512m | **5,573 ev/s**（−6.2%） | — | 稳定，差值在 8.6% 噪声内 |
| ES 512m + 持续 5.7k docs/s | 512m | **4,644 ev/s**（−21.8%） | 5,761 docs/s | 稳定，整机内存 99.9% |

1. **8 GiB 下 ES 可以共存，但堆必须 ≤512m**。1G 堆会在基准第一轮期间被 cgroup OOM kill
   （`memory.current` 打到 8.588/8.590 GB，`memory.events oom_kill=1`）。
2. **共存代价是可量化的**：ES 只是常驻不写 → 主链路 −6.2%（噪声内）；ES 持续写入 5.7k docs/s →
   主链路 −21.8%（5,942 → 4,644）。代价来自 CPU 抢占与 page cache 被挤，不是 Kafka/Redis。
3. **ES 侧吞吐不受共存影响**：持续灌 115.5 万条，5,761 docs/s、0 错误，与单跑的 6,575 docs/s 同档。

## 场景与产物

| 目录 | 说明 |
|---|---|
| `es1g-oom/` | ES 1G 堆那轮：rep1 2,882 ev/s，之后 ES 被杀，rep2/3 实际无 ES（3,977 / 4,894），**不能当共存数据用** |
| `es512m-idle/` | ES 512m 常驻但不加压：5,971 / 5,573 / 5,546 |
| `es512m-load/` | ES 512m + `es-sustained-load.py` 持续灌：4,644 / 4,917 / 3,198 |
| `load2.csv` | 30,000 条一次性 bulk（11,412 docs/s，0 错误） |
| `load3.csv` | 200s 持续 bulk：1,155,500 条 / 200.6s = 5,761 docs/s，0 错误 |
| `oom-and-memory.txt` | OOM 的直接观测与 cgroup 计数 |

## 复现

```bash
# 1) 给其它组件腾内存：SQL Gateway 与 MySQL 在共存测试期间停掉（不参与主链路）
docker stop cmt-sqlgw cmt-mysql

# 2) ES：堆 512m、容器上限 1.1G
docker run -d --name cmt-es --network cmt-bench --memory 1100m \
  -e discovery.type=single-node -e xpack.security.enabled=false \
  -e ES_JAVA_OPTS="-Xms512m -Xmx512m" -p 127.0.0.1:9200:9200 \
  docker.1ms.run/library/elasticsearch:9.5.7

# 3) 主链路基准 + 持续 bulk 同时跑
./scripts/upgrade-bench.sh --label coexist3 --redis true --reps 3 --out /tmp/coexist
python3 scripts/es-sustained-load.py --docs-file es-docs.jsonl --seconds 200 --out /tmp/load3.csv
```

## 一个坑

`es-bench.py` 与 `es-sustained-load.py` 都用宿主机 `127.0.0.1:9200`；
ES 被 OOM kill 后脚本只会「重试 180s 然后报未就绪」，不会提示「容器已死」。
排查顺序应是 `docker ps -a` → `docker inspect .State.OOMKilled` → `memory.events`。
