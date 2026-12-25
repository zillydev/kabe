// WallpaperAgent selectors and XPC classes adapted from Aerial 4.2.0 (see LICENSES/Aerial-MIT.txt).
import Foundation
import os

private let log = Logger(subsystem: "com.zillydev.kabe.wallpaper", category: "connection")

// NSXPC matches the framework’s concrete reply classes against Objective-C id.
typealias XPCResponse = @Sendable (Any?, NSError?) -> Void
typealias XPCCompletion = @Sendable (NSError?) -> Void

@objc protocol WallpaperRequests {
  @objc(acquireWithId:request:reply:)
  func acquire(_ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping XPCResponse)
  @objc(updateWithId:request:reply:)
  func update(_ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping XPCCompletion)
  @objc(invalidateWithId:reply:)
  func invalidate(_ id: sending NSObject?, reply: @escaping XPCCompletion)
  @objc(snapshotWithId:reply:)
  func snapshot(_ id: sending NSObject?, reply: @escaping XPCResponse)
  @objc(provideSettingsViewModelsWithContentTypes:reply:)
  func settings(_ types: NSObject?, reply: @escaping XPCResponse)
  @objc(selectedChoicesDidChangeFor:reply:)
  func selected(_ choices: NSObject?, reply: @escaping XPCCompletion)
  @objc(isChoiceDownloadedWith:reply:)
  func downloaded(_ id: sending NSObject?, reply: @escaping XPCResponse)
  @objc(handleNotificationWithNamed:reply:)
  func notification(_ name: NSObject?, reply: @escaping XPCCompletion)
}

final class WallpaperConnection: NSObject, WallpaperRequests, @unchecked Sendable {
  private let hostProvider: @MainActor @Sendable () -> WallpaperHost

  init(hostProvider: @escaping @MainActor @Sendable () -> WallpaperHost = { .shared }) {
    self.hostProvider = hostProvider
  }

  // Dispatch onto the serial main queue directly so XPC messages preserve FIFO order.
  private func onMain(_ work: @escaping @MainActor @Sendable (WallpaperHost) -> Void) {
    let provider = hostProvider
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        work(provider())
      }
    }
  }

  func acquire(
    _ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping XPCResponse
  ) {
    nonisolated(unsafe) let boxID = id
    nonisolated(unsafe) let boxRequest = request
    onMain { host in
      do { reply(try host.acquire(boxID, request: boxRequest), nil) } catch {
        reply(nil, error as NSError)
      }
    }
  }

  func update(
    _ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping XPCCompletion
  ) {
    nonisolated(unsafe) let boxID = id
    nonisolated(unsafe) let boxRequest = request
    onMain { host in
      do {
        try host.update(boxID, request: boxRequest)
        reply(nil)
      } catch { reply(error as NSError) }
    }
  }

  func invalidate(_ id: sending NSObject?, reply: @escaping XPCCompletion) {
    nonisolated(unsafe) let boxID = id
    onMain { host in
      do {
        try host.invalidate(boxID)
        reply(nil)
      } catch { reply(error as NSError) }
    }
  }

  func settings(_ types: NSObject?, reply: @escaping XPCResponse) {
    onMain { host in
      do { reply(try host.picker(), nil) } catch { reply(nil, error as NSError) }
    }
  }

  func selected(_ choices: NSObject?, reply: @escaping XPCCompletion) { reply(nil) }
  func notification(_ name: NSObject?, reply: @escaping XPCCompletion) { reply(nil) }
  func downloaded(_ id: sending NSObject?, reply: @escaping XPCResponse) {
    reply(NSNumber(value: true), nil)
  }

  func snapshot(_ id: sending NSObject?, reply: @escaping XPCResponse) {
    nonisolated(unsafe) let boxID = id
    onMain { host in
      do { reply(try host.snapshot(boxID), nil) } catch {
        reply(nil, error as NSError)
      }
    }
  }
}

extension WallpaperFramework {
  static func interface() throws -> NSXPCInterface {
    guard loadError == nil else { throw CocoaError(.featureUnsupported) }
    let interface = NSXPCInterface(with: WallpaperRequests.self)
    let types = NSMutableSet()
    for name in classNames {
      guard let cls = NSClassFromString(name) else { throw CocoaError(.featureUnsupported) }
      types.add(cls)
    }
    for type: AnyClass in [
      NSString.self, NSNumber.self, NSData.self, NSArray.self, NSDictionary.self, NSURL.self,
      NSError.self,
    ] {
      types.add(type)
    }
    let classes = Set(types.compactMap { $0 as? AnyHashable })
    guard classes.count == types.count else { throw CocoaError(.coderInvalidValue) }
    let methods: [(Selector, Int, Bool)] = [
      (#selector(WallpaperRequests.acquire), 2, true),
      (#selector(WallpaperRequests.update), 2, false),
      (#selector(WallpaperRequests.invalidate), 1, false),
      (#selector(WallpaperRequests.snapshot), 1, true),
      (#selector(WallpaperRequests.settings), 1, true),
      (#selector(WallpaperRequests.selected), 1, false),
      (#selector(WallpaperRequests.downloaded), 1, true),
      (#selector(WallpaperRequests.notification), 1, false),
    ]
    for (selector, count, objectReply) in methods {
      for index in 0..<count {
        interface.setClasses(classes, for: selector, argumentIndex: index, ofReply: false)
      }
      if objectReply {
        interface.setClasses(classes, for: selector, argumentIndex: 0, ofReply: true)
      }
    }
    return interface
  }

  package static func accept(_ connection: NSXPCConnection) -> Bool {
    do {
      connection.exportedInterface = try interface()
      connection.exportedObject = WallpaperConnection()
      connection.resume()
      log.notice("Accepted wallpaper connection from PID \(connection.processIdentifier)")
      return true
    } catch {
      log.error(
        "Can't serve wallpaper requests: \(loadError ?? error.localizedDescription, privacy: .public)"
      )
      return false
    }
  }
}
