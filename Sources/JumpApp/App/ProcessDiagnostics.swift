import Darwin
import Foundation
import Security

enum ProcessDiagnostics {
    /// Returns unused freed malloc pages to the OS after tearing down Settings or heavy views.
    static func reclaimIdleMemory(after delay: TimeInterval = 0.35) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    static func currentPhysicalFootprintMB() -> Double {
        let info = taskVMInfo()
        return Double(info.phys_footprint) / (1024 * 1024)
    }

    static func peakPhysicalFootprintMB() -> Double {
        let info = taskVMInfo()
        return Double(info.ledger_phys_footprint_peak) / (1024 * 1024)
    }

    private static func taskVMInfo() -> task_vm_info_data_t {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return task_vm_info_data_t() }
        return info
    }

    static func signingSummary() -> String {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess,
              let code
        else {
            return "Code signing: unavailable"
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode
        else {
            return "Code signing: unavailable"
        }

        var signingInfoCF: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfoCF) == errSecSuccess,
              let signingInfo = signingInfoCF as? [String: Any]
        else {
            return "Code signing: no signing information"
        }

        if let flags = signingInfo[kSecCodeInfoFlags as String] as? UInt32,
           flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        {
            return "Code signing: ad hoc"
        }

        var parts: [String] = []
        if let teamID = signingInfo[kSecCodeInfoTeamIdentifier as String] as? String, !teamID.isEmpty {
            parts.append("Team ID \(teamID)")
        }
        if let certs = signingInfo[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certs.first
        {
            if let summary = SecCertificateCopySubjectSummary(leaf) as String?, !summary.isEmpty {
                parts.append(summary)
            }
        }
        if parts.isEmpty {
            return "Code signing: signed (details unavailable)"
        }
        return "Code signing: " + parts.joined(separator: " • ")
    }
}