// Remote context wire layout adapted from Aerial 4.2.0 (see LICENSES/Aerial-MIT.txt).
import AVFoundation
import CoreGraphics
import Foundation
import KabeCore
import QuartzCore
import os

private let log = Logger(subsystem: "com.zillydev.kabe.wallpaper", category: "surface")

struct Destination: Equatable {
  let size: CGSize
  let scale: CGFloat
  let display: CGDirectDisplayID

  init(size: CGSize, scale: CGFloat, display: CGDirectDisplayID = CGMainDisplayID()) {
    self.size = size
    self.scale = scale
    self.display = display
  }

  init(request: NSObject?) {
    self = Destination.parse(request) ?? Destination.mainDisplayFallback()
  }

  static func mainDisplayFallback() -> Destination {
    let display = CGMainDisplayID()
    return Destination(size: CGDisplayBounds(display).size, scale: 1, display: display)
  }

  static func parse(_ request: NSObject?) -> Destination? {
    guard let request else { return nil }
    let fields = destinationValue(in: request).map { Mirror(reflecting: $0) }
    let extractedDisplay = fields?.descendant("directDisplayID") as? UInt32
    let hasDisplayField = fields?.descendant("directDisplayID") != nil
    let requestedSize = fields?.descendant("size") as? CGSize
    let extractedScale = fields?.descendant("scaleFactor") as? CGFloat
    guard let requestedSize, requestedSize.width > 0, requestedSize.height > 0,
      let extractedScale, extractedScale > 0, hasDisplayField
    else {
      log.warning(
        "Unexpected destination fields on \(NSStringFromClass(type(of: request)), privacy: .public)"
      )
      return nil
    }
    return Destination(
      size: requestedSize, scale: extractedScale, display: extractedDisplay ?? CGMainDisplayID())
  }

  // Creation requests store rawValue directly, while update requests wrap it in XPCBox.
  private static func destinationValue(in request: Any) -> Any? {
    var current: Any = request
    for _ in 0..<3 {
      let mirror = Mirror(reflecting: current)
      if let destination = mirror.descendant("destination") {
        return destination
      }
      guard let next = mirror.children.first?.value else { return nil }
      current = next
    }
    return nil
  }
}

@MainActor final class RemoteSurface {
  private let context: NSObject
  let layer = CALayer()
  let id: UInt32
  private var video: AVSampleBufferDisplayLayer?
  private var videoTransform = CGAffineTransform.identity

  func displayLayer(clock: CMTimebase, transform: CGAffineTransform = .identity)
    -> AVSampleBufferDisplayLayer
  {
    videoTransform = transform
    if let video {
      layoutVideo(video)
      return video
    }
    let display = AVSampleBufferDisplayLayer()
    display.controlTimebase = clock
    display.videoGravity = .resizeAspectFill
    layoutVideo(display)
    layer.addSublayer(display)
    video = display
    return display
  }

  func setVideoTransform(_ transform: CGAffineTransform) {
    videoTransform = transform
    if let video { layoutVideo(video) }
  }

  private func layoutVideo(_ display: AVSampleBufferDisplayLayer) {
    display.setAffineTransform(videoTransform)
    let swapped = abs(videoTransform.b) > abs(videoTransform.a)
    display.bounds = CGRect(
      origin: .zero,
      size: swapped
        ? CGSize(width: layer.bounds.height, height: layer.bounds.width)
        : layer.bounds.size)
    display.position = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
    display.contentsScale = layer.contentsScale
  }

  func clearVideo() {
    video?.removeFromSuperlayer()
    video = nil
    videoTransform = .identity
  }

  init(destination: Destination) throws {
    let create = NSSelectorFromString("remoteContextWithOptions:")
    guard let cls = NSClassFromString("CAContext"),
      let factory = class_getClassMethod(cls, create),
      let getter = class_getInstanceMethod(cls, NSSelectorFromString("contextId")),
      let setter = class_getInstanceMethod(cls, NSSelectorFromString("setLayer:")),
      method_getTypeEncoding(factory).map({ String(cString: $0) }) == "@24@0:8@16",
      method_getTypeEncoding(getter).map({ String(cString: $0) }) == "I16@0:8",
      method_getTypeEncoding(setter).map({ String(cString: $0) }) == "v24@0:8@16"
    else { throw CocoaError(.featureUnsupported) }
    let options: NSDictionary = [
      "contentsScale": destination.scale, "displayId": destination.display,
    ]
    guard
      let remote = (cls as AnyObject).perform(create, with: options)?.takeUnretainedValue()
        as? NSObject,
      let value = remote.value(forKey: "contextId") as? UInt32, value != 0
    else { throw CocoaError(.coderInvalidValue) }
    context = remote
    id = value
    resize(destination)
    context.setValue(layer, forKey: "layer")
  }

  func resize(_ destination: Destination) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.frame = CGRect(origin: .zero, size: destination.size)
    layer.contentsScale = destination.scale
    if let video { layoutVideo(video) }
    CATransaction.commit()
  }

  func reply() throws -> NSObject {
    guard let cls = NSClassFromString("WallpaperRemoteContextXPC"),
      let field = class_getInstanceVariable(cls, "box"), ivar_getOffset(field) == 8,
      class_getInstanceSize(cls) == 16,
      let object = class_createInstance(cls, 0) as? NSObject
    else { throw CocoaError(.featureUnsupported) }
    // The private class stores a single UInt32 in its inline box on arm64.
    Unmanaged.passUnretained(object).toOpaque().storeBytes(
      of: id, toByteOffset: ivar_getOffset(field), as: UInt32.self)
    return object
  }
}
