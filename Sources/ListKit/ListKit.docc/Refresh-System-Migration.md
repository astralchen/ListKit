# 刷新系统迁移指南

在未发布版本中，ListKit 将刷新条件、范围和 UIKit 动作拆分为正交规则，并删除旧刷新策略和
apply 级强制刷新选项。迁移后，普通 `apply` 只遵循各节点的声明。

## 声明内容版本

条目和附属视图通过 ``ListRefreshConfigurable`` 共享同一套接口。用 `.refresh(id: version)`
设置版本，同时指定策略时可以写 `.refresh(id: version, scope: .visible, action: .reload)`。
规则的触发条件统一写作 `when`，例如 `ListRefreshRule(id: version, when: .automatic)`。
链式调用只修改指定字段。`.refresh(scope: .visible).refresh(action: .reload).refresh(when: .never)`
会保留版本、可见范围和重载动作。要清除版本，使用 `.refresh(id: nil)`。可选版本为 nil 时效果相同。
传入 `.refresh(rule)` 会替换整条规则，包含 `rule.id`。版本与节点的展示身份彼此独立。

## Row 刷新

`Row`、`ProviderRow`、`TableRow` 和 `TableProviderRow` 共用 ``ListRefreshRule``。默认触发条件从 `.automatic` 改为
`.idChanges`，默认范围从 `.visible` 改为 `.allMatching`，动作仍为 `.reconfigure(layout: .none)`。
ListKit 通过 `NSDiffableDataSourceSnapshot.reconfigureItems(_:)` 标记版本变化的保留条目，
由 UIKit 在提交快照时处理自适应尺寸。

**迁移时请检查未设置 `refreshRule.id` 的 Row。** 重复提交同一 ID 时，新的 model 和回调会写入描述树，
已显示的 Cell 默认保留原内容。需要刷新时，声明 `.refresh(id: model.version)` 或主动调用 `adapter.refresh(.row(id))`。
若每次提交都应重配，显式指定 `.refresh(when: .everyApply)`。

依赖 `configureVisibleCell`、`contentTransition` 或仅需高频更新可见 Cell 的调用方，应显式指定
`.refresh(when: .automatic, scope: .visible)`。需要 ListKit 额外重测布局时可使用以下配置。

```swift
Row(model: user, cell: UserCell.self) { cell, user, _ in
    cell.configure(user)
}
.refresh(
    id: user.version,
    when: .idChanges,
    scope: .allMatching,
    action: .reconfigure(layout: .invalidate)
)
```

触发条件由 ``ListRefreshTrigger`` 表达：

- `automatic`：没有 `refreshRule.id` 时每次 apply 刷新；有值时仅在值变化时刷新。
- `idChanges`：仅新旧 `refreshRule.id` 不相等时刷新。
- `everyApply`：presentation identity 保持不变时，每次 apply 都刷新。
- `never`：apply 不主动刷新，但 adapter 的定向刷新 API 仍然有效。

`refreshRule.id` 不参与 presentation identity。`nil` 与非 `nil` 之间的切换，以及两个不同的非
`nil` 值，都属于变化；`nil -> nil` 与相同非 `nil` 值不属于变化。

Row 的动作强度为：`reload` 高于带布局重测量的 `reconfigure`，后者高于普通
`reconfigure`。只有多个请求命中同一个 presentation identity 时才合并为更强动作，不会把
其他 Row 一并升级。

## Supplementary 刷新

`TableHeader`、`TableFooter`、`SectionSupplementary`、`Supplementary` 和 `ProviderSupplementary`
与 Row 共用 ``ListRefreshRule`` 和 ``ListRefreshAction``。默认规则为
`.idChanges + .allMatching + .reconfigure(layout: .none)`。

**请检查没有设置 `refreshRule.id` 的动态页眉、页脚和徽标。** 身份不变时，重复 `apply` 默认保留
已显示的内容。请用 `.refresh(id: title)` 等方式声明内容版本。要沿用原有触发条件，可以显式设置
`.refresh(when: .automatic)`。若每次提交都应重配，使用 `.refresh(when: .everyApply)`。

```swift
SectionSupplementary(kind: "profile", view: ProfileHeaderView.self) { view, _ in
    view.configure(title: title)
}
.refresh(
    id: titleVersion,
    when: .idChanges,
    scope: .allMatching,
    action: .reconfigure(layout: .invalidate)
)
```

附属视图支持 ``ListRefreshScope``。UIKit 的快照没有独立的附属视图标识符，ListKit 按以下方式执行。

- `.allMatching` 重配当前可见实例，已经提前配置的实例在下次显示前重配。若指定 `.invalidate`，
  屏幕外的匹配项也会请求重测。未创建的视图按需使用最新描述。
- `.visible` 只重配可见实例，仅在命中可见实例时请求额外重测。新出队的视图同样使用最新描述。
- `.reload` 重载所属分区，也会刷新其中的 Row。指定 `.visible` 时，只重载提交前目标附属视图可见的分区。
  自定义 `ProviderSupplementary` 可通过 `configureVisibleView:` 原地更新已有视图。省略此闭包时跳过重配，若需重新调用提供者，请选择 `.reload`。

所有附属视图都支持 `.contentTransition(.opacity)`。与 Row 相同，使用 `scope: .visible` 且启用内容动画时，
`apply` 只为内容版本变化的保留视图执行过渡，主动刷新可直接触发过渡。
`.onTapGesture` 适用于 Table 页眉、页脚和 Collection 附属视图，包括自定义提供者。
`Row`、`TableRow`、`ProviderRow`、`TableProviderRow` 和所有附属视图共用 ``ListDisplayLifecycle``。
`.onAppear` 和 `.onDisappear` 均可接收 `{ context in … }` 或 `{ view, context in … }`。结束时使用开始显示时的上下文。
`TableRow` 移除了 `(model, cell, context)` 重载。需要模型时直接在闭包中捕获，仅读取行 ID 时使用 `context.row(as:)`。
原来的 `ProviderRow<ID>` 改为 `ProviderRow<ID, Cell>`，Cell 类型可由提供者返回值推断。
Table 使用对应的 `TableProviderRow<ID, Cell>`。这两个类型别名分别复用各自行类型的修饰符。
`TableRow` 继承 `ForEach` 身份时，原占位类型 `InheritedTableRowID` 改为 `InheritedRowID`。
Table 页眉和页脚统一返回 `TableSectionSupplementary<SectionID, View>`，可以和另一角色一起放入同一个 `supplementaries` 闭包。
例如 `TableSectionSupplementary<Int, TitleView>`。混合多种视图的数组可在绑定回调后用 `.eraseViewType()` 统一类型。
单击不改变 Row 的选中状态。两端可直接传入同一个接收 `any ListEventContext` 的处理函数。
使用 `context.supplementaryRole` 区分 `.header`、`.footer` 和 `.custom(kind:)`，原始 kind 仍可从 `context.identity.supplementaryKind` 读取。

Section reload 覆盖同 Section 内已规划的 Row reload、Row reconfigure 和 Supplementary
reconfigure，避免重复执行和重复计数。

`TableHeader`、`TableFooter`、`SectionSupplementary`、`Supplementary` 和 `ProviderSupplementary`
声明时的首个无标签参数决定业务身份，`.refresh(id:)` 设置同一身份下的内容版本。例如，切换账户会替换页眉，未读数变化则按规则更新现有页眉。

```swift
TableHeader(account.id, view: AccountHeaderView.self) { view, _ in
    view.configure(account)
}
.refresh(id: account.unreadCount)
```

带模型的页眉、页脚和附属视图可以像 Row 一样使用 `model:` 推断 `Identifiable.id`，
也可以用 `id: \.accountID` 或 `id: { $0.accountID }` 提取 ID。配置闭包按顺序接收视图、模型和上下文。
`ProviderSupplementary` 使用首个位置参数传入业务 ID，保留原有的提供者闭包。

未传模型且省略业务 ID 时，Table 和 Collection 的附属视图共用 `DefaultSupplementaryID` 标记。Table 回调中的 `itemID` 现在对默认页眉和页脚相同；比较展示元素时使用完整的 `identity`，它还包含分区、角色和视图类型。显式传入的业务 ID 仍可从回调读取。

旧代码若从 `identity.variant` 读取附属视图的种类或角色，请改用 `identity.supplementaryKind`。
`identity.variant` 仅对应显式 `.variant(...)`，未指定时为 `nil`。改变变体会替换展示身份。

Table 的 header/footer 业务 identity 或视图类型变化，以及自定义 header/footer 的新增、
移除，会重载保留的 Section；这些结构更新不受 `.never` 限制。identity 稳定时，仅
内容版本变化仍遵循节点规则，不会自动升级为 Section reload。
使用系统标题时，新增、修改或清除标题会重载对应的 Section，以更新可见文字。
如果该角色已使用声明的自定义视图或外部代理提供的视图，其备用系统标题可以变化而无需重载。外部代理返回 `nil` 时，系统标题仍按通常规则刷新。

框架 compositional layout 按 Section identity 保持 Section reload 前的正交滚动偏移。
这同时适用于 supplementary 身份替换、附属视图的 `.reload` 动作与主动 `refresh(.section(id))`；
恢复偏移会限制在新内容的有效范围内。屏幕外尚未恢复的偏移会保留到实际恢复，连续
reload 不会用新容器的初始位置覆盖它；恢复完成后的滚动使用新的实际偏移。
`scrollToLastRow` 和 transaction 的显式滚动在找到有效目标后，清除目标 Section 的
pending 恢复，并使正在执行的刷新所捕获的旧偏移快照失效，避免刷新完成后跳回旧位置。
无效目标不会丢弃待恢复位置，其他 Section 的恢复状态也不受影响；后续刷新仍会捕获并
保持显式滚动后的新位置。
Section reload 仍可能替换 Cell 或触发复用，
不承诺保留 Cell 内部的临时状态、输入焦点或编辑内容。

## 主动刷新与全量刷新

以下入口各自承担单一语义：

- 普通 `apply`：提交新描述树，并遵循每个节点声明的刷新规则。
- `apply(applicationMode: .reloadData)`：使用新描述树执行 reload-data 提交。
- `refresh(.all)`：重载当前已提交的描述树，适用于语言、主题、Dynamic Type 和 RTL 等
  环境变化。
- `refresh` 使用 ``ListRefreshTarget`` 定向刷新分区、Row 和附属视图，忽略声明的触发条件。
- `refresh(.section(id))` 重载指定分区。Table 的系统标题以及外部代理视图沿用这个入口。

```swift
adapter.refresh(.all, transaction: .disabled, transition: .identity)
adapter.refresh(.section(sectionID))
adapter.refresh(sectionIDs.map(ListRefreshTarget.section))
adapter.refresh(.sectionIndexTitles)
adapter.refresh(.header, in: .messages)
adapter.refresh(.footer(summaryID), scope: .visible)
let summary = await adapter.refresh([.row(messageID), .header, .footer], in: .messages)
```

省略分区时跨分区匹配。Collection 标准页眉、页脚及业务 kind 为 `"header"`、`"footer"` 的视图
可使用 `.header`、`.footer`。其他业务 kind 使用 `.supplementary(kind: "title")`，
也可指定 `.supplementary(id, kind: "title")`。

默认范围为 `.allMatching`，Row 和附属视图的默认动作是 `.reconfigure(layout: .none)`。
主动重配使用已提交的配置闭包，支持 `.visible` 与 `.invalidate`。
对附属视图使用 `.reload` 会重载整个所属分区，覆盖同批次内该分区的其他刷新动作。
所有定向刷新使用同一队列。合并、取消及出队后的目标匹配都按调用方分别统计。

使用 `refresh(.sectionIndexTitles)` 单独刷新整份分区索引，忽略 `in:`、`scope` 和 `action`。
Table 重新查询标题，Collection 更新自定义索引或系统索引的定位映射。分区重载与整表刷新会自动更新索引。

旧的逐行、附属视图、分区、分区索引和整表刷新入口均已移除。所有 `refresh` 调用都返回
``ListRefreshSummary``。整表刷新计为一个匹配目标，并将结构和诊断信息保存在 `lastApplySummary`。
`.submitted` 时匹配数和刷新指标均为零。整表重载完成时只统计实际更新的可见内容，忽略节点的逐项刷新规则。
整表刷新覆盖同批次的其他目标，`transition` 仅控制整表过渡。为 `.all` 指定 `in:` 或
`scope: .visible` 时，改为重载匹配的分区。分区重载覆盖分区内的逐项操作，不受 `action` 影响。
原来直接返回的可见附属视图重配数量，改从 completion 或 async 的最终摘要读取。

```swift
adapter.refresh(.row(id), action: .reconfigure(layout: .invalidate))
adapter.refresh(ids.map(ListRefreshTarget.row), action: .reload)
let result = await adapter.refresh(.supplementary(kind: "badge", forRowID: id), scope: .visible)
let updatedViews = result.refreshMetrics.visibleReconfiguredSupplementaryCount
```

`forRowID:` 选择徽标所属的条目。`.supplementary(id, kind: "badge")` 按声明时的 `id` 选择附属视图。
`.row(id)`、`.header(id)`、`.footer(id)` 和 `.supplementary(id, kind:)` 均可直接使用回调提供的 `context.itemID`。

## Summary 与取消

``ListRefreshMetrics`` 分别报告 snapshot Row reconfigure、可见 Row reconfigure、Row reload、
可见 Supplementary reconfigure 和 Section reload。Section reload 连带更新的 Row 不计入 Row
reload 数量，被 Section reload 覆盖的动作也不会重复计数。

``ListApplySummary`` 与 ``ListRefreshSummary`` 的 `animation.completionState` 可能为：

- `submitted`：同步 API 已入队或提交，尚未得到最终结果。
- `completed`：请求已处理，包括诊断拒绝的情况；正常提交等待快照、布局和内容过渡完成，
  不等待已发起的滚动动画结束。
- `superseded`：请求被后续可合并更新取代，可能尚未提交；已提交的部分不会回滚 UIKit。
- `cancelledBeforeCommit`：async subscriber 在 commit gate 前取消，实际动作指标为零。

`.coalesceLatest` 可替换尚未提交的请求。排队中的 `apply` 或 `refresh(.all)` 被取代时，最终刷新
指标为零，不执行也不报告计划中的动作。`apply` 仍保留声明差异和诊断信息。它的回调不会覆盖
当前更新请求的 `lastApplySummary`。

已经提交的 apply 即使被后续请求标记为
`superseded`，仍会完成必要的可见内容刷新、布局更新及正交偏移恢复，再推进队列；
避免下一次相同内容版本或布局签名的提交遗漏更新。被取代请求不再执行尚未开始的
显式滚动指令。最终 `superseded` 摘要仍报告已执行的刷新、布局和动画指标，并在
completion 调用前更新 `lastApplySummary`；不会用提交时的初始指标覆盖实际工作量。

`.serial` 对 completion 内重入的 apply、定向刷新和 Section reload 同样遵循调用
顺序；重入请求排在已有请求之后。诊断拒绝队首 apply 后也继续推进队列，
不会使后续有效请求停留在 pending 状态。

async 请求在真正执行时同步检查取消状态，包括在前一请求的 completion 中取消的情况。
合并的定向刷新和分区重载请求按 subscriber 检查，已取消 subscriber 的目标和动作不再参与执行；
其他 subscriber 继续正常完成。提交前取消的 async 结果只报告零实际动作，不包含
排队时尚未执行的刷新计划指标。

async API 在 commit 后收到取消不会回滚 UIKit，而是等待真实完成结果。completion 订阅者和
fire-and-forget 请求不受调用方 Task 取消影响。

## 已删除接口

本次变更不提供兼容别名。

| 旧接口 | 替换方式 |
| --- | --- |
| `ListSection.layoutSource` | `section.layout`，类型仍为 `ListSectionLayoutSource<SectionID>` |
| `TableSection` 的 `header:` 和 `footer:` 闭包 | 合并到一个 `supplementaries:`，用 `TableHeader` 和 `TableFooter` 指定角色 |
| `.header { … }` 和 `.footer { … }` | 将页眉和页脚合并到一个 `.supplementaries { … }` 闭包，重复调用会替换整个集合 |
| `TableSectionHeader`、`TableSectionFooter` | `TableSectionSupplementary<SectionID, View>`，移除角色泛型 |
| `AnyTableSectionSupplementary` | `AnyTableSupplementary` |
| `TableForEach(_:id:content:)` | `ForEach(_:id:content:)`，闭包内仍然声明 `TableRow` |
| `itemCount(in:)`、`sectionItemsCount(at:)` | 按分区 ID 用 `rowCount(in:)`，按分区下标用 `rowCount(at:)` |
| `itemIdentity(at:)` | `rowIdentity(at:)` 返回完整身份，仅读取行 ID 时用 `rowIdentifier(at:as:)` |
| `scrollToLastItem(in:at:animated:)` | `scrollToLastRow(in:at:animated:)` |
| `onPrefetchItems`、`onPrefetchRows` | 适配器的 `onPrefetch`，闭包接收上下文数组 |
| `onCancelPrefetchingItems`、`onCancelPrefetchingRows` | 适配器的 `onCancelPrefetch`，闭包接收上下文数组 |
| `contextMenuForItems` | Collection 多行菜单使用 `contextMenuForRows` |
| `ListRefreshRule(trigger: ...)`、`rule.trigger` | `ListRefreshRule(when: ...)`、`rule.when` |
| `TableHeader(View.self, id: value)`、`TableFooter(View.self, id: value)` | `TableHeader(value, view: View.self)`、`TableFooter(value, view: View.self)` |
| `SectionSupplementary(View.self, kind: kind, id: value)` | `SectionSupplementary(value, kind: kind, view: View.self)` |
| `Supplementary(kind, id: value, view: View.self)` | `Supplementary(value, kind: kind, view: View.self)`，`ProviderSupplementary` 同理 |
| 声明中的 `elementID:` | 业务 ID 移到首个无标签参数。省略 ID 时保留 `kind:` 和 `view:` 标签 |
| `DefaultCollectionSupplementaryID` | `DefaultSupplementaryID` |
| `.header(elementID: id)`、`.footer(elementID: id)` | `.header(id)`、`.footer(id)` |
| `.supplementary(kind: kind, elementID: id)` | `.supplementary(id, kind: kind)` |
| `.refreshIDChanges` | `.idChanges` |
| `.refreshID(version)` | `.refresh(id: version)` |
| `node.refreshID` | `node.refreshRule.id` |
| `rowRefreshIDChangedCount` | `rowIDChangedCount` |
| `supplementaryRefreshIDChangedCount` | `supplementaryIDChangedCount` |
| `ListRowRefreshRule`、`ListSupplementaryRefreshRule` | ``ListRefreshRule`` |
| `ListRowRefreshAction`、`ListSupplementaryRefreshAction` | ``ListRefreshAction`` |
| `.reconfigureVisible(layout:)` | `scope: .visible, action: .reconfigure(layout:)` |
| `.reloadSection` | 附属视图使用 `scope: .allMatching, action: .reload` |

旧 policy、action modifier 和 apply refresh strategy 可迁移到节点刷新规则、`refresh(.all)` 或
定向刷新 API。`ListApplyOptions` 只保留 transaction、application mode 与 diagnostics。
