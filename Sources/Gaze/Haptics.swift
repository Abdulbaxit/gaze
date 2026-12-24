import Foundation
import IOKit

/// Taps on the trackpad's Taptic Engine, like the iPhone's Face ID feedback. You feel them with a
/// finger on the trackpad, and hear a soft tick otherwise. Uses MultitouchSupport's actuator, as
/// Barkley does (after HapticKey); if the private functions are missing it stays silent.
final class Haptics {
    static let shared = Haptics()

    private typealias Create = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias OpenClose = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private let create: Create?
    private let open: OpenClose?
    private let close: OpenClose?
    private let actuate: Actuate?
    private var actuator: CFTypeRef?

    // MultitouchSupport's built-in actuation IDs.
    private let light: Int32 = 3
    private let medium: Int32 = 4
    private let strong: Int32 = 6

    private init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
        func load<T>(_ name: String, _: T.Type) -> T? {
            guard let handle, let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: T.self)
        }
        create = load("MTActuatorCreateFromDeviceID", Create.self)
        open = load("MTActuatorOpen", OpenClose.self)
        close = load("MTActuatorClose", OpenClose.self)
        actuate = load("MTActuatorActuate", Actuate.self)
        actuator = findActuator()
    }

    /// The soft and firm taps for your chosen strength.
    private var levels: (soft: Int32, firm: Int32) {
        switch Settings.hapticStrength {
        case .gentle: (light, medium)
        case .normal: (medium, strong)
        case .strong: (strong, strong)
        }
    }

    /// A face came into view.
    func noticed() { play([(0, Settings.hapticStrength == .strong ? medium : light)]) }

    /// Recognized: a quick double tap, the second firmer.
    func success() { play([(0, levels.soft), (0.11, levels.firm)]) }

    /// Not recognized: three firm taps, in time with the head shake.
    func error() { play([(0, levels.firm), (0.09, levels.firm), (0.18, levels.firm)]) }

    private func play(_ taps: [(TimeInterval, Int32)]) {
        guard Settings.haptics else { return }
        for (delay, actuation) in taps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.fire(actuation) }
        }
    }

    /// HapticKey passes 2.0 as the last value; with 0 the click is noticeably weaker.
    private func fire(_ actuation: Int32) {
        guard let actuator, let open, let actuate, let close else { return }
        guard open(actuator) == KERN_SUCCESS else {
            self.actuator = findActuator()
            return
        }
        _ = actuate(actuator, actuation, 0, 0, 2.0)
        _ = close(actuator)
    }

    /// Every AppleMultitouchDevice has a "Multitouch ID"; the trackpad's is the one whose actuator
    /// opens (the Touch Bar's digitiser has none).
    private func findActuator() -> CFTypeRef? {
        guard let create, let open, let close else { return nil }
        for id in Self.multitouchIDs() {
            guard let actuator = create(id)?.takeRetainedValue() else { continue }
            if open(actuator) == KERN_SUCCESS {
                _ = close(actuator)
                return actuator
            }
        }
        return nil
    }

    private static func multitouchIDs() -> [UInt64] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iterator)
                == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var ids: [UInt64] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let value = IORegistryEntryCreateCFProperty(service, "Multitouch ID" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber {
                ids.append(value.uint64Value)
            }
        }
        return ids
    }
}
