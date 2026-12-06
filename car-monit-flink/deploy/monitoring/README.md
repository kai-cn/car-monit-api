# CDC 监控接入

`CdcCaptureMain` 启动时加 `--metrics-port=9100` 即暴露 Prometheus 文本端点：

```bash
java -jar flink-trail-cdc-1.0.0.jar --mode=cdc ... --metrics-port=9100
curl -s http://127.0.0.1:9100/metrics | grep cdc_
```

本目录提供最小接入：

| 文件 | 内容 |
|---|---|
| `prometheus.yml` | 抓取 `cdc:9100`（compose 服务名；裸机改 `127.0.0.1:9100`） |
| `cdc-alerts.yml` | 6 条规则：槽失效、积压、WAL 保留、p99、DLQ、无事件 |

```bash
prometheus --config.file=deploy/monitoring/prometheus.yml
# 或挂到已有 Prometheus：把 scrape_configs 与 rule_files 合并进主配置
```

指标口径（与 Spec §11 一致）：

| 指标 | 含义 | 告警阈值 |
|---|---|---|
| `cdc_slot_wal_status` | 1=reserved / 0.5=extended / 0.2=unreserved / 0=lost / -1=missing | `<= 0` 立即告警 |
| `cdc_slot_unconfirmed_bytes` | 真实消费积压（当前 LSN − confirmed_flush_lsn） | >512 MB / 10 min |
| `cdc_slot_retained_bytes` | 槽保留 WAL（当前 LSN − restart_lsn） | >12 GB / 10 min（上限 16 GB） |
| `cdc_event_lag_ms_p99` | 事件时延 p99（1024 样本滑窗） | >10 s / 5 min |
| `cdc_dlq_total` | 死信累计 | 5 min 增量 >0 |
| `cdc_published_total` | 已发布事件累计 | 槽占用但 10 min 无增长 |

> 未做：Alertmanager 路由与值班表（属部署环境配置）；Grafana 面板可按上表直接搭。
