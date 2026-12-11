# 凭据扫描与轮换（T-06）

> 状态：门禁已进 CI（`.github/workflows/secret-scan.yml`）；**凭据轮换尚未执行**，见 §4。
> 归属：A-验收。写域：`.github/workflows/secret-scan.yml`、`docs/security/**`。

## 1. 为什么需要它

这个仓库是公开的。代码里出现过的任何 token、口令、私钥，**从 push 那一刻起就应视为已泄露**——
删掉那次提交不算修复，因为 fork、缓存、CI 日志、GitHub 的事件流都可能留了副本。

所以门禁的目标不是"让仓库看起来干净"，而是三件事：

1. **不让新的凭据进来**（阻断合并）；
2. **对已存在的形态保持可见**（基线只放已 review 的测试夹具，不放"整类规则"）；
3. **证明门禁本身会红**（CI 里每次随机生成一个假 key，扫描器必须拦住）。

## 2. 规则分级

| 级别 | 含义 | 处置 |
|---|---|---|
| `error` | 真凭据形态：AWS key、GitHub token、私钥块、JWT、连接串内嵌口令、高熵赋值 | 阻断，必须移除或进基线（需 review） |
| `warn` | 弱默认口令（`password: "postgres"`）、占位符残留 | 不阻断，但上线前必须替换；`--strict` 时阻断 |

**结构化规则不做占位符过滤**：`AKIA…EXAMPLE` 这种官方示例也会被报出来，靠基线豁免，
而不是靠"含 EXAMPLE 就放过"——后者会让真 key 只要放在 `example.yml` 里就溜过去。

## 3. 本地怎么用

```bash
# 扫全仓（干净仓库 exit 0）
python3 docs/security/secret_scan.py .

# 只看阻断项，机器可读
python3 docs/security/secret_scan.py . --json

# 证明扫描器没退化（13 个正负样本）
python3 docs/security/secret_scan.py --selftest

# 严格模式：弱默认口令也阻断（上线前用）
python3 docs/security/secret_scan.py . --strict

# 新增基线（必须逐条 review，禁止批量刷新）
python3 docs/security/secret_scan.py . --update-baseline
```

基线文件：`docs/security/secret-scan-baseline.json`。指纹 = `sha256(路径|规则|值)[:16]`，
**路径或值一变就重新报**——文件挪位置、口令换成真的，都不会被旧基线盖住。

当前基线 14 条（唯一指纹），全部是测试夹具或 CI 临时口令：

| 位置 | 为什么可以豁免 |
|---|---|
| `.github/workflows/unified-platform-spec.yml` | openGauss/PG 容器的临时口令，容器随 job 销毁 |
| `docs/unified-platform/reviews/v1.4-dialect/03-实跑验证报告.md` | 实跑证据里的本地 DSN，已冻结不可改 |
| `behavior-spec/tests/*`、`car-monit-api-go/**/config_test.go` | 脱敏/覆盖逻辑的测试字符串 |
| `*/SuspiciousSync*Test.java` | HMAC 单元测试的固定密钥 |
| `docs/security/tests/test_secret_scan.py` | 扫描器自身的正样本（假 key/假 token，用于证明门禁会红） |

## 4. 发现真凭据时怎么处置

1. **先轮换，再清理**。顺序反了等于给攻击者留时间窗。
2. 轮换清单（按当前仓库实际使用）：
   - `LAKEHOUSE_PLATE_HMAC_KEYS` / `LAKEHOUSE_API_TOKEN`（湖仓服务）
   - `X-Internal-Token`（内部端点共享令牌）
   - 可疑同步 HMAC 密钥（见 [suspicious-sync-hmac.md](./suspicious-sync-hmac.md)）
   - 数据库、Redis、MinIO 的部署口令
3. 轮换后**不要**把旧值写进任何文档或 ADR；只记录"何时轮换、影响哪些服务"。
4. 清理历史：`git filter-repo` 会改写全部提交哈希，必须单独评审并通知所有协作者重新克隆；
   在此之前，把该凭据视为永久泄露。
5. 在本文件追加一行处置记录（日期 / 凭据类型 / 影响面 / 是否完成轮换）。

## 5. 局限（不要把它当万能）

- **只扫工作树，不扫历史**。历史提交里的凭据要靠 `git log -S` 或 GitHub Secret Scanning 告警。
- 不解析二进制、归档、Parquet；这些格式里的凭据不在覆盖范围。
- 通用高熵规则必然有误报；误报进基线，但**基线条目每季度复核一次**，避免变成"永久静音"。
- 不替代 GitHub 原生 Secret Scanning / Push Protection；三者应同时开启。

## 6. 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-12 | 首版：扫描器 + CI 门禁 + 14 条基线 + 自证步骤 |
