import Foundation
import IOKit
import IOKit.storage

/// What kind of drive a disk is on, as far as the Mac can tell.
public enum DriveKind: Sendable, Equatable, CaseIterable {
    case `internal`, nvme, ssd, hardDisk, stick, card, disc, image

    /// What the system says about a drive.
    struct Facts {
        /// How it is connected, such as "USB" or "PCI-Express".
        var connection = ""
        var isInternal = false
        /// "Solid State", "Rotational" or nothing. Many USB drives don't say.
        var medium: String?
        var isRemovable = false
        var isDisc = false
        var product = ""
        var usbVendor = 0, usbProduct = 0
    }

    /// Asks the system's list of devices, never the drive itself, so a sleeping disk stays asleep.
    public static func of(_ disk: URL) -> DriveKind? {
        var info = statfs()
        guard statfs(disk.path(percentEncoded: false), &info) == 0 else { return nil }
        let device = withUnsafePointer(to: &info.f_mntfromname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
        guard device.hasPrefix("/dev/"), let query = IOBSDNameMatching(kIOMainPortDefault, 0, String(device.dropFirst(5))) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, query)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        // The nearest answer on the way from the volume up to the device.
        func find<T>(_ key: String, _: T.Type) -> T? {
            IORegistryEntrySearchCFProperty(media, kIOServicePlane, key as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? T
        }
        guard let connection = find("Protocol Characteristics", [String: Any].self) else { return nil }
        let hardware = find("Device Characteristics", [String: Any].self) ?? [:]
        return of(Facts(
            connection: connection["Physical Interconnect"] as? String ?? "",
            isInternal: connection["Physical Interconnect Location"] as? String == "Internal",
            medium: hardware["Medium Type"] as? String,
            isRemovable: find("Removable", Bool.self) ?? false,
            isDisc: ["IOCDMedia", "IODVDMedia", "IOBDMedia"].contains { (name: String) in IOObjectConformsTo(media, name) != 0 },
            product: [hardware["Vendor Name"], hardware["Product Name"], find("USB Product Name", String.self)].compactMap { $0 as? String }.joined(separator: " "),
            usbVendor: find("idVendor", Int.self) ?? 0, usbProduct: find("idProduct", Int.self) ?? 0
        ))
    }

    /// Chips that connect NVMe drives over USB. The drive behind them only says "solid state".
    private static let nvmeChips: [Int: Set<Int>] = [
        0x0bda: [0x9210, 0x9220], // Realtek
        0x152d: [0x0583, 0x0586], // JMicron
        0x174c: [0x2362, 0x2364], // ASMedia
    ]

    static func of(_ facts: Facts) -> DriveKind {
        if facts.connection == "Virtual Interface" { return .image }
        if facts.isDisc { return .disc }
        if facts.connection == "Secure Digital" { return .card }
        if facts.medium == "Rotational" { return .hardDisk }
        if facts.isInternal { return .internal }
        if facts.isRemovable { return .stick }
        if facts.connection.hasPrefix("PCI") || facts.product.localizedCaseInsensitiveContains("nvme") || nvmeChips[facts.usbVendor]?.contains(facts.usbProduct) == true { return .nvme }
        if facts.medium == "Solid State" || facts.product.localizedCaseInsensitiveContains("ssd") { return .ssd }
        // Drives that keep quiet about what they are made of are nearly always hard disks.
        return .hardDisk
    }
}
