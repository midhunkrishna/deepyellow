import DYAnalysis
import DYCore

/// A cheap stand-in for "is this the same Field result", so the canvas re-syncs whenever a new result lands.
public struct FieldIdentity: Equatable {
    private let storage: UInt?
    private let count: Int
    private let firstNode: NodeID?
    private let ageRange: ClosedRange<Float>?
    private let sizeRange: ClosedRange<Float>?

    /// Captures the identity of a result, or the empty identity for nil.
    public init(_ data: FieldData?) {
        storage = data?.positions.withUnsafeBufferPointer { $0.baseAddress.map { UInt(bitPattern: $0) } }
        count = data?.nodes.count ?? 0
        firstNode = data?.nodes.first
        ageRange = data?.ageRange
        sizeRange = data?.sizeRange
    }
}
