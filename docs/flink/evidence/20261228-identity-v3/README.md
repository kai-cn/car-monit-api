# 证据包：67/68 号标识契约 + codec v3 + 版本管理落地（2026-12-28）

对应设计：[`67-车辆轨迹标识分区与版本设计终版-20261228.md`](../../../67-车辆轨迹标识分区与版本设计终版-20261228.md)、
[`68-67号设计独立审核与优化落地-20261228.md`](../../../68-67号设计独立审核与优化落地-20261228.md)。

## 目录

```
scripts/   可复现脚本（SQL / bash / Python）
logs/      各脚本原始输出
results/   结构化结果（命中矩阵 / 质量对照）
```

## 一键复现

```bash
cd /workspace/car-monit-api
export PGPASSWORD='<测试库口令，见 deploy/repro/10_start_services.sh 或环境变量>'
psql "postgresql://postgres@127.0.0.1:5433/traffic" -v ON_ERROR_STOP=1 \
     -f docs/flink/evidence/20261228-identity-v3/scripts/01_clone_identity_schema.sql   # 建 jl_identity
bash docs/flink/evidence/20261228-identity-v3/scripts/02_generate_10k.sh                        # 1 万轨迹 + 8 流水表
export PGPASSWORD='<测试库口令，见 deploy/repro/10_start_services.sh 或环境变量>'
psql "postgresql://postgres@127.0.0.1:5433/traffic" -v ON_ERROR_STOP=1 \
     -f docs/flink/evidence/20261228-identity-v3/scripts/03_verify_identity.sql                 # 标识命中矩阵
python3 docs/flink/evidence/20261228-identity-v3/scripts/04_quality_compare.py                  # 造数质量对照
cd car-monit-flink && mvn -pl flink-trail-job -am test -Dtest=TrailFittingJdbcSinkLiveIT -Dpg.live=true
```

前置：`cmt-pg18` 容器（127.0.0.1:5433，postgres，库 traffic；口令走环境变量 `PGPASSWORD`）；`jl_data01` 已执行
`car-monit-flink/deploy/sql/opt2/05-identity-v3.sql`；JDK21 + 可联网/带缓存的 Maven。

## 结果文件

| 文件 | 说明 |
|---|---|
| `results/03_identity_matrix.txt` | 轨迹点 pointUuid 命中矩阵（逐状态 own/cross/guid/dup + cid 公式 + 版本基线） |
| `results/quality_compare.{json,md}` | 造数质量对照（jl_identity vs jl_data01 legacy 逐列非空率，0 缺陷） |
| `logs/02_generate_10k.log` | 造数原始日志（行数、吞吐） |
| `logs/05_sink_version_live_it.log` | Sink 实库集成测试（v3 写入 / REPLAY / 补点版本 / patch / 锚点） |
| `logs/06_api_backend_*.log` | 三端实机接口实测日志 |
