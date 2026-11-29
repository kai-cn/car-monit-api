# 真实矩阵证据审批登记

本目录保存经过复核的真实隔离矩阵运行清单及其独立审批记录。它不是运行配置，也不保存服务地址、凭据、请求正文或原始业务数据。

## 证据生成

仅由受保护的 behavior-spec-isolated GitHub Environment 工作流在 master 分支运行后生成。工作流上传 behavior-spec-isolated-evidence artifact，内含：

- live-evidence-manifest.json
- matrix-run.json / matrix-report.json
- probes/matrix-summary.json
- probes/<variant>.json

登记器只有在以下条件全部满足时才生成清单：本次矩阵完整结束、至少两个目标、所有有向目标比较均无阻断、全部目标覆盖批准目录中的同一组启用场景、每个响应均有稳定样本、构建版本和环境 ID 完整。任何响应正文预览都会导致拒绝登记。

P24 将环境 ID 与部署 build ref 检查前移到矩阵请求前。隔离 Environment 必须为每个启用目标配置对应的 `BEHAVIOR_SPEC_<VARIANT>_BUILD_REF`，并设置 `BEHAVIOR_SPEC_ENVIRONMENT_ID`；不得使用 `latest`、`unknown` 或 `unspecified`。任一标识缺失时，矩阵会在发送第一条 HTTP 请求前失败。

清单固定为 PENDING_REVIEW，包含所有产物的字节数和 SHA-256、批准目录的 SHA-256、源代码提交、GitHub Actions run ID / attempt、环境 ID 和场景集合。登记器不会创建审批记录，也不会把运行次数当作审批。

## 独立复核

下载 behavior-spec-isolated-evidence artifact 并解压到本地目录，例如 downloaded/。先复核清单和文件字节：

    python behavior-spec/runner/verify_live_evidence.py \
      --manifest downloaded/live-evidence-manifest.json \
      --artifact-root downloaded

应检查目标构建版本、工作流来源、批准场景集合、矩阵对比报告、HTTP 结果及副作用前后证据。出现任何 SHA-256 或大小不匹配时，整份证据包无效，不得审批。

## 审批登记

审核人必须通过受保护默认分支上的 PR 提交两份文件：

- behavior-spec/evidence/accepted/live-matrix-manifest.json：从本次 Actions artifact 原样复制，不得编辑。
- behavior-spec/evidence/accepted/live-matrix-approval.json：针对该清单的独立审批声明。

审批 JSON 格式：

    {
      "schema_version": "1.0.0",
      "approved": true,
      "evidence_sha256": "<manifest.evidence_sha256>",
      "environment_id": "<manifest.environment_id>",
      "reviewer": "<实际 GitHub 登录名>",
      "decision_id": "DEC-LIVE-2026-001",
      "approved_at": "2026-11-29T12:00:00+09:00",
      "review_url": "https://github.com/kai-cn/car-monit-api/pull/<PR号>#pullrequestreview-<ReviewID>"
    }

evidence_sha256 必须逐字等于清单摘要；环境 ID 必须一致；决策 ID、审核人、带时区时间和 GitHub PR review URL 均为必填。不要使用示例中的占位值。

默认分支必须启用分支保护，并要求独立维护者批准 PR；behavior-spec-isolated GitHub Environment 必须配置 Required reviewers。P23 新增 `runner/verify_live_approval_review.py`，CI 会使用只读 `GITHUB_TOKEN` 查询该 PR 和指定 review 的 GitHub API 记录。验证器要求 review ID 与 URL 一致、状态为 `APPROVED`、reviewer 与审批声明一致、审核人不是 PR 作者、PR 目标为仓库默认分支、review 对应当前 PR head commit，且 `approved_at` 与 GitHub `submitted_at` 表示同一时刻。PR 已关闭时必须是 merged 状态；仍开放的 PR 只有在当前 head 已有有效批准时才通过。API 不可用或字段不匹配时一律 fail closed。发布审计还会校验在线验证报告与当前 manifest、approval 的摘要、环境、review URL 和 reviewer 一致。

分支保护与 Environment Required reviewers 仍是必要的独立控制，不能省略。禁止审核人自行批准自己提交的证据。

批准目录当前没有预置证据。缺少任意一份文件时，发布就绪度仍为 NOT_READY。每次替换已接受证据时，必须同步替换对应 manifest 和 approval，并重新审查，不得沿用旧 approval。

完整发布门禁示例：

    python behavior-spec/runner/audit_release_readiness.py \
      --route-inventory artifacts/behavior-spec/java-route-source-inventory.json \
      --service-trace artifacts/behavior-spec/java-service-mapper-trace.json \
      --review-queue artifacts/behavior-spec/oracle-review-queue.json \
      --historical-drafts behavior-spec/catalog/historical-execution-drafts.json \
      --historical-ledger behavior-spec/catalog/historical-review-ledger.json \
      --target-matrix behavior-spec/adapters/target-matrix.json \
      --approved-catalog behavior-spec/catalog/approved-catalog.json \
      --collector-root behavior-spec/fixtures/collectors \
      --live-evidence-manifest behavior-spec/evidence/accepted/live-matrix-manifest.json \
      --live-evidence-approval behavior-spec/evidence/accepted/live-matrix-approval.json \
      --output artifacts/behavior-spec/release-readiness.json \
      --require-ready


## P25 不可变部署身份要求

远端矩阵运行必须同时设置 `BEHAVIOR_SPEC_ENVIRONMENT_ID` 和所有启用目标的 `BEHAVIOR_SPEC_<VARIANT>_BUILD_REF`。即使所有身份变量都未设置，只要以 `--allow-remote` 运行，预检也会失败并阻止 HTTP 请求。

build ref 必须是完整 Git commit SHA（40 或 64 位十六进制）、`sha256:<64位十六进制摘要>`，或镜像 digest 形式 `<镜像路径>@sha256:<64位十六进制摘要>`。普通 tag（例如 `release-2026.11.29`）不是不可变身份，不能用于登记可审计运行证据。不得将任何凭据、token 或 Secret 内容写入环境 ID 或 build ref。


## P26 审批历史分页

在线核验器读取 PR review 历史时使用 GitHub API 的 100 条分页，逐页读取到最后一页，不能仅依据第一页判断某位审核人的最新决定。超过 100 页、分页响应不是数组或 API 请求异常时整份审批验证失败。reviewer 最新一条审核的排序依据为解析后的带时区时间点，避免不同 UTC offset 的时间字符串按字典序排序产生错误。


## P27 审批 PR 必须包含并合并 accepted 证据

approval.review_url 所指向的 PR 必须是实际提交 accepted manifest 与 approval 的 PR，而不是任意一个已批准 PR。CI 会确认该 PR 已合并到仓库默认分支、changed-files 同时包含以下两项，并通过 GitHub Contents API 读取该 PR 当前 head commit 的内容，与本次审计加载的 JSON 对象逐项比较：

- `behavior-spec/evidence/accepted/live-matrix-manifest.json`
- `behavior-spec/evidence/accepted/live-matrix-approval.json`

PR changed-files 列表使用 100 条分页；缺文件、分页/API 错误、PR 未合并、head 文件缺失或内容不一致均拒绝。审批 review 仍必须是该 PR 当前 head 上最新的 APPROVED review，且 reviewer 不能是 PR 作者。不要用其他 PR 的 review URL 代替证据文件所在 PR 的审核记录。


## P28 审批人必须是仓库关联成员

GitHub review 的 `author_association` 必须为 `OWNER`、`MEMBER` 或 `COLLABORATOR`。普通外部贡献者或无关联账号的 APPROVED review 不能通过证据审批验证。association 缺失也会拒绝；验证报告保留该字段以供审计。此校验只使用 review API 已返回的信息，不增加 GitHub Actions token 权限。


## P30 目标服务身份端点契约

每个远端目标必须在业务场景执行前提供只读端点：

    GET /.well-known/behavior-spec/identity

响应为 `application/json`，大小最多 4096 字节，且字段必须严格等于：

    {
      "schema_version": "1.0.0",
      "environment_id": "behavior-spec-isolated",
      "variant": "java",
      "build_ref": "<full Git commit SHA or SHA-256 digest>"
    }

不得返回额外字段。环境 ID、变体名、build ref 必须与 GitHub Environment 和该目标的受保护 build-ref 变量完全一致。身份核验不携带 Authorization，不跟随重定向，不保存响应正文；仅保存规范化身份对象的 SHA-256。所有目标身份必须全部通过后，才允许发出第一条业务请求或采集业务副作用。

目标探针 artifact 必须包含已验证的 `deployment_identity` 对象；证据登记器会重新核对状态、环境、变体、build ref 和摘要，并把摘要纳入 accepted manifest。缺少身份端点或版本不匹配时不得登记矩阵证据。离线测试的模拟身份响应不代表真实服务已实现此契约。
