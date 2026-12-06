import AppKit

@MainActor
final class CaffeineStatusItem: NSObject, NSMenuDelegate {
    private(set) var isVisible = false
    private var statusItem: NSStatusItem?
    private weak var manager: PowerAssertionManager?
    private var onExtend: (() -> Void)?
    private var onTurnOff: (() -> Void)?

    private let statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let extendMenuItem = NSMenuItem(title: "Extend +30m", action: #selector(extendTapped), keyEquivalent: "")
    private let turnOffMenuItem = NSMenuItem(title: "Turn Off", action: #selector(turnOffTapped), keyEquivalent: "")

    func show(
        manager: PowerAssertionManager,
        onExtend: @escaping () -> Void,
        onTurnOff: @escaping () -> Void
    ) {
        hide()
        self.manager = manager
        self.onExtend = onExtend
        self.onTurnOff = onTurnOff

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: "Caffeine")
            image?.isTemplate = true
            button.image = image
        }

        let menu = NSMenu()
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(.separator())
        extendMenuItem.target = self
        menu.addItem(extendMenuItem)
        turnOffMenuItem.target = self
        menu.addItem(turnOffMenuItem)
        menu.delegate = self

        item.menu = menu
        statusItem = item
        isVisible = true
        refreshStatusLine()
    }

    func hide() {
        if let statusItem {
            // Detach the reused menu items; re-adding them to the next menu
            // otherwise throws "Item … already is in another menu" (On→Off→On).
            statusItem.menu?.removeAllItems()
            statusItem.menu = nil
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
        isVisible = false
        manager = nil
        onExtend = nil
        onTurnOff = nil
    }

    func refreshStatusLine() {
        guard let manager, manager.isActive else { return }
        let remaining = manager.formattedRemaining()
        if remaining == "Indefinite" {
            statusMenuItem.title = "Awake — Indefinite"
        } else {
            statusMenuItem.title = "Awake — \(remaining) remaining"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshStatusLine()
    }

    @objc private func extendTapped() {
        onExtend?()
        refreshStatusLine()
    }

    @objc private func turnOffTapped() {
        onTurnOff?()
    }
}