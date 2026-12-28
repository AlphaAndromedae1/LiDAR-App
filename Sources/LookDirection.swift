// From https://github.com/macrokinetic-ai/lidar-scan-to-print (commit 6acbdc0), App/ScanToPrint/Scanning/PhoneSensors.swift.
// MIT License, Copyright (c) 2026 MacroKinetic MediaTech Limited. See lidar-scan-to-print-LICENSE.txt.
import CoreMotion

/// Where the phone stands around the object, judged from the way it looks.
// shortcut: assumes the phone points at the object, read positions from the photo headers if gaps look wrong.
final class LookDirection {
    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 20
        manager.startDeviceMotionUpdates(using: .xArbitraryCorrectedZVertical)
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    /// The back camera looks along the phone's -Z axis, so its +Z axis points from the object to the phone.
    var now: (azimuth: Double, elevation: Double)? {
        guard let motion = manager.deviceMotion else { return nil }
        let m = motion.attitude.rotationMatrix
        return (atan2(m.m32, m.m31) * 180 / .pi, asin(max(-1, min(1, -motion.gravity.z))) * 180 / .pi)
    }
}
