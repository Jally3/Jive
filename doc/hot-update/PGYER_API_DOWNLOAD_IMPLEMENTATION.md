# 手机直接调用蒲公英安装 API

2026-11-05：用户明确要求在 version.json 公开提供 `_api_key`，由手机获取临时 CDN 地址，无网页下载。此授权替代旧方案不向客户端分发 API Key 的约束；真实密钥不提交 Git。

设计：保留 direct、pgyerPage；新增 pgyerApi。pgyerPage 清单加 `_api_key` 后也使用 API，满足只加字段的兼容要求。API 模式依赖 HTTPS 固定 buildKey 页面，禁止按最新版漂移。手机 GET 固定蒲公英 install API，关闭自动重定向，验证返回 CDN，再复用现有下载/校验/用户确认安装。API Key 仅发给固定 install 端点，不附加到 CDN，不记录请求 URL/上游错误原文。不恢复后端解析接口。

执行（当前工作区，无提交/推送/生产修改）：

- [x] 先写模型、真实 HTTP 边界测试并观察 RED；覆盖加密钥切换、缺参数、CDN 校验、上游错误、取消、重试及密钥不进入 CDN。
- [x] 实现模型和 API 解析器，复用控制器的 HTTP client、超时与取消；寻址状态改为通用文案。
- [x] 发布工具支持从环境变量读取密钥，准备忽略目录中的待部署清单；更新现行需求/索引和后端静态部署说明。
- [x] 更新相关测试、分析、原生/Release 构建和独立审阅；真实网络探测只下载验证，不操作用户手机安装。

验证边界：既有首页导航高度失败与下载管理 Wi-Fi 挂起按原记录报告，不修复无关功能。保留用户 pubspec.yaml 版本配置。当前生产静态清单需由用户部署，不能将本地文件生成当成已上线。

## 实施记录

- 模型与 API 控制器回归先 RED（缺少新字段/接口），再 GREEN；更新相关测试 55 通过。HTTP 固定端点、非自动跳转、Android 请求标识、固定 buildKey；API Key 不带入 CDN 请求。保留原直链与公开页。
- helper 参数 --api-key-env 先观察 CLI 不认识参数的 RED，再实现 GREEN；已验证有/无密钥环境变量及生成兼容 pgyerPage 清单，不输出密钥。
- 真实本机网络：309 ms 获取 oss.pgyer.com 临时地址，共 3324 ms 完整下载 30123778 字节，SHA-256 匹配现有 APK。非手机测量，不宣称手机速度；当前无 adb 设备，未触碰原 App 安装。
- 从当前公网清单读取元数据生成 build/version.pgyer-api.json，仅增加 `_api_key`，其余字段不变。真实值由用户此前提供，文件位于 Git 忽略目录；未写源码、测试或提交。部署脚本 build/deploy-pgyer-api-manifest.sh 上传并校验，仅在原清单元数据仍一致时备份及原子替换；不重启 Node/Nginx，未自动执行远程部署。
- 独立审阅无 Critical/Important；审阅者独立执行模型/下载/上下文测试 37 通过。
- Final: minor (deferred)：API 超时及“取消后立即重试”组合场景未另做专项回归；当前取消迟到结果、API 错误重试及通用 HTTP 超时已有覆盖，未发现相应实现缺陷。
- Ruling：保留现有 pgyerPage 模式值，只加 Key 即切到无网页 API，避免公开页版客户端因未知 pgyerApi 值拒绝清单；显式 pgyerApi 仍支持。过渡客户端继续显示页面，需安装新代码才能无网页。
- Ruling：保留用户 pubspec.yaml 版本与现有工作区，不自动提交、推送或操作用户手机。线上 JSON 仍需用户执行已准备的部署脚本；当前无可用服务器非交互登录凭据。

最终验证：Flutter 更新相关 55 通过；Android 原生 10 通过；analyze 无问题，FVM SDK 一致。全量排除既有 Wi-Fi 挂起用例后 1068 通过 / 3 跳过 / 1 既有首页导航高度失败（40.5/52.5）。最终 Release APK 30.2 MB 构建通过。实际 Key 不存在于 Git 可见文件。未提交、推送或部署生产。
