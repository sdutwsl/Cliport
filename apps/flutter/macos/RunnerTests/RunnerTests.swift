import Cocoa
import XCTest

final class RunnerTests: XCTestCase {
  private var receivedClose = false

  @objc private func onClose(_ notification: Notification) {
    receivedClose = true
  }

  @MainActor
  func testCloseButtonHidesAndDockRestoresTheSameWindow() async throws {
    // The Dart entry point sets the title after enabling close interception.
    let app = NSApplication.shared
    func mainWindow() -> NSWindow? {
      app.windows.first { $0.title == "Cliport" && $0.isVisible }
    }
    for _ in 0..<150 {
      if mainWindow() != nil { break }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    let window = try XCTUnwrap(mainWindow())
    let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(onClose(_:)), name: NSWindow.willCloseNotification,
                       object: window)
    defer { center.removeObserver(self) }
    // Exercise the application's own button without UI scripting permissions.
    try await Task.sleep(nanoseconds: 1_000_000_000)
    for _ in 0..<2 {
      close.performClick(nil)
      for _ in 0..<80 {
        if !window.isVisible { break }
        try await Task.sleep(nanoseconds: 100_000_000)
      }
      XCTAssertFalse(window.isVisible)
      XCTAssertFalse(receivedClose, "The original Flutter window was closed")
      let reopen = app.delegate?.applicationShouldHandleReopen?(app, hasVisibleWindows: false)
      XCTAssertEqual(reopen, true)
      XCTAssertTrue(mainWindow() === window)
    }
  }
}
