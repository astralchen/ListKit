import UIKit

// MARK: - Identity

/// 保留原始值与类型身份的类型擦除标识符。
///
/// - Important: `Int(1)` 和 `String("1")` 不会被误判成同一个 ID。
/// - Note: `Sendable` 不变量由 initializer 保证，只有 `Hashable & Sendable` 的原始 id 能进入。
public struct AnyListID: Hashable, CustomStringConvertible, @unchecked Sendable {
    private let value: AnyHashable
    private let valueType: ObjectIdentifier
    private let describeValue: @Sendable () -> String

    /// 类型擦除任意数据 id。传入已有的 AnyListID 时保留原始值和类型，便于直接复用回调中的 ID。
    ///
    /// - Parameter id: 任意遵守 `Hashable & Sendable` 的数据 id。
    public init<ID>(_ id: ID) where ID: Hashable & Sendable {
        if ID.self == Self.self, let erased = id as? Self {
            self = erased
            return
        }
        self.value = AnyHashable(id)
        self.valueType = ObjectIdentifier(ID.self)
        self.describeValue = { String(describing: id) }
    }

    /// 尝试将保存的标识符值转换为指定类型。
    ///
    /// - Parameter type: 要恢复的 id 类型。
    /// - Returns: Swift 条件类型转换成功时返回转换后的值，否则返回 `nil`。
    /// 此转换不使用身份相等性比较所保存的原始类型标识。
    public func typed<ID>(_ type: ID.Type = ID.self) -> ID? where ID: Hashable & Sendable {
        value.base as? ID
    }

    /// 同时包含原始值描述和类型标识的调试字符串。
    public var description: String {
        "\(describeValue()) <\(valueType)>"
    }

    /// 比较原始值和原始类型；不同类型的相同文本值不会相等。
    public static func == (lhs: AnyListID, rhs: AnyListID) -> Bool {
        lhs.valueType == rhs.valueType && lhs.value == rhs.value
    }

    /// 将原始类型和值共同写入哈希器。
    public func hash(into hasher: inout Hasher) {
        hasher.combine(valueType)
        hasher.combine(value)
    }
}

/// Table 和 Collection 附属视图省略 id 时共用的标记。角色、kind 和视图类型分别参与完整身份。
public struct DefaultSupplementaryID: Hashable, Sendable {
    @usableFromInline static let inferred = Self()
    private init() {}
}

/// `Row` 和 `TableRow` 继承外层 `ForEach` 或 `ForEach` 稳定身份时的占位类型。
/// 通常由编译器推断，无需显式指定。
public struct InheritedRowID: Hashable, Sendable {
    private init() {}
}

/// 用于差异更新的列表展示节点身份。
///
/// - Note: `refreshRule.id` 不放进 identity，原因是：数据变了通常只需要刷新同一个展示节点；
/// 分区标识符、条目标识符、视图类型或展示变体变化时，会形成新的展示身份并参与插入与删除。
public struct AnyListIdentity: Hashable, Sendable {
    /// identity 所属的 Section ID。
    public let sectionID: AnyListID
    /// Row 或 supplementary 的稳定数据 ID。
    public let rowID: AnyListID
    /// Cell 或 reusable view 类型形成的展示身份。
    public let presentationID: ObjectIdentifier
    /// 同一数据 ID 的可选展示变体。
    public internal(set) var variant: AnyListID?
    /// 附属视图的业务 kind 或表格角色。Row 为 nil，显式 variant 不会覆盖此字段。
    public let supplementaryKind: String?

    /// 创建展示节点 identity。
    ///
    /// - Parameters:
    ///   - sectionID: 类型擦除后的 section id。
    ///   - rowID: 类型擦除后的 row id。
    ///   - presentationID: cell 或 supplementary view 类型对应的展示身份。
    ///   - variant: 可选展示变体。
    ///   - supplementaryKind: 附属视图种类或表格角色。
    public init(
        sectionID: AnyListID,
        rowID: AnyListID,
        presentationID: ObjectIdentifier,
        variant: AnyListID? = nil,
        supplementaryKind: String? = nil
    ) {
        self.sectionID = sectionID
        self.rowID = rowID
        self.presentationID = presentationID
        self.variant = variant
        self.supplementaryKind = supplementaryKind
    }
}
