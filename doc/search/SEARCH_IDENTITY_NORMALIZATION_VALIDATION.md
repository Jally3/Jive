# 搜索季号归一化实现与验证摘要

状态：2026-11-01 自动化及 iOS 模拟器验证完成；物理设备验收待完成。2026-11-02 合并已执行计划，移除验收截图与执行流水。以下结果为历史记录，本次清理未重新运行应用测试。

需求：[等价写法归一化](SEARCH_IDENTITY_NORMALIZATION_REQUIREMENTS.md)。

## 实现与设计决策

- `lib/features/search/search_identity.dart` 提供 SearchTitleIdentity、parseSearchTitle、safeSearchTitle 和 searchIdentity；`search_group.dart` 接入并重新导出兼容入口。只改变搜索展示身份，不改变 Video/VideoRef/globalId、共享 VideoMatcher 或 domain 季号解析。
- 中文第 N 季、Season N、SNN 的受控等价写法规范化为 1–99。先标准化全半角和大小写，保留空白边界，识别完整季号、合集及冲突后才移除确定尾部季号；`ExampleS4` 不等于 `Example S4`，无季号标题不从备注补季号。
- title/category/remarks 使用同一标准文本视图提取版本限定；不同季号、合集及可识别但不支持的季号返回 null，不能只提取合法值而丢掉冲突证据。英文季号边界覆盖 Unicode 标点，逗号/分号多季列表保持独立。
- 年份和大类门槛保持不变。精确键为 `['search-identity-v2', baseTitle, seasonNumber, year, type, qualifiers]`；null 由索引转为 `single:globalId`。不同年份、语言和版本继续分开，不做两两相似度或传递合并。
- SearchGroupIndex 保留成员冻结、去重、来源移除和首次展示顺序；同一会话元数据更新不迁组，单源刷新后重算该源身份。不新增搜索、详情请求或依赖，不改变生产控制器和页面布局。
- 分组仅驻留内存；回退身份模块接入后重建搜索会话即可，无需数据库迁移或清空收藏、历史。年份缺失关联、卡内选源及新增结果定位另行评估。

## 回归入口与历史结果

- `test/features/search/search_identity_test.dart`：受控季号、无效/冲突证据及版本隔离。
- `test/features/search/search_group_test.dart`：稳定成员、来源移除与真实来源快照。
- `test/features/search/multi_source_search_controller_test.dart`、`search_page_test.dart`：请求预算、刷新、旧响应隔离与版本面板。

2026-11-01 搜索专项 **104 项通过**，静态分析、格式化、SDK 一致性检查及 iOS Debug 模拟器构建通过；排除挂起用例后的全量为 **987 通过、3 跳过、2 失败**。历史已知失败为首页 `collapsed root row shows a transparent primary feed label` 和详情 `returning from the player expands the group of the played episode`；下载页 `waiting Wi-Fi asks before a one-time cellular resume` 挂起并被排除。这些历史结果不代表当前全量通过。

复验命令：

```bash
fvm flutter pub get
fvm flutter test test/features/search
fvm flutter analyze
```

## 真实来源样本

来源名称和资源 ID 均为占位值。采样方式为使用现有 MacCMS 适配器相同的 `ac=detail&wd=现在就出发` 查询示例影库和示例片库。只将标题、年份、类别、备注和资源 ID 纳入回归，不保留播放地址、海报、完整描述或凭证。`ac=list` 不提供这些样本的年份，不能拿它代替 App 实际搜索响应。

| 来源 | 资源 ID | 原始标题 | 年份 | 类别 |
| --- | --- | --- | --- | --- |
| 示例影库 | 10001 | 现在就出发第4季 | 2026 | 大陆综艺 |
| 示例片库 | 10002 | 现在就出发第四季 | 2026 | 大陆综艺 |
| 示例影库 | 10003 | 现在就出发第三季 | 2025 | 大陆综艺 |
| 示例片库 | 10004 | 现在就出发第三季 | 2025 | 大陆综艺 |
| 示例影库 | 10005 | 现在就出发第二季 | 2024 | 大陆综艺 |
| 示例片库 | 10006 | 现在就出发 第二季 | 2024 | 大陆综艺 |
| 示例影库 | 10007 | 现在就出发 | 2023 | 大陆综艺 |
| 示例片库 | 10008 | 现在就出发 | 2023 | 大陆综艺 |

这 8 条记录按正序/逆序输入都形成 4 组、每组 2 个来源，保留全部 globalId；不同季未混合。测试位于 `search_group_test.dart` 的 `recorded live source titles aggregate into four seasons`。真实数据会变化，本结果仅证明这份快照的分组行为，不代表全网正确率。

## 模拟器结论与未验证范围

2026-11-01 在 iPhone 17 / iOS 26.3、普通入口 Debug 构建中使用真实来源搜索“现在就出发”，第四季聚合卡显示示例影库和示例资源两个来源；版本面板保留“第4季”与“第四季”原始标题、年份和更新备注。浏览搜索及版本面板未触发播放。

物理设备、Android 构建和第三方播放可用性尚不在本轮结论内；仍需按需求完成真机验收。
