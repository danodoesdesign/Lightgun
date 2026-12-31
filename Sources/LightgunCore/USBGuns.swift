import Foundation
import IOKit

/// Where a device sits on the USB bus. Each hub level adds one hex digit.
public struct USBLocation: Hashable, Sendable, CustomStringConvertible {
    public let raw: UInt32
    public init(_ raw: UInt32) { self.raw = raw }

    /// The hub this device is plugged into: the same location without its last non-zero digit.
    public var hub: USBLocation {
        for shift in stride(from: 0, to: 24, by: 4) where (raw >> UInt32(shift)) & 0xF != 0 {
            return USBLocation(raw & ~(0xF << UInt32(shift)))
        }
        return self
    }
    public var description: String { String(format: "0x%08x", raw) }
}

public struct USBDevice: Hashable, Sendable {
    public var location: USBLocation
    public var vendor: Int
    public var product: Int
    public var name: String
    public var port: String?
    /// Different every time something is plugged in, even the same gun in the same port.
    public var plugIn: UInt64 = 0

    public init(location: USBLocation, vendor: Int, product: Int, name: String, port: String? = nil) {
        self.location = location; self.vendor = vendor; self.product = product; self.name = name; self.port = port
    }

    /// 16c0 is shared by many hobby devices, so the name has to match too.
    public var isGun: Bool {
        vendor == 0x16C0 && [0x0F01, 0x0F02, 0x0F38, 0x0F39].contains(product) && name.hasPrefix("SindenLightgun")
    }
    /// New boards turn up with new IDs, so Sinden's own camera names count too.
    public var isGunCamera: Bool {
        name.hasPrefix("SindenCam") || (vendor == 0x16D0 && product == 0x1098) ||
        (vendor == 0x32E4 && product == 0x9210) || (vendor == 0x05A3 && product == 0x9210) || (vendor == 0x16D0 && product == 0x0109)
    }
    /// The ID macOS gives this device as a camera.
    public var cameraID: String { "0x" + String(location.raw, radix: 16) + String(format: "%04x%04x", vendor, product) }
}

public struct FoundGun: Hashable, Sendable {
    public var gun: USBDevice
    public var port: String
    public var camera: USBDevice?
}

public enum GunFinder {
    /// Pairs guns with cameras by hub only. Two guns can have identical names and serial numbers.
    public static func guns(in devices: [USBDevice]) -> [FoundGun] {
        devices.filter(\.isGun).compactMap { gun in
            guard let port = gun.port else { return nil }   // the serial port appears a moment after the gun
            let camera = devices.first { $0.isGunCamera && $0.location.hub == gun.location.hub }
            return FoundGun(gun: gun, port: port, camera: camera)
        }.sorted { $0.gun.location.raw < $1.gun.location.raw }
    }

    /// Which open guns are gone, given what's plugged in now. A gun swapped or replugged in the same port counts as gone.
    public static func gone(open: [USBLocation: UInt64], now found: [FoundGun]) -> Set<USBLocation> {
        let here = Dictionary(uniqueKeysWithValues: found.map { ($0.gun.location, $0.gun.plugIn) })
        return Set(open.filter { here[$0.key] != $0.value }.keys)
    }

    public static func scan() -> [USBDevice] {
        var all: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &all) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(all) }
        var found: [USBDevice] = []
        while case let entry = IOIteratorNext(all), entry != 0 {
            defer { IOObjectRelease(entry) }
            func value(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let vendor = value("idVendor") as? Int, let product = value("idProduct") as? Int,
                  let location = (value("locationID") as? NSNumber)?.uint32Value else { continue }
            var device = USBDevice(location: USBLocation(location), vendor: vendor, product: product,
                                   name: value("USB Product Name") as? String ?? "")
            IORegistryEntryGetRegistryEntryID(entry, &device.plugIn)
            if device.isGun {
                device.port = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, "IOCalloutDevice" as CFString,
                                                              kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively)) as? String
            }
            found.append(device)
        }
        return found
    }
}

/// Calls back whenever any USB device or serial port comes or goes.
public final class USBWatcher {
    private let port: IONotificationPortRef
    private var iterators: [io_iterator_t] = []
    private let onChange: () -> Void

    public init?(queue: DispatchQueue = .main, onChange: @escaping () -> Void) {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port; self.onChange = onChange
        IONotificationPortSetDispatchQueue(port, queue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            USBWatcher.drain(iterator)
            Unmanaged<USBWatcher>.fromOpaque(context!).takeUnretainedValue().onChange()
        }
        for service in ["IOUSBHostDevice", "IOSerialBSDClient"] {
            for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                if IOServiceAddMatchingNotification(port, kind, IOServiceMatching(service), callback, me, &iterator) == KERN_SUCCESS {
                    Self.drain(iterator)   // arms it
                    iterators.append(iterator)
                }
            }
        }
    }
    private static func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
    }
    deinit {
        iterators.forEach { IOObjectRelease($0) }
        IONotificationPortDestroy(port)
    }
}
