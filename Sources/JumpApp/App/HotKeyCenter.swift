import Carbon
import Foundation
import os

private let hotKeyLog = Logger(subsystem: "com.ksn.jump", category: "HotKeyCenter")

enum HotKeyStatus: Equatable {
    case registered
    case failed(OSStatus)
}

@MainActor
final class HotKeyCenter {
  private static let spaceKeyCode: UInt32 = 49
  private static let cmdModifier: UInt32 = UInt32(cmdKey)
  private static let spotlightParameters: [Int] = [32, 49, 1048576]

  private var hotKeyRef: EventHotKeyRef?
  private var eventHandlerRef: EventHandlerRef?
  private var userData: UnsafeMutableRawPointer?
  private var onTrigger: (() -> Void)?

  private(set) var registrationStatus: HotKeyStatus = .failed(-1)
  private(set) var spotlightConflictDetected: Bool = false

  func register(onTrigger: @escaping @MainActor () -> Void) {
    unregister()
    self.onTrigger = onTrigger

    userData = Unmanaged.passUnretained(self).toOpaque()

    var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      HotKeyCenter.carbonHandler,
      1,
      &eventType,
      userData,
      &eventHandlerRef
    )
    hotKeyLog.log("InstallEventHandler status=\(status, privacy: .public)")
    guard status == noErr else {
      registrationStatus = .failed(status)
      spotlightConflictDetected = checkSpotlightConflict()
      return
    }

    let hotKeyID = EventHotKeyID(signature: OSType(0x4A_55_4D_50), id: 1)
    var ref: EventHotKeyRef?
    let regStatus = RegisterEventHotKey(
      Self.spaceKeyCode,
      Self.cmdModifier,
      hotKeyID,
      GetApplicationEventTarget(),
      0,
      &ref
    )
    hotKeyLog.log("RegisterEventHotKey status=\(regStatus, privacy: .public)")
    hotKeyRef = ref
    if regStatus == noErr {
      registrationStatus = .registered
    } else {
      registrationStatus = .failed(regStatus)
    }
    spotlightConflictDetected = checkSpotlightConflict()
  }

  func unregister() {
    if let hotKeyRef {
      UnregisterEventHotKey(hotKeyRef)
      self.hotKeyRef = nil
    }
    if let eventHandlerRef {
      RemoveEventHandler(eventHandlerRef)
      self.eventHandlerRef = nil
    }
    userData = nil
    onTrigger = nil
    registrationStatus = .failed(-1)
  }

  @discardableResult
  func checkSpotlightConflict() -> Bool {
    let plistURL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Preferences/com.apple.symbolichotkeys.plist")
    let conflict: Bool = {
      guard let data = try? Data(contentsOf: plistURL),
            let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let hotkeys = root["AppleSymbolicHotKeys"] as? [String: Any]
      else {
        return true
      }
      // If key 64 is absent, macOS uses the default ⌘Space Spotlight shortcut.
      guard let entry = hotkeys["64"] as? [String: Any] else {
        return true
      }
      guard let enabled = entry["enabled"] as? Bool else {
        return true
      }
      if !enabled {
        return false
      }
      // On macOS, key 64 stores `value: { type: "standard", parameters: [32, 49, 1048576] }`.
      guard let valueDict = entry["value"] as? [String: Any],
            let rawParams = valueDict["parameters"] as? [Any]
      else {
        return true
      }
      let params: [Int] = rawParams.compactMap { item in
        if let intVal = item as? Int { return intVal }
        if let numVal = item as? NSNumber { return numVal.intValue }
        return nil
      }
      guard params.count == 3 else {
        return true
      }
      return params == Self.spotlightParameters
    }()
    spotlightConflictDetected = conflict
    return conflict
  }

  fileprivate func fireTrigger() {
    onTrigger?()
  }

  private nonisolated static let carbonHandler: EventHandlerUPP = { _, _, userData -> OSStatus in
    guard let userData else {
      return OSStatus(eventNotHandledErr)
    }
    let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        center.fireTrigger()
      }
    } else {
      DispatchQueue.main.async { [weak center] in
        MainActor.assumeIsolated {
          center?.fireTrigger()
        }
      }
    }
    return noErr
  }
}