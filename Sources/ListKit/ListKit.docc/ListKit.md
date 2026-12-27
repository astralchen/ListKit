# ``ListKit``

用声明式描述树驱动 UIKit Collection View 与 Table View。

ListKit 将 Section、Row、Supplementary 的展示 identity 与内容刷新分开建模，并统一处理
diffable snapshot、可见内容配置、布局重测量、滚动、动画、取消和完成时序。

## Topics

### 构建列表

- ``ListSection``
- ``Row``
- ``ProviderRow``
- ``RowGroup``
- ``TableSection``
- ``TableRow``
- ``TableProviderRow``
- ``TableRowGroup``

### 事件与附属视图

- ``ListEventContext``
- ``ListContext``
- ``TableListContext``
- ``ListSupplementaryRole``
- ``ListDisplayLifecycle``

### 声明刷新与定向刷新

- ``ListRefreshConfigurable``
- ``ListRefreshTrigger``
- ``ListRefreshScope``
- ``ListRefreshLayoutPolicy``
- ``ListRefreshAction``
- ``ListRefreshRule``
- ``ListRefreshTarget``

### Table 布局

- ``TableLayout``
- ``TableHeight``

### Collection 布局

- ``ListSectionLayoutSource``
- ``ListGridTrack``
- ``ListBoundaryMainAxisSize``
- ``ListGridItemMainAxisSize``
- ``ListGridLineGrouping``
- ``ListGridGroupMainAxisSize``
- ``ListGridAlignment``
- ``ListGridCrossAxisSize``
- ``CustomLayoutBoundary``
- ``ListBoundaryLayout``
- ``ListBoundaryAlignment``
- ``ListItemSupplementaryAnchor``
- ``ListDecorationLayoutPolicy``
- <doc:Declarative-Layouts>
- ``ListCompositionalLayoutConfiguration``
- ``ListContentInsetsReference``
- ``ListAxis``
- <doc:Layout-Inset-Coordination>

### 提交与观测

- ``ListApplyOptions``
- ``ListTransaction``
- ``ListApplySummary``
- ``ListRefreshSummary``
- ``ListRefreshMetrics``
- <doc:Refresh-System-Migration>
