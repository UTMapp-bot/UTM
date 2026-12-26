//
// Copyright © 2026 Turing Software, LLC. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

import XCTest
@testable import UTM

/// The buttons that the guest is told are held come from the events. `NSEvent.pressedMouseButtons` is
/// the state of the hardware, which is ahead of the events that are still queued.
@MainActor
final class VMMetalViewMouseTests: XCTestCase {
    private final class RecordingInputDelegate: VMMetalViewInputDelegate {
        /// What was sent and the buttons held at that time
        var events: [(name: String, held: CSInputButton)] = []

        var shouldUseCmdOptForCapture: Bool { false }
        func mouseMove(absolutePoint: CGPoint, buttonMask: CSInputButton) { events.append(("move", buttonMask)) }
        func mouseMove(relativePoint: CGPoint, buttonMask: CSInputButton) { events.append(("motion", buttonMask)) }
        func mouseDown(button: CSInputButton, mask: CSInputButton) { events.append(("down", mask)) }
        func mouseUp(button: CSInputButton, mask: CSInputButton) { events.append(("up", mask)) }
        func mouseScroll(dy: CGFloat, buttonMask: CSInputButton) {}
        func keyDown(scanCode: Int) {}
        func keyUp(scanCode: Int) {}
        func syncCapsLock(with modifier: NSEvent.ModifierFlags?) {}
        func captureMouse() {}
        func releaseMouse() {}
        func didUseNumericPad() {}
    }

    private let delegate = RecordingInputDelegate()

    private func makeView() -> VMMetalView {
        let view = VMMetalView(frame: CGRect(x: 0, y: 0, width: 100, height: 100), device: nil)
        view.inputDelegate = delegate
        return view
    }

    private func mouseEvent(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type,
                           location: CGPoint(x: 10, y: 10),
                           modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: 0,
                           context: nil,
                           eventNumber: 0,
                           clickCount: 1,
                           pressure: 1)!
    }

    private func assertEvents(_ expected: [(String, CSInputButton)], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(delegate.events.map(\.name), expected.map(\.0), file: file, line: line)
        XCTAssertEqual(delegate.events.map(\.held), expected.map(\.1), file: file, line: line)
    }

    func testButtonIsHeldFromItsPressToItsRelease() {
        let view = makeView()
        view.mouseMoved(with: mouseEvent(.mouseMoved))
        view.mouseDown(with: mouseEvent(.leftMouseDown))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged))
        view.mouseUp(with: mouseEvent(.leftMouseUp))
        view.mouseMoved(with: mouseEvent(.mouseMoved))
        assertEvents([("move", []), ("move", []), ("down", .left), ("move", .left), ("up", []), ("move", [])])
    }

    func testSecondButtonDoesNotReleaseTheFirst() {
        let view = makeView()
        view.mouseDown(with: mouseEvent(.leftMouseDown))
        view.rightMouseDown(with: mouseEvent(.rightMouseDown))
        view.mouseUp(with: mouseEvent(.leftMouseUp))
        view.rightMouseDragged(with: mouseEvent(.rightMouseDragged))
        assertEvents([("move", []), ("down", .left), ("move", .left), ("down", [.left, .right]), ("up", .right), ("move", .right)])
    }

    /// AppKit sends a drag instead of a move while a button is held.
    func testMoveClearsAButtonWhoseReleaseWasLost() {
        let view = makeView()
        view.mouseDown(with: mouseEvent(.leftMouseDown))
        view.mouseMoved(with: mouseEvent(.mouseMoved))
        assertEvents([("move", []), ("down", .left), ("move", [])])
    }

    func testButtonIsReleasedWhenTheViewLosesTheInput() {
        let view = makeView()
        view.mouseDown(with: mouseEvent(.leftMouseDown))
        _ = view.resignFirstResponder()
        assertEvents([("move", []), ("down", .left), ("up", [])])
    }

    // MARK: Captured mouse

    func testMotionIsScaledToGuestPixels() {
        var converter = VMMouseMotionConverter()
        XCTAssertEqual(converter.guestMotion(for: CGPoint(x: 3, y: -2), pixelsPerPoint: 2), CGPoint(x: 6, y: -4))
    }

    func testSlowMotionAddsUp() {
        var converter = VMMouseMotionConverter()
        let motion = (0..<10).map { _ in converter.guestMotion(for: CGPoint(x: 0.25, y: -0.25), pixelsPerPoint: 1) }
        XCTAssertEqual(motion.map(\.x).reduce(0, +), 2)
        XCTAssertEqual(motion.map(\.y).reduce(0, +), -2)
    }

    func testMotionIsNotSlowedDownOnAnEnlargedDisplay() {
        var converter = VMMouseMotionConverter()
        XCTAssertEqual(converter.guestMotion(for: CGPoint(x: 5, y: 5), pixelsPerPoint: 0.25), CGPoint(x: 5, y: 5))
    }
}
