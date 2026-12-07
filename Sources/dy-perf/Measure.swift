import Darwin
import Foundation

/// Times `body` in milliseconds.
func milliseconds(_ body: () -> Void) -> Double {
    let started = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
}

/// The best (lowest) time of `repeats` runs of `body`, in milliseconds.
func bestMilliseconds(repeats: Int, _ body: () -> Void) -> Double {
    (0..<repeats).map { _ in milliseconds(body) }.min() ?? 0
}

/// Resident memory of this process right now, in bytes.
func residentBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
}

/// Peak resident memory of this process so far, in bytes.
func peakResidentBytes() -> UInt64 {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return UInt64(usage.ru_maxrss)
}
