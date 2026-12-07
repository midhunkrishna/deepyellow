import DYCore
import Foundation

/// The words for the notice about folders the scan could not read.
enum ScanNoticeText {
    /// The notice for the given counts, or nil when every folder was read.
    ///
    /// It names how many folders failed and splits them by reason. Full Disk Access is offered only for folders that
    /// macOS privacy settings block and only when access isn't already granted.
    static func unreadable(privacy: Int, permissions: Int, other: Int, fullDiskAccessGranted: Bool) -> String? {
        let total = privacy + permissions + other
        guard total > 0 else { return nil }
        var sentences = ["Partial: \(Format.count(total)) \(total == 1 ? "folder" : "folders") could not be read."]
        if permissions > 0 {
            let tail = permissions == total ? " No setting changes that." : ""
            sentences.append("\(subject(permissions, of: total)) owned by the system or another user.\(tail)")
        }
        if privacy > 0 {
            if fullDiskAccessGranted {
                sentences.append("\(subject(privacy, of: total)) protected by macOS itself, even with Full Disk Access. No setting changes that.")
            } else {
                let pronoun = privacy == 1 ? "it" : "them"
                sentences.append("\(subject(privacy, of: total)) blocked by macOS privacy settings; Full Disk Access lets DeepYellow read \(pronoun).")
            }
        }
        if other > 0 { sentences.append("\(subject(other, of: total)) unreadable for another reason.") }
        return sentences.joined(separator: " ")
    }

    /// Whether the notice should offer the Full Disk Access settings, which only helps with privacy-blocked folders.
    static func offersFullDiskAccess(privacy: Int, fullDiskAccessGranted: Bool) -> Bool { privacy > 0 && !fullDiskAccessGranted }

    /// The Ledger row label for privacy-blocked folders.
    static func privacyRowLabel(fullDiskAccessGranted: Bool) -> String {
        fullDiskAccessGranted ? "Protected by macOS itself" : "Blocked by macOS privacy settings"
    }

    /// The subject and verb for `count` of `total` folders: "It is", "All 6 are", "1 is" or "160 are".
    private static func subject(_ count: Int, of total: Int) -> String {
        if total == 1 { return "It is" }
        if count == total { return "All \(Format.count(count)) are" }
        return "\(Format.count(count)) \(count == 1 ? "is" : "are")"
    }
}
