import Foundation
import os

/// iOS ends an app that uses too much memory, without a word to it or to the user.
enum AppMemory {
    /// What counts towards the limit, in bytes
    static var used: Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    /// Something like "310 MB of 2.1 GB"
    static var description: String {
        let sizes = [used, used + Int64(os_proc_available_memory())]
            .map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory) }
        return "\(sizes[0]) of \(sizes[1])"
    }
}
