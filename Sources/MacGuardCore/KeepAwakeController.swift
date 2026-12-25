import Foundation
import IOKit
import IOKit.pwr_mgt

/// Native rootless macOS Keep-Awake engine backed by IOKit power management assertions.
public final class KeepAwakeController: @unchecked Sendable {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID?
    private var activeAssertionType: String?

    public init() {}

    deinit {
        self.releaseAll()
    }

    /// Evaluates the requested keep-awake policy against current battery state, acquiring,
    /// updating, or releasing the IOKit power assertion only when the desired state or
    /// assertion type actually changes.
    ///
    /// - Returns: `true` if a power assertion is actively held after applying the policy.
    @discardableResult
    public func apply(
        mode: KeepAwakeMode,
        allowDisplaySleep: Bool,
        stopBelowBatteryPercent: Int,
        battery: BatteryMetrics
    ) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }

        let shouldHold = Self.shouldHoldAssertion(
            mode: mode,
            stopBelowBatteryPercent: stopBelowBatteryPercent,
            battery: battery
        )

        guard shouldHold else {
            self.releaseLocked()
            return false
        }

        let desiredType: String = allowDisplaySleep
            ? kIOPMAssertionTypePreventUserIdleSystemSleep
            : kIOPMAssertionTypePreventUserIdleDisplaySleep

        if self.assertionID != nil && self.activeAssertionType == desiredType {
            return true
        }

        var newAssertionID: IOPMAssertionID = 0
        let reason = allowDisplaySleep
            ? "MacGuard Keep Awake (System)"
            : "MacGuard Keep Awake (Display & System)"
        let status = IOPMAssertionCreateWithName(
            desiredType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &newAssertionID
        )

        guard status == kIOReturnSuccess else {
            self.releaseLocked()
            return false
        }

        if let previousID = self.assertionID {
            IOPMAssertionRelease(previousID)
        }
        self.assertionID = newAssertionID
        self.activeAssertionType = desiredType
        return true
    }

    /// Immediately releases any held power management assertion.
    public func releaseAll() {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.releaseLocked()
    }

    public static func shouldHoldAssertion(
        mode: KeepAwakeMode,
        stopBelowBatteryPercent: Int,
        battery: BatteryMetrics
    ) -> Bool {
        switch mode {
        case .off:
            return false
        case .acOnly:
            return battery.isPluggedIn || !battery.hasBattery
        case .always:
            if battery.hasBattery
                && !battery.isPluggedIn
                && battery.chargePercent < stopBelowBatteryPercent
            {
                return false
            }
            return true
        }
    }

    private func releaseLocked() {
        if let id = self.assertionID {
            IOPMAssertionRelease(id)
            self.assertionID = nil
            self.activeAssertionType = nil
        }
    }
}
