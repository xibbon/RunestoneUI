import UIKit
import XCTest
@testable import RunestoneUI

@MainActor
final class RunestoneUITests: XCTestCase {
    private final class MockPTextViewDelegate: PTextViewDelegate {
        var completionActive = false
        var receivedActions: [TextViewCompletionKeyAction] = []

        func updateKeyboardLocation(_ textView: PTextView, _ location: CGFloat) {}

        func lookup(_ textView: PTextView, at: UITextPosition, word: String) {}

        func lineAnchorsChanged(_ textView: PTextView, anchors: [Int: CGRect]) {}

        func isCompletionActive(_ textView: PTextView) -> Bool {
            completionActive
        }

        func handleCompletionKeyAction(_ textView: PTextView, action: TextViewCompletionKeyAction) -> Bool {
            receivedActions.append(action)
            return true
        }
    }

    func testShouldInterceptCompletionKeysTruthTable() {
        XCTAssertTrue(
            PTextView.shouldInterceptCompletionKeys(
                isFirstResponder: true,
                hasMarkedText: false,
                isCompletionActive: true
            )
        )
        XCTAssertFalse(
            PTextView.shouldInterceptCompletionKeys(
                isFirstResponder: false,
                hasMarkedText: false,
                isCompletionActive: true
            )
        )
        XCTAssertFalse(
            PTextView.shouldInterceptCompletionKeys(
                isFirstResponder: true,
                hasMarkedText: true,
                isCompletionActive: true
            )
        )
        XCTAssertFalse(
            PTextView.shouldInterceptCompletionKeys(
                isFirstResponder: true,
                hasMarkedText: false,
                isCompletionActive: false
            )
        )
    }

    func testCompletionKeyCommandsGatedOnResponderMarkedTextAndCompletionState() {
        let textView = PTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let delegate = MockPTextViewDelegate()
        textView.ptDelegate = delegate

        var isFirstResponder = false
        var hasMarkedText = false
        textView.completionKeyResponderStateProvider = {
            (isFirstResponder, hasMarkedText)
        }

        // Inactive completion: no completion commands exposed.
        delegate.completionActive = false
        isFirstResponder = true
        XCTAssertNil(textView.keyCommands)

        // Active completion but not first responder (e.g. inactive opacity-0 tab).
        delegate.completionActive = true
        isFirstResponder = false
        XCTAssertNil(textView.keyCommands)

        // Active completion + first responder + marked text (IME composing): do not intercept.
        isFirstResponder = true
        hasMarkedText = true
        XCTAssertNil(textView.keyCommands)

        // Active completion + first responder + no marked text: expose all 5 commands.
        hasMarkedText = false
        let commands = try? XCTUnwrap(textView.keyCommands)
        XCTAssertEqual(commands?.count, 5)
        let inputs = commands?.compactMap(\.input) ?? []
        XCTAssertEqual(
            inputs,
            [
                UIKeyCommand.inputDownArrow,
                UIKeyCommand.inputUpArrow,
                "\r",
                "\t",
                UIKeyCommand.inputEscape,
            ]
        )

        for command in commands ?? [] {
            XCTAssertEqual(command.modifierFlags, [])
            XCTAssertTrue(command.wantsPriorityOverSystemBehavior)
            XCTAssertFalse(command.allowsAutomaticLocalization)
            XCTAssertFalse(command.allowsAutomaticMirroring)
            XCTAssertNil(command.discoverabilityTitle)
            if #available(iOS 26.0, visionOS 26.0, *) {
                let isArrow = command.input == UIKeyCommand.inputDownArrow || command.input == UIKeyCommand.inputUpArrow
                XCTAssertEqual(command.repeatBehavior, isArrow ? .repeatable : .nonRepeatable)
            }
        }
    }

    func testCanPerformActionAndSelectorDispatchWithoutMovingCaret() throws {
        let textView = PTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        textView.text = "first line\nsecond line\nthird line"
        let initialRange = NSRange(location: 5, length: 0)
        textView.selectedRange = initialRange

        let delegate = MockPTextViewDelegate()
        textView.ptDelegate = delegate

        var isFirstResponder = true
        var hasMarkedText = false
        textView.completionKeyResponderStateProvider = {
            (isFirstResponder, hasMarkedText)
        }

        delegate.completionActive = true
        let commands = try XCTUnwrap(textView.keyCommands)
        let expectedActions: [TextViewCompletionKeyAction] = [
            .selectNext,
            .selectPrevious,
            .accept,
            .accept,
            .dismiss,
        ]
        XCTAssertEqual(commands.count, expectedActions.count)

        for command in commands {
            let selector = try XCTUnwrap(command.action)
            XCTAssertTrue(textView.canPerformAction(selector, withSender: command))
            textView.perform(selector, with: command)
        }

        XCTAssertEqual(delegate.receivedActions, expectedActions)
        XCTAssertEqual(textView.selectedRange, initialRange)

        // Once completion is dismissed, completion selectors must refuse canPerformAction.
        delegate.completionActive = false
        for command in commands {
            let selector = try XCTUnwrap(command.action)
            XCTAssertFalse(textView.canPerformAction(selector, withSender: command))
        }

        // Standard edit actions remain delegated to super (`TextView`).
        let baseTextView = TextView(frame: .zero)
        let selectAll = #selector(UIResponderStandardEditActions.selectAll(_:))
        XCTAssertEqual(
            textView.canPerformAction(selectAll, withSender: nil),
            baseTextView.canPerformAction(selectAll, withSender: nil)
        )
    }
}
