import Flutter
import UIKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {

  func testHandleIncomingUrlAcceptsDeviatoScheme() throws {
    let delegate = AppDelegate()
    let url = try XCTUnwrap(URL(string: "deviato://stop?id=40&name=Porta%20Nuova"))
    XCTAssertTrue(delegate.handleIncomingUrl(url))
  }

  func testHandleIncomingUrlRejectsOtherSchemes() throws {
    let delegate = AppDelegate()
    let url = try XCTUnwrap(URL(string: "https://example.com"))
    XCTAssertFalse(delegate.handleIncomingUrl(url))
  }

}
