# CI/CD 说明

- 版本：1.0
- 日期：2026-12-02

---

## 1. 流水线

| 文件 | 触发 | 作用 |
|---|---|---|
| `.github/workflows/flink-ci.yml` | push/PR 命中 `car-monit-flink/**`；手动 | 构建 + 单测 + 端到端联调 + 证据归档 |
| `.github/workflows/flink-release.yml` | tag `flink-v*`；手动 | 产出作业/模拟器/工具 jar，可选上传 Release |

### 1.1 flink-ci

```text
build (JDK8, mvn clean verify)
  └── e2e (JDK8, package → java -jar tools e2e --duration=30)
        ├── 上传 verify-report.txt/json
        ├── 上传 trail-map-preview.html
        └── 门禁：grep '"passed":true'
```

- 使用内嵌 Kafka 与内嵌 PostgreSQL，不依赖外部中间件，runner 无需 Docker；
- `e2e` 失败会因 `set -e` + 非零退出码阻断合并；
- 证据保留 14 天，便于追溯。

### 1.2 flink-release

- 版本 tag 形如 `flink-v1.0.0`；
- 产物：`flink-trail-job`、`flink-trail-simulator`、`flink-trail-tools` 三个可执行 jar + `deploy/`；
- 不推送镜像，避免仓库凭据外泄；镜像由部署流水线另行构建。

---

## 2. 门禁口径

| 门禁 | 判定 |
|---|---|
| 编译 | `mvn clean verify` 通过 |
| 单测 | 车牌规范化、轨迹点编解码、时间解析、切分策略、信封解析全部通过 |
| 端到端 | `verify-report.json.passed == true` |
| 契约 | 轨迹点字段齐全、时间单调、坐标完整、速度可达、cid 唯一 |

端到端校验不是"有数据即通过"，具体口径见 `03-端到端验证报告.md` 第 3 节。

---

## 3. 本地等价命令

```bash
# 等价于 CI build
mvn -f car-monit-flink/pom.xml -B -ntp clean verify

# 等价于 CI e2e
cd car-monit-flink
java -Dfile.encoding=UTF-8 -Xmx2g -jar flink-trail-tools/target/flink-trail-tools-1.0.0.jar \
  e2e --duration=30 --rate=4 --out=target/e2e
grep -q '"passed":true' target/e2e/verify-report.json
```

---

## 4. 与主仓库流水线的关系

主仓库已有 Java/Go/Python/Rust/C++ 多语言流水线。本模块独立构建，原因：

1. Flink 依赖与 Spring Boot BOM 存在 Jackson/Log4j 版本冲突；
2. 轨迹作业不需要打进 API 的 fat jar；
3. 端到端测试需要内嵌 Kafka/PG，与 API 的单测环境隔离。

因此 `flink-ci.yml` 只监听 `car-monit-flink/**`，不影响既有语言流水线。

---

## 5. 后续可增强

- 增加 `flink-trail-job` 的 savepoint 升级演练 job（需要 Flink 集群）；
- 增加 GaussDB 真实环境 e2e（self-hosted runner）；
- 增加接口压测基线对比（Java loadtest 输出 JSON，历史趋势入库）。
