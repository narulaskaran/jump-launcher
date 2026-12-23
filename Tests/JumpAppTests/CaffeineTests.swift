import AppKit
import Testing
@testable import JumpApp

@MainActor @Test func caffeineStatusItemShowsOnlyWhileActive() {
    _ = NSApplication.shared
    let item = CaffeineStatusItem()
    let manager = PowerAssertionManager()
    #expect(!item.isVisible)
    // Showing again after hiding must not reuse attached menu items.
    for _ in 0..<2 {
        item.show(manager: manager, onExtend: {}, onTurnOff: {})
        #expect(item.isVisible)
        item.hide()
        #expect(!item.isVisible)
    }
}
