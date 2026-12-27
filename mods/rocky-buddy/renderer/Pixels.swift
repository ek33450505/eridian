import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Raw 8-bit pixels, exactly as stored: no colour space conversion, because half of these are data.
struct Pixels {
  var width: Int
  var height: Int
  var channels: Int
  var bytes: [UInt8]

  init(width: Int, height: Int, channels: Int, bytes: [UInt8]) {
    precondition(bytes.count == width * height * channels)
    (self.width, self.height, self.channels, self.bytes) = (width, height, channels, bytes)
  }

  /// `channels` is 1 for gray, or 4 for red, green, blue and an unused byte. With `size`, only a square picture
  /// of that size is accepted. Both checks come before any pixel is decoded.
  init(jpeg: Data, channels: Int, size: Int? = nil) throws {
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
      CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width <= 8192, image.height <= 8192
    else { throw RendererError("a texture is not a readable JPEG") }
    guard size == nil || (image.width == size && image.height == size) else {
      throw RendererError("a texture has the wrong size")
    }
    let plain = channels == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
    let wanted: CGColorSpaceModel = channels == 1 ? .monochrome : .rgb
    // Drawing into the picture's own colour space leaves the numbers alone.
    let space = image.colorSpace.flatMap { $0.model == wanted ? $0 : nil } ?? plain
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * channels)
    let alpha: CGImageAlphaInfo = channels == 1 ? .none : .noneSkipLast
    let isDrawn = bytes.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * channels, space: space, bitmapInfo: alpha.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    guard isDrawn else { throw RendererError("a texture could not be decoded") }
    self.init(width: image.width, height: image.height, channels: channels, bytes: bytes)
  }

  /// Halves both sides by averaging, the way the GPU makes a smaller mip level.
  func halved() -> Pixels {
    let (w, h) = (width / 2, height / 2)
    var result = [UInt8](repeating: 0, count: w * h * channels)
    for y in 0..<h {
      for x in 0..<w {
        for c in 0..<channels {
          let i = (y * 2 * width + x * 2) * channels + c
          let sum =
            Int(bytes[i]) + Int(bytes[i + channels]) + Int(bytes[i + width * channels])
            + Int(bytes[i + (width + 1) * channels])
          result[(y * w + x) * channels + c] = UInt8((sum + 2) / 4)
        }
      }
    }
    return Pixels(width: w, height: h, channels: channels, bytes: result)
  }

  func channel(_ index: Int) -> Pixels {
    Pixels(
      width: width, height: height, channels: 1,
      bytes: stride(from: index, to: bytes.count, by: channels).map { bytes[$0] })
  }

  func encoded(as type: CFString, quality: Double = 1) throws -> Data {
    let space = channels == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)
    let alpha: CGImageAlphaInfo = channels == 1 ? .none : .noneSkipLast
    let output = NSMutableData()
    guard let space, let provider = CGDataProvider(data: Data(bytes) as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * channels,
        bytesPerRow: width * channels, space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let destination = CGImageDestinationCreateWithData(output, type, 1, nil)
    else { throw RendererError("a picture could not be encoded") }
    let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else {
      throw RendererError("a picture could not be encoded")
    }
    return output as Data
  }
}
