// Remote context wire layout adapted from Aerial 4.2.0 (see Aerial-LICENSE.txt).
import AVFoundation
import CoreGraphics
import Foundation
import KabeCore
import QuartzCore

struct Destination {
  let size: CGSize
  let scale: CGFloat
  let display: CGDirectDisplayID

  init(request: NSObject?) {
    let displayID = CGMainDisplayID()
    let inner = request.flatMap { Mirror(reflecting: $0).children.first?.value }
    let destination = inner.flatMap { Mirror(reflecting: $0).descendant("destination") }
    let fields = destination.map { Mirror(reflecting: $0) }
    display = fields?.descendant("directDisplayID") as? UInt32 ?? displayID
    let requested = fields?.descendant("size") as? CGSize ?? .zero
    size = requested.width > 0 && requested.height > 0 ? requested : CGDisplayBounds(display).size
    scale = fields?.descendant("scaleFactor") as? CGFloat ?? 1
  }
}

extension ProbeColor {
  var cgColor: CGColor {
    let (r, g, b) = rgb
    return CGColor(
      srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
  }
}

@MainActor final class RemoteSurface {
  private let context: NSObject
  let layer = CALayer()
  let id: UInt32
  private var video: AVSampleBufferDisplayLayer?

  func displayLayer(clock: CMTimebase) -> AVSampleBufferDisplayLayer {
    if let video { return video }
    let display = AVSampleBufferDisplayLayer()
    display.controlTimebase = clock
    display.videoGravity = .resizeAspectFill
    display.frame = layer.bounds
    display.contentsScale = layer.contentsScale
    layer.addSublayer(display)
    video = display
    return display
  }

  func clearVideo() {
    video?.removeFromSuperlayer()
    video = nil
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
    layer.frame = CGRect(origin: .zero, size: destination.size)
    layer.contentsScale = destination.scale
    video?.frame = layer.bounds
    video?.contentsScale = destination.scale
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
