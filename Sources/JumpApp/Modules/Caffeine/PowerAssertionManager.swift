import AppKit
import Foundation
import IOKit.pwr_mgt

@MainActor
final class PowerAssertionManager {
    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0
    private var expirationTimer: DispatchSourceTimer?
    private var wakeObserver: NSObjectProtocol?

    private(set) var expiresAt: Date?

    var isActive: Bool {
        displayAssertionID != 0 || systemAssertionID != 0
    }

    var onStateChange: (() -> Void)?

    init() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.handleWakeOrTimerTick()
            }
        }
    }

    isolated deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        releaseAssertions()
        expirationTimer?.cancel()
    }

    func activate(duration: TimeInterval?) {
        deactivate()
        let reason = "Jump Caffeine" as CFString
        var displayID: IOPMAssertionID = 0
        var systemID: IOPMAssertionID = 0

        let displayStatus = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &displayID
        )
        let systemStatus = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &systemID
        )

        guard displayStatus == kIOReturnSuccess, systemStatus == kIOReturnSuccess else {
            if displayID != 0 { IOPMAssertionRelease(displayID) }
            if systemID != 0 { IOPMAssertionRelease(systemID) }
            return
        }

        displayAssertionID = displayID
        systemAssertionID = systemID

        if let duration {
            expiresAt = Date().addingTimeInterval(duration)
            scheduleExpirationTimer()
        } else {
            expiresAt = nil
            cancelExpirationTimer()
        }
        notifyStateChange()
    }

    func extend(by interval: TimeInterval) {
        guard isActive else { return }
        let baseline = expiresAt ?? Date()
        let anchor = max(baseline, Date())
        expiresAt = anchor.addingTimeInterval(interval)
        scheduleExpirationTimer()
        notifyStateChange()
    }

    func deactivate() {
        releaseAssertions()
        expiresAt = nil
        cancelExpirationTimer()
        notifyStateChange()
    }

    func remainingTime(now: Date = Date()) -> TimeInterval? {
        guard isActive, let expiresAt else { return nil }
        return max(0, expiresAt.timeIntervalSince(now))
    }

    func formattedRemaining(now: Date = Date()) -> String {
        guard isActive else { return "" }
        guard let remaining = remainingTime(now: now) else {
            return "Indefinite"
        }
        let totalMinutes = Int(ceil(remaining / 60))
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            if minutes == 0 {
                return "\(hours)h"
            }
            return "\(hours)h \(minutes)m"
        }
        return "\(max(1, totalMinutes))m"
    }

    private func handleWakeOrTimerTick() {
        guard isActive, let expiresAt, Date() >= expiresAt else { return }
        deactivate()
    }

    private func scheduleExpirationTimer() {
        cancelExpirationTimer()
        guard let expiresAt else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let fireTime = expiresAt.timeIntervalSinceNow
        if fireTime <= 0 {
            deactivate()
            return
        }
        timer.schedule(deadline: .now() + fireTime, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.handleWakeOrTimerTick()
            }
        }
        timer.resume()
        expirationTimer = timer
    }

    private func cancelExpirationTimer() {
        expirationTimer?.cancel()
        expirationTimer = nil
    }

    private func releaseAssertions() {
        if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }
        if systemAssertionID != 0 {
            IOPMAssertionRelease(systemAssertionID)
            systemAssertionID = 0
        }
    }

    private func notifyStateChange() {
        onStateChange?()
    }
}