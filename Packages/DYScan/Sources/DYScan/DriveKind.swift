import Darwin
import Foundation
import IOKit

/// Decides how many files may be read at once on the drive that holds a path.
public enum DriveKind {
    /// Readers on a rotational disk, where parallel reads cause seeking.
    public static let rotationalReaders = 1
    /// Readers on solid state storage.
    public static let solidStateReaders = 8
    /// Readers when the drive type cannot be determined.
    public static let unknownReaders = 2

    /// The reader count for the volume holding `path`: 1 rotational, 8 solid state, 2 when unknown.
    public static func readerCount(forPath path: String) -> Int {
        switch isSolidState(path: path) {
        case .some(true): return solidStateReaders
        case .some(false): return rotationalReaders
        case .none: return unknownReaders
        }
    }

    /// Whether the storage under `path` reports a solid state medium, or nil when the registry says nothing.
    public static func isSolidState(path: String) -> Bool? {
        guard let device = bsdName(ofVolumeAt: path) else { return nil }
        return mediumIsSolidState(bsdName: device)
    }

    /// The BSD disk name (for example `disk3s1`) of the volume holding `path`.
    static func bsdName(ofVolumeAt path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        let source = withUnsafePointer(to: &fs.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard source.hasPrefix("/dev/") else { return nil }
        return String(source.dropFirst("/dev/".count))
    }

    /// Looks for a "Medium Type" in the device characteristics of the disk or any of its parents in the I/O registry.
    private static func mediumIsSolidState(bsdName: String) -> Bool? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let found = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault, options),
              let characteristics = found as? [String: Any], let medium = characteristics["Medium Type"] as? String else { return nil }
        if medium == "Solid State" { return true }
        if medium == "Rotational" { return false }
        return nil
    }
}
