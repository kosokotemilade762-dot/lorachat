import Flutter
import UIKit
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  func testThumbnailIsWebP() {
    let size = CGSize(width: 200, height: 100)
    let photo = UIGraphicsImageRenderer(size: size).pngData { ctx in
      UIColor.systemTeal.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
    }
    let webp = ThumbnailChannel.encodeWebP(photo, maxSide: 64, quality: 60)
    XCTAssertNotNil(webp)
    XCTAssertEqual(webp?.prefix(4), Data("RIFF".utf8))
    XCTAssertEqual(webp?.dropFirst(8).prefix(4), Data("WEBP".utf8))
  }

  func testNotAPhoto() {
    XCTAssertNil(ThumbnailChannel.encodeWebP(Data("hello".utf8), maxSide: 64, quality: 60))
  }

}
