import Foundation
@testable import CoveCore
import Testing

struct DriveKindTests {
    @Test func recognisesDrives() {
        #expect(DriveKind.of(.init(connection: "Apple Fabric", isInternal: true, medium: "Solid State")) == .internal)
        #expect(DriveKind.of(.init(connection: "SATA", isInternal: true, medium: "Rotational")) == .hardDisk)
        #expect(DriveKind.of(.init(connection: "PCI-Express", medium: "Solid State")) == .nvme)
        // The same words from the drive, told apart by the chip in the case.
        #expect(DriveKind.of(.init(connection: "USB", medium: "Solid State", usbVendor: 0x0bda, usbProduct: 0x9210)) == .nvme)
        #expect(DriveKind.of(.init(connection: "USB", medium: "Solid State", usbVendor: 0x174c, usbProduct: 0x55aa)) == .ssd)
        #expect(DriveKind.of(.init(connection: "USB", product: "TOSHIBA External USB 3.0")) == .hardDisk)
        #expect(DriveKind.of(.init(connection: "USB", product: "Samsung Portable SSD T5")) == .ssd)
        #expect(DriveKind.of(.init(connection: "USB", isRemovable: true)) == .stick)
        #expect(DriveKind.of(.init(connection: "Secure Digital", isRemovable: true)) == .card)
        #expect(DriveKind.of(.init(connection: "Virtual Interface")) == .image)
    }

    @Test func readsTheStartDisk() { #expect(DriveKind.of(URL(filePath: "/")) != nil) }
}
