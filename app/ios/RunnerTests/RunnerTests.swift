import Flutter
import UIKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  @MainActor func testPrivacyCoverIsImmediateIdempotentAndRemovedOnActivation() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first)
    let delegate = SceneDelegate()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let content = UIView(frame: window.bounds)
    content.accessibilityIdentifier = "sensitive-test-content"
    window.addSubview(content)
    delegate.window = window
    delegate.sceneWillResignActive(scene)
    XCTAssertEqual(window.subviews.count, 2)
    let cover = try XCTUnwrap(window.subviews.last)
    XCTAssertEqual(cover.frame, window.bounds)
    XCTAssertEqual((cover.subviews.first as? UILabel)?.text, "RW Pass")
    XCTAssertTrue(cover.isOpaque)
    delegate.sceneWillResignActive(scene)
    XCTAssertEqual(window.subviews.count, 2)
    delegate.sceneDidBecomeActive(scene)
    XCTAssertEqual(window.subviews, [content])
  }
}
