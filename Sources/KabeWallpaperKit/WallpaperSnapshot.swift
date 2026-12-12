// Snapshot wire layout adapted from Aerial 4.2.0 (see Aerial-LICENSE.txt).
import CoreGraphics
import Foundation
import IOSurface
import VideoToolbox
import os

private let log = Logger(subsystem: "com.zillydev.kabe.wallpaper", category: "snapshot")

enum SnapshotWire {
  private static let offset = 8

  static func reply(_ surface: IOSurface) throws -> NSObject {
    guard let type = snapshotClass, let object = class_createInstance(type, 0) as? NSObject
    else { throw CocoaError(.featureUnsupported) }
    // The framework object's destructor releases its single strong IOSurface field.
    Unmanaged.passUnretained(object).toOpaque().storeBytes(
      of: Unmanaged.passRetained(surface).toOpaque(), toByteOffset: offset,
      as: UnsafeMutableRawPointer.self)
    return object
  }

  private static let snapshotClass: AnyClass? = {
    let selector = NSSelectorFromString("encodeWithCoder:")
    let encode = NSSelectorFromString("encodeXPCObject:forKey:")
    guard WallpaperFramework.loadError == nil,
      let type = NSClassFromString("WallpaperSnapshotXPC"),
      let field = class_getInstanceVariable(type, "rawValue"), ivar_getOffset(field) == offset,
      class_getInstanceSize(type) == offset + MemoryLayout<UnsafeRawPointer>.size,
      let method = class_getInstanceMethod(type, selector),
      method_getTypeEncoding(method).map({ String(cString: $0) }) == "v24@0:8@16",
      let coderClass = NSClassFromString("NSXPCCoder"),
      let writer = class_getInstanceMethod(coderClass, encode),
      method_getTypeEncoding(writer).map({ String(cString: $0) }) == "v32@0:8@16@24"
    else { return nil }

    typealias Original = @convention(c) (AnyObject, Selector, NSCoder) -> Void
    typealias Encode = @convention(c) (AnyObject, Selector, xpc_object_t, NSString) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
    // WallpaperAgent expects a direct XPC surface under the "surface" key.
    let block: @convention(block) (AnyObject, NSCoder) -> Void = { object, coder in
      guard coder.isKind(of: coderClass), coder.responds(to: encode),
        let imp = class_getMethodImplementation(object_getClass(coder), encode),
        let pointer = Unmanaged.passUnretained(object).toOpaque().load(
          fromByteOffset: offset, as: UnsafeRawPointer?.self)
      else { return original(object, selector, coder) }
      let surface = Unmanaged<IOSurface>.fromOpaque(pointer).takeUnretainedValue()
      let write = unsafeBitCast(imp, to: Encode.self)
      write(coder, encode, IOSurfaceCreateXPCObject(surface), "surface")
      log.info("Encoded snapshot \(surface.width)x\(surface.height)")
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
    return type
  }()
}

struct SnapshotFrame {
  let time: CMTime
  let buffer: CVPixelBuffer

  func image() throws -> CGImage {
    var result: CGImage?
    guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &result) == noErr,
      let result
    else { throw CocoaError(.coderInvalidValue) }
    return result
  }
}

struct WallpaperSnapshot {
  let size: CGSize
  let time: CMTime?
  let surface: IOSurface

  init(size: CGSize, time: CMTime? = nil, image: CGImage? = nil, color: CGColor? = nil) throws {
    guard (1...8192).contains(size.width), (1...8192).contains(size.height),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let surface = IOSurface(properties: [
        .width: Int(size.width), .height: Int(size.height), .bytesPerElement: 4,
        .pixelFormat: kCVPixelFormatType_32BGRA,
      ]), surface.lock(options: [], seed: nil) == 0
    else { throw CocoaError(.coderInvalidValue) }
    defer { surface.unlock(options: [], seed: nil) }
    guard
      let canvas = CGContext(
        data: surface.baseAddress, width: surface.width, height: surface.height,
        bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
          | CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { throw CocoaError(.coderInvalidValue) }
    if let image {
      let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
      let w = CGFloat(image.width) * scale
      let h = CGFloat(image.height) * scale
      canvas.draw(
        image, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
    } else if let color {
      canvas.setFillColor(color)
      canvas.fill(CGRect(origin: .zero, size: size))
    } else {
      throw CocoaError(.fileReadUnknown)
    }
    self.size = size
    self.time = time
    self.surface = surface
  }
}
