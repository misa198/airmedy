import Foundation
import UIKit

/// The name shown to the desktop when pairing.
///
/// Since iOS 16, `UIDevice.name` returns only the generic model ("iPhone") unless the app holds
/// the `com.apple.developer.device-information.user-assigned-device-name` entitlement. Without
/// it, the marketing model name ("iPhone 16 Pro") is the most specific name available, like
/// Android's fallback to `Build.MODEL`.
@MainActor
func currentPairingDeviceName() -> String {
    let device = UIDevice.current
    let userName = device.name
    let isGeneric = userName == device.model || userName == device.localizedModel
    return pairingDeviceName(isGeneric ? nil : userName, model: deviceModelName(fallback: device.model))
}

/// Maps the hardware identifier (`iPhone17,1`) to its marketing name; unknown identifiers fall
/// back to the generic model.
func deviceModelName(fallback: String) -> String {
    let environment = ProcessInfo.processInfo.environment
    if let simulatorName = environment["SIMULATOR_DEVICE_NAME"], !simulatorName.isEmpty { return simulatorName }
    return deviceModelNames[hardwareIdentifier()] ?? fallback
}

private func hardwareIdentifier() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { buffer in
        String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Devices supported by the app's iOS 26.1 deployment target.
private let deviceModelNames: [String: String] = [
    "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
    "iPhone12,8": "iPhone SE (2nd generation)",
    "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro",
    "iPhone13,4": "iPhone 12 Pro Max",
    "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro",
    "iPhone14,3": "iPhone 13 Pro Max", "iPhone14,6": "iPhone SE (3rd generation)",
    "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro",
    "iPhone15,3": "iPhone 14 Pro Max",
    "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro",
    "iPhone16,2": "iPhone 15 Pro Max",
    "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro",
    "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,5": "iPhone 16e",
    "iPhone18,3": "iPhone 17", "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max",
    "iPhone18,4": "iPhone Air",
]
