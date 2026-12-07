import DYWorkspace
import SwiftUI

/// What a lens puts on screen for one readiness value.
public enum LensDisplay: Equatable {
    /// Show the lens content. `updating` adds the quiet "Updating…" pill.
    case content(updating: Bool)
    /// Show a message instead of content. `delayed` messages appear only after a short wait.
    case message(String, delayed: Bool)
}

/// The single mapping from a lens readiness to what the lens shows, used by all seven lenses.
public enum LensZeroState {
    /// How long a waiting message stays hidden, so fast machines never see a flash.
    public static let messageDelay: Duration = .milliseconds(150)

    /// The text of the small pill shown while an older result is on screen.
    public static let updatingText = "Updating…"

    /// Maps a readiness to the display for a lens. `hasQuery` picks the query wording for an empty result.
    public static func display(_ readiness: LensReadiness, kind: LensKind, hasQuery: Bool) -> LensDisplay {
        switch readiness {
        case .ready: .content(updating: false)
        case .refreshing: .content(updating: true)
        case .waiting(let reason): .message(waitingText(reason, kind: kind), delayed: true)
        case .empty: .message(emptyText(kind: kind, hasQuery: hasQuery), delayed: false)
        case .failed(let text): .message(text, delayed: false)
        }
    }

    /// The message for a lens that has nothing to show yet.
    public static func waitingText(_ reason: WaitReason, kind: LensKind) -> String {
        switch reason {
        case .scanning: return "Reading the first folders…"
        case .readingAdvice: return "Reading the advice for this disk…"
        case .computing:
            switch kind {
            case .things: return "Working out the biggest things…"
            case .spectrum: return "Measuring file sizes…"
            case .field: return "Placing files by age and size…"
            case .reclaim: return "Reading the advice for this disk…"
            case .map, .rings, .browse: return "Laying out the disk…"
            }
        }
    }

    /// The message for a lens that was computed and has nothing to show.
    static func emptyText(kind: LensKind, hasQuery: Bool) -> String {
        if hasQuery { return "Nothing here matches the query." }
        switch kind {
        case .browse: return "This folder is empty."
        case .spectrum: return "No files in view."
        case .reclaim: return "Nothing in this result has advice."
        default: return "Nothing to show here."
        }
    }

    /// Whether the query text has anything in it.
    static func hasQuery(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A placeholder that stays hidden for 150 ms, then shows its message.
public struct DelayedPlaceholder: View {
    let message: String
    @State private var visible = false

    /// Creates a placeholder that appears after the message delay.
    public init(message: String) { self.message = message }

    public var body: some View {
        Group {
            if visible { LensPlaceholder(message: message) } else { Color.clear }
        }
        .task(id: message) {
            visible = false
            try? await Task.sleep(for: LensZeroState.messageDelay)
            if !Task.isCancelled { visible = true }
        }
    }
}

/// The small quiet pill that says an older result is still on screen.
struct UpdatingPill: View {
    var body: some View {
        Text(LensZeroState.updatingText).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Theme.surfaceRaised))
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(10)
            .allowsHitTesting(false)
    }
}

/// A message shown from a display, delayed when it is a waiting message.
struct LensMessage: View {
    let message: String
    let delayed: Bool

    var body: some View {
        if delayed { DelayedPlaceholder(message: message) } else { LensPlaceholder(message: message) }
    }
}

/// Wraps a lens: shows its content, a message, or the content with the "Updating…" pill, as the workspace readiness says.
public struct LensGate<Content: View>: View {
    let workspace: Workspace
    let kind: LensKind
    let content: () -> Content

    /// Creates a gate for one lens.
    public init(workspace: Workspace, kind: LensKind, @ViewBuilder content: @escaping () -> Content) {
        self.workspace = workspace
        self.kind = kind
        self.content = content
    }

    public var body: some View {
        switch LensZeroState.display(workspace.readiness(for: kind), kind: kind, hasQuery: LensZeroState.hasQuery(workspace.queryText)) {
        case .content(let updating):
            content().overlay(alignment: .topTrailing) { if updating { UpdatingPill() } }
        case .message(let text, let delayed):
            LensMessage(message: text, delayed: delayed).background(Theme.background)
        }
    }
}

/// Draws the zero-state message or pill over a canvas lens, without removing the canvas.
public struct CanvasZeroOverlay: View {
    let workspace: Workspace
    let kind: LensKind

    /// Creates the overlay for one canvas lens.
    public init(workspace: Workspace, kind: LensKind) {
        self.workspace = workspace
        self.kind = kind
    }

    public var body: some View {
        switch LensZeroState.display(workspace.readiness(for: kind), kind: kind, hasQuery: LensZeroState.hasQuery(workspace.queryText)) {
        case .content(let updating):
            if updating { UpdatingPill().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing) }
        case .message(let text, let delayed):
            LensMessage(message: text, delayed: delayed).allowsHitTesting(false)
        }
    }
}
