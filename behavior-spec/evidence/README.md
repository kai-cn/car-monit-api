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

P25 进一步要求每个启用目标实现只读部署身份端点：

    GET /.well-known/behavior-spec-build
    Content-Type: application/json

    {
      "schema_version": "1.0.0",
      "variant": "java",
      "build_ref": "<不可变提交 SHA 或镜像 digest>",
      "environment_id": "<隔离环境 ID>"
    }

响应必须恰好包含上述四个字段，HTTP 状态为 200，必须设置 `Cache-Control: no-store`，不允许重定向，响应体最大 8192 字节。客户端发送 `Cache-Control: no-cache, no-store` 和 `Pragma: no-cache`，并拒绝可缓存响应。返回的 variant、build_ref 和 environment_id 必须与本次矩阵配置完全一致。该端点不得返回 token、连接串、主机名或其他部署机密。矩阵在运行任何业务场景前逐目标核验该端点；任一目标版本不匹配，整次矩阵不发送业务请求。产物仅保存身份字段和规范化 SHA-256，不保存端点原始响应正文。

build ref 的合法格式进一步收紧为完整 40/64 位小写 Git commit SHA 或 `sha256:<64 位小写十六进制>` 镜像 digest；普通 release tag、分支名和 `latest` 均不视为不可变部署身份。

在部署双方实现此端点前，不应启用对应目标，也不能把 Environment Variables 中声明的 build ref 误当作服务端实际部署版本的证明。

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

默认分支必须启用分支保护，并要求独立维护者批准 PR；behavior-spec-isolated GitHub Environment 必须配置 Required reviewers。只读 GITHUB_TOKEN 验证器会分页查询 GitHub Review 历史，要求 review ID/URL 一致、状态为 APPROVED、审核人与声明一致且具有 OWNER/MEMBER/COLLABORATOR 仓库关联、审核人不是 PR 作者、该审核人最新一次提交的 review 仍为 APPROVED、PR 必须合并到默认分支，Review 必须针对当前 PR head commit，且 approved_at 必须与 GitHub submitted_at 精确一致。验证器还会读取 PR 文件列表及其 head 中的 manifest/approval 内容，确认与已接收证据逐字节语义一致。P25/P26 起还会校验 manifest 引用的 Actions run attempt：必须成功完成、来自 master 上手动触发的 behavior-spec-isolated.yml，run head SHA 与 manifest source revision 一致，repository 与 head_repository 均为本仓库。在线 API、Review、PR 内容或 workflow run 任何一项不可用或不匹配时一律 fail closed；该校验不替代默认分支保护和隔离 Environment Required reviewers。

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


P32 要求远端隔离目标额外配置非 Secret GitHub Environment Variable `BEHAVIOR_SPEC_ALLOWED_HOSTS`，值为逗号分隔的精确 DNS 主机名列表，不允许通配符。所有非 loopback 的目标 URL 主机必须与列表中的一项完全匹配；缺少列表、目标主机不匹配或列表格式非法时，在发送构建身份探测请求和业务请求前整体失败。loopback 地址默认也会被拒绝；只有本地集成测试显式设置 `BEHAVIOR_SPEC_ALLOW_LOOPBACK=true` 才能使用。隔离 GitHub workflow 不设置该变量。该规则用于避免误将生产域名或未授权服务地址填入隔离矩阵。


P33 规定所有非 loopback 远端目标必须使用 HTTPS，即使 target 已显式设置 `allow_remote=true` 且工作流传入 `--allow-remote` 也不能例外。HTTP 仅允许本地 loopback 测试地址。目标 URL 仍不得包含用户名、密码、query 或 fragment。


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
