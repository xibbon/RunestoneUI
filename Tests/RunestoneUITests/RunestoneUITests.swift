import SwiftUI
import UIKit
import XCTest
@testable import RunestoneUI

@MainActor
final class RunestoneUITests: XCTestCase {
    private final class MockPTextViewDelegate: PTextViewDelegate {
        var completionActive = false
        var receivedActions: [TextViewCompletionKeyAction] = []
        var latestAnchors: [Int: CGRect] = [:]

        func updateKeyboardLocation(_ textView: PTextView, _ location: CGFloat) {}

        func lookup(_ textView: PTextView, at: UITextPosition, word: String) {}

        func lineAnchorsChanged(_ textView: PTextView, anchors: [Int: CGRect]) {
            latestAnchors = anchors
        }

        func isCompletionActive(_ textView: PTextView) -> Bool {
            completionActive
        }

        func handleCompletionKeyAction(_ textView: PTextView, action: TextViewCompletionKeyAction) -> Bool {
            receivedActions.append(action)
            return true
        }
    }

    private final class MockTextViewUIDelegate: TextViewUIDelegate {
        func uitextViewDidInvalidateBreakpoints(_ textView: TextView, changeLineIndex: Int, diff: Int) {}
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

    func testOverlayViewAndGutterOverlaysExcludeFoldingGutterWidth() throws {
        let textView = PTextView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        textView.text = "func demo():\n\tvar x = 1\n\tprint(x)\n"
        textView.showLineNumbers = true
        textView.isCodeFoldingEnabled = false
        textView.gutterTrailingPadding = textView.lineMarkerSpace
        textView.setBreakpoints(new: [0, 1])
        textView.setSignalConnectionMarkers(new: [
            TextViewSignalConnectionMarker(line: 0, detailText: "Connected to ready")
        ])
        textView.layoutIfNeeded()

        XCTAssertEqual(textView.foldingGutterWidth, 0, accuracy: 0.5)
        let disabledOverlayWidth = textView.overlayView.frame.width
        XCTAssertEqual(
            disabledOverlayWidth,
            textView.safeAreaInsets.left + textView.gutterWidth,
            accuracy: 0.5
        )
        let bpView0 = try XCTUnwrap(textView.breakpointViews[0])
        let signalView0 = try XCTUnwrap(textView.signalConnectionViews[0])
        let disabledBreakpointWidth = bpView0.frame.width
        let disabledSignalMinX = signalView0.frame.minX

        textView.isCodeFoldingEnabled = true
        textView.setNeedsLayout()
        textView.layoutIfNeeded()

        XCTAssertEqual(textView.foldingGutterWidth, 24, accuracy: 0.5)
        let expectedOverlayWidth = max(0, textView.safeAreaInsets.left + textView.gutterWidth - textView.foldingGutterWidth)
        XCTAssertEqual(textView.overlayView.frame.width, expectedOverlayWidth, accuracy: 0.5)
        XCTAssertEqual(textView.overlayView.frame.width, disabledOverlayWidth, accuracy: 0.5)
        XCTAssertEqual(bpView0.frame.width, disabledBreakpointWidth, accuracy: 0.5)
        XCTAssertEqual(signalView0.frame.minX, disabledSignalMinX, accuracy: 0.5)
        XCTAssertLessThanOrEqual(bpView0.frame.maxX, textView.gutterWidth - textView.foldingGutterWidth)
        XCTAssertLessThanOrEqual(signalView0.frame.maxX, textView.gutterWidth - textView.foldingGutterWidth)
    }

    func testFoldedLinesHideAndRestoreBreakpointAndSignalViews() throws {
        let textView = PTextView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        textView.text = "func demo():\n\tvar x = 1\n\tprint(x)\npass\n"
        textView.showLineNumbers = true
        textView.isCodeFoldingEnabled = true
        textView.gutterTrailingPadding = textView.lineMarkerSpace

        let ptDelegate = MockPTextViewDelegate()
        textView.ptDelegate = ptDelegate
        let uiDelegate = MockTextViewUIDelegate()
        let coordinator = TextViewUI.TextViewCoordinator(
            text: .constant(textView.text),
            keyboardOffset: .constant(0),
            delegate: uiDelegate,
            commands: TextViewCommands(),
            includeLookupSymbol: false,
            updateKeyboardConnection: { _ in }
        )
        textView.editorDelegate = coordinator

        var hiddenLines: Set<Int> = []
        textView.lineHiddenOverride = { line in
            hiddenLines.contains(line)
        }

        textView.setBreakpoints(new: [0, 1])
        textView.setSignalConnectionMarkers(new: [
            TextViewSignalConnectionMarker(line: 0, detailText: "Header signal"),
            TextViewSignalConnectionMarker(line: 1, detailText: "Nested signal"),
        ])
        textView.layoutIfNeeded()

        let bpView0 = try XCTUnwrap(textView.breakpointViews[0])
        let bpView1 = try XCTUnwrap(textView.breakpointViews[1])
        let signalView0 = try XCTUnwrap(textView.signalConnectionViews[0])
        let signalView1 = try XCTUnwrap(textView.signalConnectionViews[1])
        let signal1Center = CGPoint(x: signalView1.frame.midX, y: signalView1.frame.midY)

        XCTAssertFalse(bpView0.isHidden)
        XCTAssertFalse(bpView1.isHidden)
        XCTAssertFalse(signalView0.isHidden)
        XCTAssertFalse(signalView1.isHidden)
        XCTAssertNotNil(ptDelegate.latestAnchors[0])
        XCTAssertNotNil(ptDelegate.latestAnchors[1])
        XCTAssertEqual(textView.signalConnectionMarkerLine(at: signal1Center), 1)

        // Collapse lines 1 and 2 and notify via TextViewCoordinator.
        hiddenLines = [1, 2]
        coordinator.textViewDidChangeCodeFolding(textView)

        XCTAssertFalse(bpView0.isHidden)
        XCTAssertTrue(bpView1.isHidden)
        XCTAssertFalse(signalView0.isHidden)
        XCTAssertTrue(signalView1.isHidden)
        XCTAssertNotNil(ptDelegate.latestAnchors[0])
        XCTAssertNil(ptDelegate.latestAnchors[1])
        XCTAssertNil(textView.signalConnectionMarkerLine(at: signal1Center))

        // Expand lines again and verify overlays & anchors are restored.
        hiddenLines = []
        coordinator.textViewDidChangeCodeFolding(textView)

        XCTAssertFalse(bpView0.isHidden)
        XCTAssertFalse(bpView1.isHidden)
        XCTAssertFalse(signalView0.isHidden)
        XCTAssertFalse(signalView1.isHidden)
        XCTAssertNotNil(ptDelegate.latestAnchors[0])
        XCTAssertNotNil(ptDelegate.latestAnchors[1])
        XCTAssertEqual(textView.signalConnectionMarkerLine(at: signal1Center), 1)
    }
}
