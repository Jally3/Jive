# 「猜你喜欢」DeepSeek API 迁移改动需求方案

> 版本：V1.1（方案 B 已选定）
> 日期：2026-11-05
> 状态：用户已选定方案 B，待实施；未执行生产变更或真实模型调用。
> 范围：Jive Flutter 客户端联调 + Jive-Backend 推荐服务适配与部署。
> 本文是现行推荐需求的供应商迁移增量，不替代推荐业务契约；字段、枚举和错误码以后端 `docs/openapi.yaml` 为准。

## 1. 目标与背景

将首页「猜你喜欢」的服务端模型供应商从火山方舟切换为 DeepSeek，在保留匿名主体、流式展示、Cursor 分页、候选校验和客户端 VOD 匹配能力的前提下，完成可验证、可回滚的生产切换。

用户仍通过原入口获取符合观看偏好的候选，并在当前片源中匹配可播版本；运维人员可以通过服务端配置选择供应商、约束预算并回滚。此次迁移由供应商替换需求驱动，尚无数据证明切换必然提高推荐质量、降低成本或缩短延迟，这些结果必须通过对照验证。

### 1.1 已核实的本地实现

- Flutter 默认使用 `BackendRecommendationClient`，Base URL 为 `https://hey-rickytse.com`，请求超时为 28 秒。
- 客户端已接入 NDJSON 推荐流、候选增量匹配、`done` 提交和失败回滚。
- `lib/data/recommendation/ark_recommendation_client.dart` 仅为历史调试代码，不是生产默认入口。
- 同级 `Jive-Backend` 是 Node.js/TypeScript 服务，通过 `ArkRecommendationClient` 调用 OpenAI 格式的 `/chat/completions`，已有 JSON 和 SSE 两条调用路径。
- 后端具有输入裁剪、稳定去重、内存 Session/缓存、Cursor 幂等、并发限流和持久化每日预算账本。
- 后端部署模板使用 systemd `jive-catalog`，环境文件 `/etc/jive-catalog/env`；推荐代理模板已关闭 Nginx buffering。

检查基线：Jive HEAD `9b23ec6`，Jive-Backend HEAD `427f67d`。两个工作区均存在其他未提交改动；这些哈希只标识本地 HEAD，不能代表完整工作区或线上版本。实施时应重新记录交付 commit 与差异范围。

🔵 **待核验**：生产实际版本、已安装的 Nginx/systemd 配置、DeepSeek 账号权限与余额、服务器出网连通性、现有性能和成本基线。

### 1.2 目标与范围边界

必须实现：服务端供应商切换、DeepSeek 请求与响应适配、预算配置切换、测试、真机联调、部署与回滚。

本次不增加：推荐 UI、客户端模型 Key、账号体系、跨设备画像、向量召回、联网搜索、TMDB 推荐补位、自动跨供应商重试、精确分时账单系统。

原有 LLM 唯一候选来源与客户端 VOD 最终验证原则继续生效。无偏好的 `cold_start` 继续按既有协议返回，不调用模型；不能为了验证 DeepSeek 而改变此行为。

## 2. 已选方案 B 与实施架构

| 方案 | 主要改动 | 取舍 |
| --- | --- | --- |
| A：只替换 `ARK_*` 值（未采用） | Key、Base URL、模型与价格指向 DeepSeek | 缺少显式思考模式和流式兼容，且配置名称容易误导，不作为本次生产交付方案 |
| B：增加轻量供应商适配（已选定） | 共用调用接口，按配置生成请求，保留方舟适配 | 改动集中，支持两条协议路径测试及配置回滚 |

**已确认决策：2026-11-05，用户明确采用方案 B。** 后续按轻量供应商适配实施，无需再次选择方案。模型、预算和发布阈值仍按本文建议与待核验项处理；方案选择不代表已完成真实 API 验证或生产切换。

方案 B 的交付边界：

1. 提取中性 LLM 调用接口与可复用的有界 HTTP/SSE 处理，分别保留方舟和 DeepSeek 请求适配。
2. 使用 `RECOMMENDATION_PROVIDER` 在启动时选择供应商；旧环境默认 `ark`，生产迁移显式设置 `deepseek`。
3. 同时完成流式兼容、完成状态校验、预算结算和缓存隔离，不能把交付缩减为仅替换 Key、URL 和模型名。
4. 保留现有客户端 API/NDJSON 契约与 VOD 匹配流程；客户端默认仅做兼容验证，发现缺陷后再明确修复范围。
5. 保留原方舟配置和适配用于回滚；本期不建设通用多模型平台、动态路由或自动跨供应商重试。

```text
Jive App
  → 原有推荐 HTTP / NDJSON 接口
  → 主体验证、限流、预算、Session、Cursor
  → 统一 LLM 调用接口
      ├─ DeepSeek 适配（计划上线目标）
      └─ 方舟适配（兼容原配置、供回滚）
  → 校验、稳定去重、NDJSON start/item/done
  → App 在当前 VOD 源匹配后展示可播影片
```

进程启动时确定供应商；本期切换通过配置与重启完成，不实现请求期间动态切换或自动故障转移。

## 3. 功能与兼容需求

### R1：配置与依赖组装（P0）

1. 新增 `RECOMMENDATION_PROVIDER=ark|deepseek`；缺省为 `ark`，保证已有 env 可继续运行。生产迁移时显式配置为 `deepseek`。
2. 推荐关闭时不要求配置模型密钥；开启时只校验选中供应商的必填项，未知供应商应明确报配置错误。
3. 保留原 `ARK_*` 配置契约；新增 DeepSeek 专属配置，经解析后转换为业务层统一配置对象。
4. 提取 `RecommendationLlmClient` 等中性接口，至少保留 `complete`、`stream`、取消信号、request-id 与 usage；推荐服务不依赖供应商专属类。
5. 默认通过现有 `fetch` 完成调用，不因兼容接口额外引入 SDK。
6. 日志、诊断能识别 provider/model；配置校验错误不得包含 Key 原值。

### R2：DeepSeek 请求（P0）

🔶 **建议默认值**：`deepseek-flash`、非思考模式。模型可由环境配置替换，上线前重新核验官方可用名称。

请求要求：

```json
{
  "model": "deepseek-flash",
  "messages": [
    {"role": "system", "content": "包含 JSON 输出约束和完整样例的提示词"},
    {"role": "user", "content": "裁剪后的偏好与排除项 JSON"}
  ],
  "thinking": {"type": "disabled"},
  "temperature": 0.4,
  "max_tokens": 4096,
  "response_format": {"type": "json_object"},
  "stream": true,
  "stream_options": {"include_usage": true}
}
```

- 地址为 `https://api.deepseek.com/chat/completions`，使用 Bearer Key。非流式请求使用同等业务参数，移除流式专属配置。
- 必须显式关闭思考模式；不能依赖供应商默认值。该参数仅由 DeepSeek 适配发送，避免改变方舟调用。
- Prompt 保持现有九项候选字段和枚举，增加完整 JSON 样例，包括年份字符串、aliases 数组、季数可空值和 confidence 数字。
- 不提交源视频播放地址、设备标识或额外原始历史；用户输入继续视为不可信数据。

DeepSeek 官方当前支持 Chat Completions、JSON Output，并默认开启思考模式。依据：[首次调用](https://api-docs.deepseek.com/zh-cn/)、[思考模式](https://api-docs.deepseek.com/zh-cn/guides/thinking_mode/)、[JSON Output](https://api-docs.deepseek.com/zh-cn/guides/json_mode/)。

### R3：响应、流式解析与页事务（P0）

1. 同时支持非流式正文与 SSE；SSE 必须兼容任意字节切分、UTF-8 跨块、CRLF、空行及合法保活帧。
2. `delta.content` 缺失、为 `null` 或空字符串时不视为协议错误；非字符串、非空值的非法正文应拒绝。
3. 忽略 `reasoning_content`，不得将其当作候选 JSON、返回给 App 或写入日志。
4. 接收尾部有 choice 的 usage 块，也兼容现有 usage-only 块；不能把 `choices: []` 作为 usage 的必要条件。
5. 读取并验证 `finish_reason`：本业务正常完成要求 `stop`；`length`、内容过滤或非预期工具调用均视为失败。DeepSeek SSE 还必须收到 `[DONE]`。流中途断开不能提交页面。
6. 空白正文、非法 JSON、缺失 items 或无有效候选应返回既有结构化错误，不能作为成功缓存。逐项非法候选仍按现有规则过滤。
7. 保留当前 `start → item → done` 对外协议；只有完整解析、校验通过才提交 Session/Cursor 和候选缓存。此前发送的临时候选在失败时由客户端回滚。
8. 用户取消、超时、上游失败均释放连接、计时器和并发槽位；保留响应字节上限与外部 AbortSignal。

当前 `ark-client.ts` 会拒绝 `content: null`，且未检查 `finish_reason`，因此本次不能仅修改配置上线。DeepSeek JSON 模式可能返回仅空格正文；官方协议还定义了含 usage 的末尾流块。依据：[Chat Completions](https://api-docs.deepseek.com/api/create-chat-completion/)。

### R4：异常与重试（P0）

- 沿用公开错误码和 NDJSON 错误规则，不新增客户端必填字段。
- 上游 429 继续触发现有有界冷却；尊重有效的 Retry-After。
- 401/403、余额不足、配置错误、5xx、网络失败、超时分别留下脱敏内部原因；对外使用现有兼容错误结构。
- 本期不自动重试模型请求。失败请求可能已计费，不能因空白 JSON 或断流无预算地重复调用；后续如增加重试，必须逐次预留预算并限制次数。
- 推荐失败仍只允许既有同偏好 LLM 缓存降级，不插入榜单或规则候选。

### R5：预算、缓存与日志（P0）

- 按选中供应商读取人民币输入/输出单价；缺失、非正数或非有限价格应阻止推荐启用。
- 保留调用前原子持久化预算预留；usage 有效时结算，缺失、非法或中断时保留预留，不能按零消耗结算。
- usage 的输入/输出 Token 必须为非负有限整数。即便模型内容无效，已收到且可信的 usage 也应按一次预留最多结算一次。
- 本期沿用预算账本 Schema，按保守单价估算，不建设缓存命中/分时精确计费。账本中已有人民币累计支出不得因切换价格被重新计算。
- 缓存身份包含 provider、model、thinking、Prompt 版本及影响输出的参数；旧供应商缓存不得冒充新模型结果。
- 日志记录 provider/model、耗时、候选有效数、usage、缓存与错误类别。保留已有监控字段兼容，新增中性 upstream request-id 字段时同步消费方。
- 禁止记录 Key、完整主体、Cursor、偏好、Prompt、原始响应与思维链。供应商 request-id 缺失时使用本服务 request-id 关联，不把缺失当作失败。

### R6：客户端兼容（P0）

- 推荐入口、文案、候选字段、分页规则和 VOD 严格匹配逻辑维持原契约。
- 客户端继续只连接 Jive 后端，不新增 DeepSeek SDK 或 Key 配置；域名和协议不变且联调通过时无需客户端发版。
- 已安装客户端可能展示之前写入的有效缓存，直到既有过期/刷新机制更新；本期接受此过渡，不要求立即清除所有设备缓存。
- 验证重启后旧 Cursor 的 410 恢复、流失败回滚、刷新、Tab 切换与切源重匹配。
- 若联调发现客户端缺陷，单独列出修复与发版影响，不能预先宣称无需任何客户端改动。

## 4. 配置清单与部署约束

以下为计划新增配置，当前代码尚未实现：

| 配置 | 建议值/要求 |
| --- | --- |
| `RECOMMENDATION_PROVIDER` | 兼容默认 `ark`；迁移生产显式设置 `deepseek` |
| `DEEPSEEK_API_KEY` | 服务端 Secret，开启 DeepSeek 时必填 |
| `DEEPSEEK_BASE_URL` | `https://api.deepseek.com`；校验 HTTPS 与合法地址 |
| `DEEPSEEK_MODEL` | `deepseek-flash` |
| `DEEPSEEK_THINKING` | `disabled`；本期拒绝其他值，防止无预算评估地启用思考 |
| `DEEPSEEK_REQUEST_TIMEOUT_MS` | `18000`，端到端耗时需实测 |
| `DEEPSEEK_MAX_OUTPUT_TOKENS` | `4096` |
| `DEEPSEEK_MAX_RESPONSE_BYTES` | `262144` |
| `DEEPSEEK_TEMPERATURE` | `0.4` |
| `DEEPSEEK_INPUT_YUAN_PER_MILLION_TOKENS` | 必填正数，采用发布时核实的保守单价 |
| `DEEPSEEK_OUTPUT_YUAN_PER_MILLION_TOKENS` | 必填正数，采用发布时核实的保守单价 |

继续使用现有 `RECOMMENDATION_ENABLED`、预算限额、并发/队列、TTL、签名/指纹密钥与预算文件路径。Prompt 修改需递增 `RECOMMENDATION_PROMPT_VERSION`，例如 `v2-deepseek-migration`；它代表本次提示词版本，不承担供应商识别职责。

截至 2026-11-05 核对，Flash 高峰未缓存输入价为 2 元/百万 Token，输出为 8 元/百万 Token。建议先用这两个数做保守预算；上线当天必须重新核价。估算值不得标成实际账单。依据：[官方价格](https://api-docs.deepseek.com/zh-cn/quick_start/pricing/)。

保留客户端 28 秒、Nginx 30 秒的现有时间预算；模型调用先保持 18 秒。不得单独把上游超时调到 30 秒而忽略排队、解析和客户端截止时间。🔵 **待核验**：现有队列等待是否留出充分余量，以及生产代理是否与模板一致。

## 5. 文件级改动与责任

负责人以角色标注，具体人员由实施时填写。

| 仓库/文件 | 改动要求 | 责任 |
| --- | --- | --- |
| Backend `src/config.ts` | provider 分支、DeepSeek 配置校验、中性内部配置 | 后端 |
| Backend `src/recommendation/llm-client.ts`（拟新增） | 共用接口/类型，避免服务层依赖方舟类 | 后端 |
| Backend `src/recommendation/deepseek-client.ts`（拟新增） | DeepSeek 参数与调用适配 | 后端 |
| Backend `src/recommendation/ark-client.ts` | 保留方舟调用；按需要提取共用有界 HTTP/SSE 解析 | 后端 |
| Backend `src/recommendation/service.ts` | 中性依赖、缓存身份、usage 结算与页事务核验 | 后端 |
| Backend `src/recommendation/prompt.ts` | JSON 样例、字段/空值约束、Prompt 版本更新 | 后端 |
| Backend `src/recommendation/budget-store.ts` | 按需要补 usage 验证/幂等结算，保留账本兼容 | 后端 |
| Backend `apps/catalog/src/main.ts` | 按 provider 组装调用、价格和参数指纹 | 后端 |
| Backend `test/config.spec.ts`、`test/recommendation.spec.ts`、新适配测试 | 配置、请求、SSE、异常、预算和协议回归 | 后端/测试 |
| Backend `.env.example`、README、PROJECT_MAP、部署手册 | 同步配置、文件地图、诊断与回滚流程 | 后端/运维 |
| Backend `docs/openapi.yaml`、`docs/RECOMMENDATION_API.md` | 核验外部契约不变；供应商文字如已过时则更新 | 后端 |
| Backend `package.json` | 确定发布版本并记录制品 | 后端 |
| Jive `doc/recommendation/` 与 `doc/README.md` | 增量需求入口；实施完成后更新现行配置描述 | 客户端 |
| Jive 推荐客户端/控制器与现有测试 | 默认不改代码，执行现有兼容验证 | 客户端/测试 |

新增/移动源码时同步相应仓库文件地图。无需为本次文档新增修改 Jive 的 Dart 文件地图。

## 6. 验收标准

### 6.1 自动化验收（全部为 P0）

| 编号 | 场景 | 通过条件 |
| --- | --- | --- |
| AC01 | 原方舟配置、推荐关闭、DeepSeek 配置 | 旧配置兼容；仅校验被选中的供应商；错误无密钥泄露 |
| AC02 | DeepSeek JSON 与 SSE 请求 | 地址、认证、模型、关闭思考、JSON 格式及两路径参数正确 |
| AC03 | 分片与尾块 | UTF-8/CRLF/任意分片通过；null 正文、usage-only、有 choice 的 usage 尾块可解析 |
| AC04 | 完成判定 | 仅合法完整输出成功；截断、缺 `[DONE]`、仅空格、非法 JSON 均失败且不提交 |
| AC05 | 流中失败/取消 | 不写候选缓存或新 Cursor，释放资源，客户端回滚临时候选 |
| AC06 | 候选与分页 | 逐条校验、顺序稳定、跨页去重；20 个同 Cursor 并发请求只生成一次 |
| AC07 | usage 与预算 | 结算一次；缺失/负数/NaN/无穷大等不释放预留；重启和回滚不重置当日额度 |
| AC08 | 上游异常 | 429 冷却、401/403、余额不足、5xx、超时、过大响应均映射既有错误协议 |
| AC09 | 缓存与安全 | provider/model/参数切换隔离缓存；日志无 Secret、偏好和响应原文 |
| AC10 | 对外业务兼容 | 匿名主体、cold_start、events、JSON/NDJSON 契约与旧客户端兼容 |

后端交付必须通过 `pnpm release` 内的 lint、format、typecheck、test、build 和打包检查。测试须包含方舟适配回归，不能只验证 DeepSeek happy path。

客户端联调前执行推荐相关测试与 `fvm flutter analyze`；若有客户端代码变更，按仓库规范格式化，并执行完整 `fvm flutter test`。本需求文档本身不需要运行 Flutter 测试。

### 6.2 真实服务与设备验收

- 使用独立测试实例、预算文件与测试主体，确认出网、Key/模型权限和真实 SSE 格式；测试与生产不共用可写预算文件。
- 使用固定、最小化偏好样本对照方舟与 DeepSeek；同时覆盖有偏好首屏、续页和无偏好冷启动。无偏好响应不能用来证明模型调用成功。
- Android/iOS 各验证推荐增量展示、播放入口、刷新、切 Tab、切 VOD 源、断网回滚和重启后 410 恢复。
- 对照样本保持相同 VOD 源、相近时间窗、页大小与排除规则，记录候选数、有效率、可播匹配率和失败原因。

🔶 **建议发布门槛**：每个供应商至少 30 次固定样本有效偏好请求；协议兼容项全部通过；DeepSeek 完整成功率至少 95%，且不比对照降低超过 5 个百分点；有效候选比例和可播匹配率均不比对照降低超过 5 个百分点；候选耗时 P95 不比对照增加超过 20%，且完整请求在客户端 28 秒截止前完成。对照为零、样本不足或基线本身不合格时应先补样本/排查，不能据此直接宣称通过。

这些门槛用于首轮发布判断，不是现有生产 SLA；样本量不足以推导长期稳定性。🔵 **待确认**：业务期望、每日预算和观察窗口是否需要更严格阈值。

## 7. 实施与发布顺序

### 阶段 A：实现和测试

1. 后端：核对当前提交与工作区，隔离本次修改，固化配置和对外契约。
2. 后端：完成中性接口、DeepSeek 适配、SSE/finish_reason、预算与缓存处理，保留方舟兼容。
3. 测试：通过自动化检查，完成真实 API 与双端联调，保存脱敏结果。
4. 后端：更新文档与版本，执行 `pnpm release`，记录 Git commit、版本、制品 SHA-256 和测试结果。

### 阶段 B：发布前准备

1. 运维：只读核对线上实际代码、env 键名、代理、服务路径和健康基线，不能用本地 package 版本推断线上版本。
2. 运维：备份应用目录、env、已安装单元和必要代理配置；Secret 备份保存在受限位置。
3. 运维：记录最新预算账本和状态文件，确认 `/var/lib/jive-catalog` 可写。保留既有主体/Cursor/指纹密钥，不随供应商迁移轮换。
4. 运维：核验 DeepSeek 余额、价格和限额；确认旧方舟配置仍可用，保留明确回滚路径。

### 阶段 C：生产切换

1. 上传版本包和校验文件，校验后解压到新目录；不得覆盖运行中的目录。
2. 按既有部署手册切换目录，在 `/etc/jive-catalog/env` 写入 DeepSeek 配置并显式设置 provider。
3. 重启 `jive-catalog`。仅修改 env 不需要 `daemon-reload`；只有单元变更才先 verify、再 daemon-reload。既有推荐代理符合要求时无需改 Nginx。
4. 验证本机与公网健康、推荐请求、事件接口及真机流程。`/health/ready` 的 Catalog 就绪不能替代推荐业务验收。
5. 核对 Catalog/其他 API 正常，记录切换时间和旧 Cursor 失效影响。

单进程重启会短暂中断请求，内存 Session/缓存丢失，旧 Cursor 返回 410。本期不承诺无损热切换或按用户百分比灰度；先用独立测试实例验收，再在维护窗口切换单实例生产。

### 阶段 D：观察与回滚

🔶 **建议观察窗口**：切换后持续主动观察至少 30 分钟，再汇总首个自然日指标；持续低流量时补充受预算限制的验收样本，不以“无报警”代替成功证据。

发生持续协议失败、无法恢复的推荐故障、异常预算结算或达到业务回滚门槛时：

1. 运维先按故障情况关闭推荐或停止 Jive 服务，保留脱敏日志与失败版本目录。
2. 优先恢复 `provider=ark` 与旧方舟配置；若为共用代码缺陷，同时恢复已验证旧应用及相容单元。
3. **保留最新预算账本，不恢复发布前旧计数。** 账本不兼容时先关闭推荐，处理兼容问题后再启用。
4. 重启并重新执行推荐、Catalog 与旧客户端兼容验收，记录回滚原因。

## 8. 风险、依赖与待确认事项

| 项目 | 风险/未知项 | 处理要求 |
| --- | --- | --- |
| 推荐质量 | DeepSeek 片名/年份/别名分布改变，可能影响 VOD 匹配 | 固定源对照，保留人工检查样本；不放宽匹配门槛掩盖问题 |
| 延迟 | 思考默认、队列等待和供应商拥塞可能超过截止时间 | 显式非思考；测首候选/整页 P95 与超时率 |
| 计费 | 价格变化、缺 usage 或重复请求导致偏差 | 发布核价、保守预留、逐次预算、禁止隐式重试 |
| 模型更新 | 可配置模型名可能指向更新版本 | 记录请求模型及可取得的响应模型；更新后重新抽样 |
| 线上状态 | 实际部署可能不同于仓库模板 | 实施前核对，不直接照抄历史版本路径 |
| 并行改动 | 两仓库已有其他未提交工作 | 限定本次差异，避免把其他功能带入发布 |

🔵 **实施前待核验**：DeepSeek Secret 的服务端交付方式、生产版本、出网、账号余额/权限、实际代理设置。

🔵 **发布前待确认**：最终模型、每日成本上限、发布窗口、执行人员、对照指标结果与发布门槛。默认建议见本文；未核验的参数不能作为已完成验收记录。

文档自检：实现边界和协议兼容要求较明确；目前最薄弱的是线上基线与真实供应商测量。下一步应先完成服务端适配及测试实例验证，再安排生产发布。

## 9. 关联文档

- [推荐客户端交接入口](README.md)
- [客户端 API](CLIENT_RECOMMENDATION_API.md)
- [客户端开发与验收需求](CLIENT_RECOMMENDATION_DEVELOPMENT_REQUIREMENTS.md)
- [现行推荐业务与后端约束](LLM_RECOMMENDATION_BACKEND_REQUIREMENTS.md)
- [后端 OpenAPI](../../../Jive-Backend/docs/openapi.yaml)
- [后端部署手册](../../../Jive-Backend/deploy/DEPLOYMENT_RUNBOOK.md)

实施完成后，再更新现行业务文档中方舟专属配置与部署描述，并注明实际交付版本；方案 B 已选定不表示生产已经切换。

## 10. 修订记录

| 版本 | 日期 | 变更 |
| --- | --- | --- |
| V1.0 | 2026-11-05 | 整理迁移范围、两种方案、配置、验收、部署与回滚要求 |
| V1.1 | 2026-11-05 | 根据用户决定选定方案 B，明确轻量供应商适配交付边界；保留模型参数和发布条件的待核验状态 |
