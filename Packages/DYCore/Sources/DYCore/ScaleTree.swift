import Foundation

/// The shape of a large synthetic tree used for performance measurements.
public struct ScaleTreeShape: Sendable, Equatable {
    /// Number of file nodes; directories are extra.
    public var files: Int
    /// The same shape and seed give the same tree, byte for byte.
    public var seed: UInt64
    /// Files placed directly in the single widest folder.
    public var widestFolderFiles: Int
    /// Share of files flagged `.mayShareBlocks`, from 0 to 1.
    public var cloneShare: Double
    /// Depth of the deepest file below the root.
    public var maxDepth: Int

    /// Creates a shape; the widest folder defaults to one twentieth of the files.
    public init(files: Int, seed: UInt64 = 7, widestFolderFiles: Int? = nil, cloneShare: Double = 0.02, maxDepth: Int = 14) {
        self.files = files
        self.seed = seed
        self.widestFolderFiles = widestFolderFiles ?? max(1, files / 20)
        self.cloneShare = cloneShare
        self.maxDepth = maxDepth
    }
}

/// Builds large synthetic trees with many small files, for benchmarks and budget tests.
public enum ScaleTree {
    /// Returns a deterministic tree for the shape: log-normal file sizes with a median near 4 KB, heavy-tailed folder
    /// widths, one widest folder, and the folders a developer's Mac has (caches, DerivedData, `node_modules`, `.git`).
    public static func make(_ shape: ScaleTreeShape, rootPath: String = "/") -> FileTree {
        var generator = ScaleGenerator(shape: shape, rootPath: rootPath)
        generator.populate()
        return generator.builder.freeze(meta: ScanMeta(rootPath: rootPath, scannedAt: Date(timeIntervalSince1970: TimeInterval(SyntheticTree.referenceNow))))
    }
}

/// A folder under construction: its node and its depth below the root.
private struct ScaleFolder {
    var id: NodeID
    var depth: Int
}

/// A file extension with the kind it classifies as and its relative frequency.
private struct ScaleExtension {
    var bytes: [UInt8]
    var kind: FileKind
}

/// One region of the tree: where its folders grow, which extensions its files carry, and how large they run.
private struct ScaleZone {
    var weight: Int
    var growable: [ScaleFolder]
    var extensions: [ScaleExtension]
    var cumulativeExtensionWeights: [Int]
    var sizeScale: Double
    var hexNames: Bool
    var fileFlags: NodeFlags
    var folderFlags: NodeFlags
    var nestedModules: Bool
}

/// A small deterministic random generator.
private struct ScaleRandom {
    var state: UInt64

    /// Returns the next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Returns a uniform value in [0, 1).
    mutating func unit() -> Double { Double(next() >> 11) / 9_007_199_254_740_992 }

    /// Returns a uniform integer in 0..<bound.
    mutating func below(_ bound: Int) -> Int { bound <= 1 ? 0 : Int(next() % UInt64(bound)) }

    /// Returns a standard normal value by the Box-Muller transform.
    mutating func gaussian() -> Double {
        let radius = (-2 * log(max(unit(), 1e-300))).squareRoot()
        return radius * cos(2 * Double.pi * unit())
    }
}

/// Fills a `TreeBuilder` according to a `ScaleTreeShape`, writing file names into one reused buffer.
private struct ScaleGenerator {
    let builder: TreeBuilder
    let shape: ScaleTreeShape
    var random: ScaleRandom
    var zones: [ScaleZone] = []
    var cumulativeZoneWeights: [Int] = []
    let folderLimit: Int
    let widthCap: Int
    let nameBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
    var folderCounter = 0
    var remaining: Int

    static let words: [[UInt8]] = [
        "index", "main", "util", "config", "module", "render", "cache", "session", "buffer", "image", "thumb", "data",
        "layout", "parser", "token", "report", "frame", "audio", "video", "sync", "queue", "model", "schema", "route",
        "handler", "client", "server", "store", "state", "theme", "icon", "font", "asset", "log", "trace", "event",
        "plugin", "driver", "kernel", "shader", "mesh", "tile", "chunk", "blob", "patch", "diff", "build", "link",
    ].map { Array($0.utf8) }
    static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
    static let tenYearsInDays = 3_650
    static let blockSize: UInt64 = 4_096
    static let maxFileBytes = 40_000_000_000.0
    static let sizeSigma = 2.6
    static let hardlinkShare = 0.005
    static let cloneDuplicateShare = 0.3
    static let heavyShare = 0.0005

    /// Creates a generator with capacity reserved for the whole tree.
    init(shape: ScaleTreeShape, rootPath: String) {
        self.shape = shape
        random = ScaleRandom(state: shape.seed)
        folderLimit = max(shape.maxDepth - 1, 0)
        widthCap = max(1, shape.widestFolderFiles - 1)
        remaining = shape.files
        builder = TreeBuilder(rootPath: rootPath, reserving: shape.files + shape.files / 15 + 4_096)
    }

    /// Builds the skeleton, the deepest chain and the widest folder, then fills the rest in heavy-tailed folders.
    mutating func populate() {
        defer { nameBuffer.deallocate() }
        buildZones()
        placeDeepestChain()
        placeWidestFolder()
        fillRemaining()
    }

    // MARK: Skeleton

    /// Creates the zones and the named folders a developer's disk has, so rules and ignores have things to match.
    mutating func buildZones() {
        let root = ScaleFolder(id: 0, depth: 0)
        let users = skeleton(root, "Users"), home = skeleton(users, "demo")
        let library = skeleton(home, "Library"), developer = skeleton(home, "Developer")
        let projects = ["storefront", "old-mobile-app", "data-pipeline", "portfolio-2021", "ml-experiments", "rust-engine"].map { skeleton(developer, $0) }
        let caches = ["com.apple.Safari", "com.spotify.client", "Homebrew", "pip", "go-build", "com.google.Chrome"].map { skeleton(skeleton(library, "Caches"), $0) }
        let derivedParent = skeleton(skeleton(skeleton(library, "Developer"), "Xcode"), "DerivedData")
        let photos = skeleton(home, "Pictures")
        let applications = skeleton(root, "Applications")
        let system = skeleton(skeleton(root, "System", flags: .restricted), "Library", flags: .restricted)
        let documents = ["Documents", "Downloads", "Movies", "Music"].map { skeleton(home, $0) }

        addZone(30, caches, "bin:6 cache:4 json:3 db:2 tmp:2 plist:1 dat:2", scale: 1, hex: true)
        addZone(10, ["Storefront-abcxyz", "OldMobile-qrstuv", "Tools-hjklmn"].map { skeleton(derivedParent, $0) }, "o:8 d:6 swiftmodule:2 swiftdeps:3 json:2 hmap:1 a:1", scale: 1)
        addZone(28, projects.map { skeleton($0, "node_modules") }, "js:10 json:4 md:3 ts:3 map:2 txt:1 yml:1 LICENSE:1", scale: 1, nested: true)
        addZone(8, projects.map { skeleton(skeleton($0, ".git"), "objects") }, "pack:1 idx:1 sample:1 :12", scale: 1, hex: true)
        addZone(8, [skeleton(skeleton(projects[5], "target"), "debug"), skeleton(projects[0], "build"), skeleton(projects[1], "build")], "rlib:4 rmeta:3 o:5 d:4 a:1 so:1", scale: 3)
        addZone(3, [skeleton(skeleton(photos, "Photos Library.photoslibrary", package: true), "originals"), skeleton(photos, "Shoots")], "heic:5 jpg:5 png:3 arw:2 mov:1", scale: 300)
        addZone(5, ["Xcode", "Final Cut Pro", "Docker", "Figma", "Spotify"].map { skeleton(skeleton(applications, "\($0).app", package: true), "Contents") }, "dylib:3 png:6 plist:2 nib:1 strings:3 car:1 swiftmodule:1", scale: 4)
        addZone(2, [system], "dylib:3 plist:3 framework:1 strings:2 nib:1", scale: 2, fileFlags: .restricted, folderFlags: .restricted)
        addZone(3, [skeleton(root, "Library")], "plist:5 dylib:2 dat:2 log:2 pkg:1", scale: 2)
        addZone(11, documents + projects.map { skeleton($0, "src") }, "md:3 txt:3 pdf:2 ts:3 swift:3 py:2 go:1 rs:1 c:1 h:1 docx:1 mp3:1", scale: 2)
    }

    /// Adds a zone from a space-separated "extension:weight" list; an empty extension means no extension.
    mutating func addZone(_ weight: Int, _ roots: [ScaleFolder], _ extensionSpec: String, scale: Double, hex: Bool = false,
                          nested: Bool = false, fileFlags: NodeFlags = [], folderFlags: NodeFlags = []) {
        var extensions: [ScaleExtension] = [], cumulative: [Int] = [], total = 0
        for item in extensionSpec.split(separator: " ") {
            let parts = item.split(separator: ":", omittingEmptySubsequences: false)
            let ext = String(parts[0]), itemWeight = Int(parts[1]) ?? 1
            let name = ext.isEmpty ? "file" : "file.\(ext)"
            total += itemWeight
            cumulative.append(total)
            extensions.append(ScaleExtension(bytes: Array((ext.isEmpty ? "" : ".\(ext)").utf8), kind: FileKindClassifier.classify(name)))
        }
        let growable = roots.filter { $0.depth < folderLimit }
        zones.append(ScaleZone(weight: weight, growable: growable.isEmpty ? roots : growable, extensions: extensions,
                               cumulativeExtensionWeights: cumulative, sizeScale: scale, hexNames: hex, fileFlags: fileFlags,
                               folderFlags: folderFlags, nestedModules: nested))
        cumulativeZoneWeights.append((cumulativeZoneWeights.last ?? 0) + weight)
    }

    /// Adds a named folder under `parent`, or returns `parent` itself when that would pass the depth limit.
    mutating func skeleton(_ parent: ScaleFolder, _ name: String, package: Bool = false, flags: NodeFlags = []) -> ScaleFolder {
        guard parent.depth < folderLimit else { return parent }
        return makeFolder(parent, name: name, flags: flags.union(package ? [.package] : []))
    }

    /// Adds a directory node and returns it with its depth.
    mutating func makeFolder(_ parent: ScaleFolder, name: String, flags: NodeFlags) -> ScaleFolder {
        let day = random.below(Self.tenYearsInDays)
        let stamp = SyntheticTree.referenceNow - Int32(day * 86_400)
        let record = NodeRecord(allocated: Self.blockSize, logical: Self.blockSize, modified: stamp, accessed: stamp,
                                flags: flags.union(.directory), kind: .other, inode: random.next())
        let id = builder.add(parent: parent.id, name: name, record: record)
        return ScaleFolder(id: id, depth: parent.depth + 1)
    }

    /// Makes a chain of folders so the deepest file sits exactly `maxDepth` below the root, with one file at its end.
    mutating func placeDeepestChain() {
        guard remaining > 0 else { return }
        var folder = zones[2].growable.first ?? ScaleFolder(id: 0, depth: 0)
        while folder.depth < folderLimit { folder = makeFolder(folder, name: "nested-\(folder.depth)", flags: []) }
        fill(folder, count: 1, zone: 2)
        remaining -= 1
    }

    /// Fills the single widest folder, which sits among the caches.
    mutating func placeWidestFolder() {
        let count = min(shape.widestFolderFiles, remaining)
        guard count > 0 else { return }
        let parent = zones[0].growable[0]
        let folder = parent.depth < folderLimit ? makeFolder(parent, name: "com.example.bulk-cache", flags: []) : parent
        fill(folder, count: count, zone: 0)
        remaining -= count
    }

    // MARK: Bulk

    /// Creates folders of heavy-tailed width, picking a zone for each, until every file is placed.
    mutating func fillRemaining() {
        while remaining > 0 {
            let zoneIndex = pickZone()
            let count = min(drawWidth(), remaining)
            let folder = newFolder(in: zoneIndex)
            fill(folder, count: count, zone: zoneIndex)
            remaining -= count
        }
    }

    /// Picks a zone in proportion to its weight.
    mutating func pickZone() -> Int {
        let target = random.below(cumulativeZoneWeights.last ?? 1)
        return cumulativeZoneWeights.firstIndex { target < $0 } ?? 0
    }

    /// Draws a folder width: most hold under 30 files, some hundreds, a few thousands.
    mutating func drawWidth() -> Int {
        let roll = random.unit()
        let width: Int
        if roll < 0.90 { width = 1 + random.below(25) }
        else if roll < 0.995 { width = 30 + Int(Double(random.below(1_000)) * random.unit()) }
        else { width = 1_000 + random.below(4_000) }
        return min(width, widthCap)
    }

    /// Adds a folder under an existing growable folder of the zone, often the newest so chains run deep.
    mutating func newFolder(in zoneIndex: Int) -> ScaleFolder {
        let list = zones[zoneIndex].growable
        let parent = random.below(10) < 4 ? list[list.count - 1] : list[random.below(list.count)]
        guard parent.depth < folderLimit else { return parent }
        folderCounter += 1
        let words = Self.words
        let nested = zones[zoneIndex].nestedModules && random.below(10) == 0
        let name = nested ? "node_modules" : "\(String(decoding: words[random.below(words.count)], as: UTF8.self))-\(folderCounter)"
        let folder = makeFolder(parent, name: name, flags: zones[zoneIndex].folderFlags)
        if folder.depth < folderLimit { zones[zoneIndex].growable.append(folder) }
        return folder
    }

    /// Adds `count` files to `folder`, then rolls their totals up the ancestors once.
    mutating func fill(_ folder: ScaleFolder, count: Int, zone zoneIndex: Int) {
        let zone = zones[zoneIndex]
        let baseDay = random.below(Self.tenYearsInDays)
        var allocatedSum: UInt64 = 0, logicalSum: UInt64 = 0, privateSum: UInt64 = 0
        var lastInode = random.next()
        for index in 0..<count {
            let length = writeName(zone: zone, index: index)
            let extensionChoice = pickExtension(zone)
            let nameLength = length + appendExtension(extensionChoice, at: length)
            let logical = drawSize(scale: zone.sizeScale)
            var allocated = (logical + Self.blockSize - 1) / Self.blockSize * Self.blockSize
            var flags = zone.fileFlags
            if random.unit() < shape.cloneShare {
                flags.insert(.mayShareBlocks)
                if random.unit() < Self.cloneDuplicateShare { flags.insert(.cloneDuplicate); allocated = 0 }
            } else if random.unit() < Self.hardlinkShare {
                flags.insert(.hardlinkDuplicate); allocated = 0
            }
            let inode = flags.contains(.hardlinkDuplicate) ? lastInode : random.next()
            lastInode = inode
            let modified = drawModified(baseDay: baseDay)
            let accessed = min(SyntheticTree.referenceNow, modified + Int32(random.below(90 * 86_400)))
            let privateBytes = allocated
            let record = NodeRecord(allocated: allocated, logical: logical, privateBytes: privateBytes, modified: modified,
                                    accessed: accessed, flags: flags, kind: extensionChoice.kind, inode: inode)
            builder.add(parent: folder.id, name: UnsafeBufferPointer(start: nameBuffer, count: nameLength), record: record, rollup: false)
            allocatedSum &+= allocated; logicalSum &+= logical; privateSum &+= privateBytes
        }
        builder.applyRollup(from: folder.id, allocated: allocatedSum, logical: logicalSum, privateBytes: privateSum, files: UInt32(count))
    }

    /// Draws a modified time: most files share their folder's day, some drift a little, a few are anywhere in ten years.
    mutating func drawModified(baseDay: Int) -> Int32 {
        let roll = random.below(100)
        let day: Int
        if roll < 65 { return SyntheticTree.referenceNow - Int32(baseDay * 86_400) }
        else if roll < 90 { day = min(max(baseDay + random.below(61) - 30, 0), Self.tenYearsInDays) }
        else { day = random.below(Self.tenYearsInDays) }
        return SyntheticTree.referenceNow - Int32(day * 86_400) - Int32(random.below(86_400))
    }

    /// Draws a log-normal size with a median near 4 KB times the zone scale, rarely much larger, capped at 40 GB.
    mutating func drawSize(scale: Double) -> UInt64 {
        var median = 4_096.0 * scale
        if random.unit() < Self.heavyShare { median *= 1_000 }
        let value = exp(log(median) + Self.sizeSigma * random.gaussian())
        return UInt64(min(max(value, 1), Self.maxFileBytes))
    }

    /// Picks a file extension by weight.
    mutating func pickExtension(_ zone: ScaleZone) -> ScaleExtension {
        let target = random.below(zone.cumulativeExtensionWeights.last ?? 1)
        return zone.extensions[zone.cumulativeExtensionWeights.firstIndex { target < $0 } ?? 0]
    }

    /// Writes a name stem into the buffer, either a word with the file's index or a hex digest, and returns its length.
    mutating func writeName(zone: ScaleZone, index: Int) -> Int {
        var length = 0
        if zone.hexNames {
            let digits = 8 + random.below(33)
            for _ in 0..<digits { nameBuffer[length] = Self.hexDigits[random.below(16)]; length += 1 }
            return length
        }
        let word = Self.words[random.below(Self.words.count)]
        for byte in word { nameBuffer[length] = byte; length += 1 }
        nameBuffer[length] = UInt8(ascii: "-"); length += 1
        return length + writeDecimal(index, at: length)
    }

    /// Writes `value` in decimal at `offset` of the buffer and returns the digits written.
    func writeDecimal(_ value: Int, at offset: Int) -> Int {
        var digits = 1, probe = value
        while probe >= 10 { probe /= 10; digits += 1 }
        var rest = value
        for position in stride(from: digits - 1, through: 0, by: -1) {
            nameBuffer[offset + position] = UInt8(ascii: "0") + UInt8(rest % 10)
            rest /= 10
        }
        return digits
    }

    /// Appends the extension bytes at `offset` and returns how many were written.
    func appendExtension(_ choice: ScaleExtension, at offset: Int) -> Int {
        for (position, byte) in choice.bytes.enumerated() { nameBuffer[offset + position] = byte }
        return choice.bytes.count
    }
}
