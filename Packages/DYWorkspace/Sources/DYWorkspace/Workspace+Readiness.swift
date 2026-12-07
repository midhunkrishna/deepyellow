import DYAdvisor
import DYAnalysis
import DYCore

/// Why a lens has nothing to show yet.
public enum WaitReason: Equatable, Sendable {
    /// The scan has not produced a tree.
    case scanning
    /// The lens result is being computed.
    case computing
    /// The reclaim advice is being read.
    case readingAdvice
}

/// What a lens can show right now, so a waiting view always says why.
public enum LensReadiness: Equatable, Sendable {
    /// The current result is on screen.
    case ready
    /// An older result is on screen while a newer one is computed.
    case refreshing
    /// Nothing to show yet.
    case waiting(WaitReason)
    /// Computed, and there is nothing to show.
    case empty
    /// The result will never arrive; the text says why in plain words.
    case failed(String)
}

extension Workspace {
    /// Says what the given lens can show right now.
    ///
    /// Things, Spectrum and Field wait on their own result. Map, Rings and Browse wait on the lens. Reclaim waits on the advice.
    public func readiness(for kind: LensKind) -> LensReadiness {
        switch kind {
        case .things: resultReadiness(kind, present: things != nil, generation: thingsGeneration, isEmpty: things?.items.isEmpty ?? true)
        case .spectrum: resultReadiness(kind, present: spectrum != nil, generation: spectrumGeneration, isEmpty: (spectrum?.totalFiles ?? 0) == 0)
        case .field: resultReadiness(kind, present: field != nil, generation: fieldGeneration, isEmpty: field?.nodes.isEmpty ?? true)
        case .map, .rings, .browse: layoutReadiness()
        case .reclaim: reclaimReadiness()
        }
    }

    /// True while a newer lens is being built or is waiting to be built.
    private var isLensPending: Bool { isRecomputing || lensThrottle?.isWaiting == true }

    /// Readiness of a lens that shows a background result (Things, Spectrum, Field).
    ///
    /// Stale when the result belongs to an older lens, or when a lens or result computation is running.
    private func resultReadiness(_ kind: LensKind, present: Bool, generation: Int?, isEmpty: Bool) -> LensReadiness {
        guard tree != nil else { return .waiting(.scanning) }
        guard present else { return .waiting(.computing) }
        let older = generation != lensGeneration
        let computing = isLensPending || ((isComputingView || viewThrottle?.isWaiting == true) && lensKind == kind)
        if older || computing { return .refreshing }
        return isEmpty ? .empty : .ready
    }

    /// Readiness of a lens drawn from the tree lens itself (Map, Rings, Browse).
    private func layoutReadiness() -> LensReadiness {
        guard let lens else { return .waiting(.scanning) }
        if isLensPending { return .refreshing }
        guard focus >= 0, Int(focus) < lens.tree.count else { return .empty }
        let hasVisibleChild = lens.tree.children(focus).contains { lens.included[Int($0)] }
        return hasVisibleChild ? .ready : .empty
    }

    /// Readiness of the Reclaim lens, which waits on the advice report.
    private func reclaimReadiness() -> LensReadiness {
        if let report = reclaimReport { return report.families.isEmpty ? .empty : .ready }
        guard tree != nil else { return .waiting(.scanning) }
        if reclaimRulesFailed { return .failed("Rules could not be loaded, so there is no advice.") }
        if analysis.contains(where: { $0.key != .duplicates && $0.value == .cancelled }) { return .failed("The analysis was stopped.") }
        return .waiting(.readingAdvice)
    }
}
