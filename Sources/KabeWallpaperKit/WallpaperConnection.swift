// WallpaperAgent selectors and XPC classes adapted from Aerial 4.2.0 (see Aerial-LICENSE.txt).
import Foundation
import os

// NSXPC matches the framework’s concrete reply classes against Objective-C id.
private typealias Response = @Sendable (Any?, NSError?) -> Void
private typealias Completion = @Sendable (NSError?) -> Void

@objc private protocol WallpaperRequests {
  @objc(acquireWithId:request:reply:)
  func acquire(_ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping Response)
  @objc(updateWithId:request:reply:)
  func update(_ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping Completion)
  @objc(invalidateWithId:reply:)
  func invalidate(_ id: sending NSObject?, reply: @escaping Completion)
  @objc(snapshotWithId:reply:)
  func snapshot(_ id: sending NSObject?, reply: @escaping Response)
  @objc(provideSettingsViewModelsWithContentTypes:reply:)
  func settings(_ types: NSObject?, reply: @escaping Response)
  @objc(selectedChoicesDidChangeFor:reply:)
  func selected(_ choices: NSObject?, reply: @escaping Completion)
  @objc(isChoiceDownloadedWith:reply:)
  func downloaded(_ id: sending NSObject?, reply: @escaping Response)
  @objc(handleNotificationWithNamed:reply:)
  func notification(_ name: NSObject?, reply: @escaping Completion)
}

private final class WallpaperConnection: NSObject, WallpaperRequests {
  fileprivate func acquire(
    _ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping Response
  ) {
    Task { @MainActor in
      do { reply(try WallpaperHost.shared.acquire(id, request: request), nil) } catch {
        reply(nil, error as NSError)
      }
    }
  }

  fileprivate func update(
    _ id: sending NSObject?, _ request: sending NSObject?, reply: @escaping Completion
  ) {
    Task { @MainActor in
      do {
        try WallpaperHost.shared.update(id, request: request)
        reply(nil)
      } catch { reply(error as NSError) }
    }
  }

  fileprivate func invalidate(_ id: sending NSObject?, reply: @escaping Completion) {
    Task { @MainActor in
      do {
        try WallpaperHost.shared.invalidate(id)
        reply(nil)
      } catch { reply(error as NSError) }
    }
  }

  fileprivate func settings(_ types: NSObject?, reply: @escaping Response) {
    Task { @MainActor in
      do { reply(try WallpaperHost.shared.picker(), nil) } catch { reply(nil, error as NSError) }
    }
  }

  fileprivate func selected(_ choices: NSObject?, reply: @escaping Completion) { reply(nil) }
  fileprivate func notification(_ name: NSObject?, reply: @escaping Completion) { reply(nil) }
  fileprivate func downloaded(_ id: sending NSObject?, reply: @escaping Response) {
    reply(NSNumber(value: true), nil)
  }
  fileprivate func snapshot(_ id: sending NSObject?, reply: @escaping Response) {
    Task { @MainActor in
      do { reply(try WallpaperHost.shared.snapshot(id), nil) } catch {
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
    let log = Logger(subsystem: "com.zillydev.kabe.wallpaper", category: "connection")
    do {
      connection.exportedInterface = try interface()
      connection.exportedObject = WallpaperConnection()
      connection.resume()
      log.info("Accepted wallpaper connection from PID \(connection.processIdentifier)")
      return true
    } catch {
      log.error(
        "Can't serve wallpaper requests: \(loadError ?? error.localizedDescription, privacy: .public)"
      )
      return false
    }
  }
}
