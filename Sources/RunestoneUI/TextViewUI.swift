//
// SwiftUI wrapper for Runestone's TextView, it additionally adds the possibility of showing
// breakpoint markers
//
// Copyright 2024 Miguel de Icaza
//
import SwiftUI
import GameController
import UIKit
import os
@_exported import Runestone

private let signalMarkerDebugEnabled: Bool = false

// Old, enable this code if needed:
//{
//    let processInfo = ProcessInfo.processInfo
//    if let env = processInfo.environment["XOGOT_DEBUG_SIGNAL_MARKERS"] {
//        return env != "0"
//    }
//#if DEBUG
//    return true
//#else
//    return processInfo.arguments.contains("--signal-markers-debug")
//#endif
//}()

private func signalMarkerDebugLog(_ message: @autoclosure () -> String) {
    guard signalMarkerDebugEnabled else { return }
    print("[SignalMarkers] \(message())")
}

public struct TextViewSignalConnectionMarker: Identifiable, Hashable, Sendable {
    public let line: Int
    public let detailText: String

    public init(line: Int, detailText: String = "") {
        self.line = line
        self.detailText = detailText
    }

    public var id: Int {
        line
    }
}

#if DEBUG
let textViewUILog = Logger(subsystem: "com.xibbon.xogot", category: "TextViewUI")
#endif

/// Keeps the text view of one document.  A new `TextViewUI` that has the same
/// store uses the kept text view again, so that the undo history, the selection
/// and the scroll position survive when SwiftUI builds the view hierarchy again
/// (for example, when the window changes size and the app changes its layout).
///
/// Give each document its own store, with the `.textViewStore(_:)` modifier.
@MainActor
public final class TextViewUIStore {
    public nonisolated init() {
        // A kept text view costs memory for as long as its document is open,
        // and a project can have many open.  Give the ones that nothing is
        // showing back when the system asks.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(releaseIfNotOnScreen),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    fileprivate var textView: PTextView?
    fileprivate var editMenuInteraction: UIEditMenuInteraction?
    fileprivate var language: TreeSitterLanguage?
    fileprivate var languageProvider: TreeSitterLanguageProvider?
    /// The coordinator of the `TextViewUI` that shows the text view now.
    fileprivate weak var owner: TextViewUI.TextViewCoordinator?

    /// Drops the kept text view when no view hierarchy holds it.
    ///
    /// A view that is still mounted keeps its undo history, its caret and its
    /// scroll position: that is what the store is for.  One that nothing shows
    /// would be rebuilt from the document anyway, so it is memory the app can
    /// return under pressure.
    @objc private func releaseIfNotOnScreen() {
        guard let view = textView, view.superview == nil else {
            return
        }
        textView = nil
        editMenuInteraction = nil
        language = nil
        languageProvider = nil
        owner = nil
    }
}

/// Hardware keyboard navigation actions targeting an active code completion popup.
public enum TextViewCompletionKeyAction: Equatable, Sendable {
    case selectPrevious
    case selectNext
    case accept
    case dismiss
}

/// Messages that are posted by the TextViewUI
public protocol TextViewUIDelegate {
    /// Callback that is invoked when the text changes and includes a handle to the TextView, so you can extract data as needed
    func uitextViewChanged (_ textView: TextView)
    /// Method invoked when the textView is created, and it gets a pointer to the underlying TextView
    func uitextViewLoaded (_ textView: TextView)
    /// Method invoked when the user tapped on the specified line in the gutter portion of the UI, usually used to toggle breakpoints on/off
    func uitextViewGutterTapped (_ textView: TextView, line: Int)
    /// Optional context menu for a secondary-click or long-press on a line in the gutter.
    func uitextViewGutterContextMenu(_ textView: TextView, line: Int, sourceView: UIView, sourceRect: CGRect) -> UIMenu?
    /// Method invoked when the user tapped a signal-connection marker in the gutter.
    func uitextViewSignalConnectionMarkerTapped (_ textView: TextView, line: Int)
    /// The user tapped on "Lookup Symbol", so perform something with the symbol that was extracted (provided in `word`)
    func uitextViewRequestWordLookup (_ textView: TextView, at: UITextPosition, word: String)
    /// Invoked when the selectionchanges
    func uitextViewDidChangeSelection (_ textView: TextView)
    /// Invoked when virtual keyboard inserts return and determines weather to insert completion as result to return
    func uitextViewTryCompletion() -> Bool
    /// Invoked when there is reason to recalculate breakpoints when lines are added or removed
    func uitextViewDidInvalidateBreakpoints(_ textView: TextView, changeLineIndex: Int, diff: Int)
    /// Invoked when lines are added or removed, including whether the edit started at column 0 of `changeLineIndex`.
    func uitextViewDidInvalidateBreakpoints(_ textView: TextView, changeLineIndex: Int, diff: Int, startsAtColumnZero: Bool)
    /// Invoked when the on-screen location of the lines flagged in `breakpoints` changes, due to
    /// scrolling, layout or text edits.  The rectangles are in the text view's viewport coordinate
    /// space (already adjusted for the scroll position), keyed by line number, and can be used to
    /// align external UI with the lines they reference.
    func uitextViewLineAnchorsChanged(_ textView: TextView, anchors: [Int: CGRect])
    /// Returns whether a code completion popup is currently active and should capture
    /// hardware keyboard navigation keys.
    func uitextViewIsCompletionActive(_ textView: TextView) -> Bool
    /// Invoked when a hardware keyboard command targets the active code completion popup.
    /// Return `true` when the action was handled.
    func uitextViewHandleCompletionKeyAction(_ textView: TextView, action: TextViewCompletionKeyAction) -> Bool
}

/// Default protocol implementaiton, does nothing
public extension TextViewUIDelegate{
    func uitextViewChanged (_ textView: TextView) {}
    func uitextViewLoaded (_ textView: TextView) {}
    func uitextViewGutterTapped (_ textView: TextView, line: Int) {}
    func uitextViewGutterContextMenu(_ textView: TextView, line: Int, sourceView: UIView, sourceRect: CGRect) -> UIMenu? {
        nil
    }
    func uitextViewSignalConnectionMarkerTapped (_ textView: TextView, line: Int) {}
    func uitextViewRequestWordLookup (_ textView: TextView, at: UITextPosition, word: String) {}
    func uitextViewDidChangeSelection (_ textView: TextView) {}
    func uitextViewTryCompletion() -> Bool { return false }
    func textViewDidInvalidateBreakpoints(_ textView: TextView, changeLineIndex: Int, diff: Int) {}
    func uitextViewDidInvalidateBreakpoints(_ textView: TextView, changeLineIndex: Int, diff: Int, startsAtColumnZero: Bool) {
        uitextViewDidInvalidateBreakpoints(textView, changeLineIndex: changeLineIndex, diff: diff)
    }
    func uitextViewLineAnchorsChanged(_ textView: TextView, anchors: [Int: CGRect]) {}
    func uitextViewIsCompletionActive(_ textView: TextView) -> Bool {
        false
    }
    func uitextViewHandleCompletionKeyAction(_ textView: TextView, action: TextViewCompletionKeyAction) -> Bool {
        false
    }
}
/// SwiftUI wrapper for RuneStone's TextView
///
/// Various properties are exposed to control the TextView externally, but for operations that can not
/// be exposed via a binding, users create a `TextViewCommands` instance and pass it here, and
/// then they can issue commands to control the `TextViewUI` in that way.
///
/// Some configuration options that can be applied include:
/// - `.language(TreeSitterLanguage?)` - to activate that particular language on the buffer
/// - `lineHeightMultiplier(Double)` - controls the height of the lines
/// - `.showSpaces(Bool)` - The text view renders invisible spaces in RuneStone
/// - `.showTabs(Bool)` - The text view renders invisible tabs when enabled. The tabsSymbol is used to render tabs.
/// - `.showLineNumbers(Bool)` - Controls whether to show line numbers in the gutter.
/// - `.highlightLine(Int?)` - If not nil, highlights this line in the editor
/// - `.characterPairs([CharacterPair])` - Character pairs are used by the editor to
/// automatically insert a trailing character when the user types the leading character.
/// - `signalConnectionMarkers` - Optional markers shown in the gutter for lines that are connected to signals.
/// - `.findInteraction(Bool)` - Controls whether the built-in find-interaction UI is shown on the TextViewUI,
/// defaults to true.
/// - `.includeLookupSymbol(Bool)` - Controls whether the "Lookup Symbol" menu is added to the text editor
public struct TextViewUI: UIViewRepresentable {
    @Environment(\.language) var language: TreeSitterLanguage?
    @Environment(\.languageProvider) var languageProvider: TreeSitterLanguageProvider?
    @Environment(\.codeFoldingEnabled) var codeFoldingEnabled: Bool
    @Environment(\.lineHeightMultiplier) var lineHeightMultiplier: Double
    @Environment(\.showSpaces) var showSpaces: Bool
    @Environment(\.showTabs) var showTabs: Bool
    @Environment(\.showLineNumbers) var showLineNumbers: Bool
    @Environment(\.highlightLine) var highlightLine: Int?
    @Environment(\.characterPairs) var characterPairs: [CharacterPair]
    @Environment(\.findInteraction) var findInteraction: Bool
    @Environment(\.includeLookupSymbol) var includeLookupSymbol: Bool
    @Environment(\.autoCorrection) var autoCorrection: TextAutoCorrection
    @Environment(\.spellChecking) var spellChecking: SpellCheckType
    @Environment(\.indentStrategy) var indentStrategy: IndentStrategy
    @Environment(\.lineWrappingEnabled) var lineWrappingEnabled: Bool
    @Environment(\.characterPairTrailingComponentDeletionMode) var characterPairTrailingComponentDeletionMode: CharacterPairTrailingComponentDeletionMode
    @Environment(\.theme) var theme: Runestone.Theme
    @Environment(\.textViewStore) var store: TextViewUIStore?
    @Binding var text: String
    @Binding var breakpoints: Set<Int>
    let disabledBreakpoints: Set<Int>
    let conditionalBreakpoints: Set<Int>
    @Binding var keyboardOffset: CGFloat
    @State var showInputAccessoryView: Bool?
    let signalConnectionMarkers: [TextViewSignalConnectionMarker]
    let commands: TextViewCommands
    let delegate: TextViewUIDelegate

    /// Creates a TextViewUI with the contents of the specified string, and it will invoke the onChange method when changes to it happen
    /// - Parameters:
    ///  - text: The text to edit, it is updated as the user makes changes to it
    ///  - commands: you create an instance of this class and pass it here, and you can then control the TextViewUI by issuing commands there
    ///  - keyboardOffset: if this is provided, the location of the keyboard offset is
    ///  - breakpoints: Optional, if set is a set of line numbers that should be flagged with a breakpoint indicator in the gutter portion of the text view
    ///  - disabledBreakpoints: Optional set of line numbers whose breakpoint marker should render in disabled style
    ///  - conditionalBreakpoints: Optional set of line numbers whose breakpoint marker should show the inner pointer indicator
    ///  - signalConnectionMarkers: Optional, if set these line numbers are shown with a signal-connection indicator in the gutter
    ///  - delegate: instance that implements the various methods required to support the TextView
    public init (
        text: Binding<String>,
        commands: TextViewCommands,
        keyboardOffset: Binding<CGFloat> = .constant(0),
        breakpoints: Binding<Set<Int>> = .constant([]),
        disabledBreakpoints: Set<Int> = [],
        conditionalBreakpoints: Set<Int> = [],
        signalConnectionMarkers: [TextViewSignalConnectionMarker] = [],
        delegate: TextViewUIDelegate
    ) {
        self._text = text
        self._keyboardOffset = keyboardOffset
        self.delegate = delegate
        self.commands = commands
        self._breakpoints = breakpoints
        self.disabledBreakpoints = disabledBreakpoints
        self.conditionalBreakpoints = conditionalBreakpoints
        self.signalConnectionMarkers = signalConnectionMarkers
    }

    public func makeUIView(context: Context) -> TextView {
        context.coordinator.store = store
        if let store, let tv = store.textView {
            return reuseUIView(tv, store: store, context: context)
        }
#if DEBUG
        textViewUILog.info("[TextViewUI] new view")
#endif
        let tv = PTextView ()
        for x in tv.interactions {
            print (x)
        }
        let menu = UIEditMenuInteraction(delegate: context.coordinator)
        tv.addInteraction(menu)
        store?.textView = tv
        store?.editMenuInteraction = menu
        store?.owner = context.coordinator
        tv.text = text
        tv.editorDelegate = context.coordinator
        tv.delegate = context.coordinator
        tv.ptDelegate = context.coordinator

        // Configuration options
        tv.backgroundColor = UIColor.systemBackground
        tv.includeLookupSymbol = context.coordinator.includeLookupSymbol
        tv.showLineNumbers = context.coordinator.showLineNumbers
        tv.lineHeightMultiplier = context.coordinator.lineHeightMultiplier
        let showSpaces = context.coordinator.showSpaces
        tv.showSpaces = showSpaces
        tv.showNonBreakingSpaces = showSpaces
        tv.showSoftLineBreaks = showSpaces
        tv.showLineBreaks = showSpaces
        tv.showTabs = context.coordinator.showTabs
        tv.highlightedLine = context.coordinator.highlightLine
        tv.autocorrectionType = switch context.coordinator.autocorrectionType {
        case .default:  UITextAutocorrectionType.default
        case .yes: UITextAutocorrectionType.yes
        case .no: UITextAutocorrectionType.no
        }
        tv.spellCheckingType = switch context.coordinator.spellcheckType {
        case .default: UITextSpellCheckingType.default
        case .yes: UITextSpellCheckingType.yes
        case .no: UITextSpellCheckingType.no
        }
        tv.indentStrategy = context.coordinator.indentStrategy
        tv.characterPairTrailingComponentDeletionMode = context.coordinator.characterPairTrailingComponentDeletionMode
        //tv.kern = 0.3
        tv.isLineWrappingEnabled = context.coordinator.lineWrappingEnabled
        context.coordinator.codeFoldingEnabled = codeFoldingEnabled
        tv.isCodeFoldingEnabled = codeFoldingEnabled
        tv.gutterMinimumCharacterCount = 3
        //tv.showPageGuide = true
        //tv.pageGuideColumn = 80
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.characterPairs = characterPairs
        tv.lineSelectionDisplayType = .line
        #if os(iOS)
            tv.inputAssistantItem.leadingBarButtonGroups = []
            tv.inputAssistantItem.trailingBarButtonGroups = []
            if GCKeyboard.coalesced == nil {
                tv.inputAccessoryView = KeyboardToolsView(textView: tv)
            }
        #endif

        delegate.uitextViewLoaded(tv)
        return tv
    }

    /// Connects a kept text view to the coordinator of this `TextViewUI`.
    /// `updateUIView` applies the configuration after this returns.
    private func reuseUIView(_ tv: PTextView, store: TextViewUIStore, context: Context) -> TextView {
#if DEBUG
        // A layout change rebuilds the view tree.  This line names the view that
        // came back, which is what keeps the undo history, the caret and the
        // scroll position; a "new view" line after a layout change is a miss.
        textViewUILog.info("""
            [TextViewUI] reused view=\(UInt(bitPattern: ObjectIdentifier(tv).hashValue), privacy: .public) \
            undo=\(tv.undoManager?.canUndo ?? false, privacy: .public) \
            chars=\(tv.text.count, privacy: .public)
            """)
#endif
        let coordinator = context.coordinator
        store.owner = coordinator
        // The text view already has this language mode; do not parse again.
        coordinator.language = store.language
        coordinator.languageProvider = store.languageProvider

        // The edit menu interaction refers to the previous coordinator.
        if let oldMenu = store.editMenuInteraction {
            tv.removeInteraction(oldMenu)
        }
        let menu = UIEditMenuInteraction(delegate: coordinator)
        tv.addInteraction(menu)
        store.editMenuInteraction = menu

        tv.editorDelegate = coordinator
        tv.delegate = coordinator
        tv.ptDelegate = coordinator
        tv.includeLookupSymbol = coordinator.includeLookupSymbol
        #if os(iOS)
            // The previous view can have removed the observers of the tools.
            if let oldTools = tv.getUnderlyingInputAccessoryView() as? KeyboardToolsView {
                oldTools.cleanup()
            }
            tv.inputAccessoryView = GCKeyboard.coalesced == nil ? KeyboardToolsView(textView: tv) : nil
            // UIKit continues to show the old accessory view until the input
            // views reload.  Do this after SwiftUI moves the text view.
            DispatchQueue.main.async { [weak tv] in
                guard let tv, tv.isFirstResponder else {
                    return
                }
                tv.reloadInputViews()
            }
        #endif

        delegate.uitextViewLoaded(tv)
        return tv
    }

    public func makeCoordinator() -> TextViewCoordinator {
        return TextViewCoordinator(text: $text, keyboardOffset: $keyboardOffset, delegate: delegate, commands: commands, includeLookupSymbol: includeLookupSymbol) { isConnected in
            self.showInputAccessoryView = !isConnected
        }
    }

    public func updateUIView(_ tv: TextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.delegate = delegate
        if let language {
            if language !== coordinator.language || languageProvider !== coordinator.languageProvider {
                tv.setLanguageMode(TreeSitterLanguageMode(language: language, languageProvider: languageProvider))
                coordinator.language = language
                coordinator.languageProvider = languageProvider
                store?.language = language
                store?.languageProvider = languageProvider
            }
        }
        coordinator.lineHeightMultiplier = lineHeightMultiplier
        tv.lineHeightMultiplier = lineHeightMultiplier
        tv.text = text
        if let ptv = tv as? PTextView {
            ptv.setBreakpoints(
                new: breakpoints,
                disabled: disabledBreakpoints,
                conditional: conditionalBreakpoints
            )
            ptv.setSignalConnectionMarkers(new: signalConnectionMarkers)
            tv.gutterTrailingPadding = ptv.lineMarkerSpace
            signalMarkerDebugLog("Runestone updateUIView markerCount=\(signalConnectionMarkers.count) lines=\(signalConnectionMarkers.map(\.line))")
        } else {
            tv.gutterTrailingPadding = 0
        }
        coordinator.commands.textView = tv
        coordinator.showSpaces = showSpaces
        tv.showSpaces = showSpaces
        tv.showNonBreakingSpaces = showSpaces
        tv.showSoftLineBreaks = showSpaces
        tv.showLineBreaks = showSpaces
        tv.autocorrectionType = switch autoCorrection {
        case .default:  UITextAutocorrectionType.default
        case .yes: UITextAutocorrectionType.yes
        case .no: UITextAutocorrectionType.no
        }
        tv.spellCheckingType = switch spellChecking {
        case .default: UITextSpellCheckingType.default
        case .yes: UITextSpellCheckingType.yes
        case .no: UITextSpellCheckingType.no
        }
        coordinator.showTabs = showTabs
        coordinator.indentStrategy = indentStrategy
        tv.indentStrategy = indentStrategy
        coordinator.characterPairTrailingComponentDeletionMode = characterPairTrailingComponentDeletionMode
        coordinator.lineWrappingEnabled = lineWrappingEnabled
        tv.showTabs = showTabs
        tv.characterPairTrailingComponentDeletionMode = characterPairTrailingComponentDeletionMode

        coordinator.showLineNumbers = showLineNumbers
        coordinator.highlightLine = highlightLine
        tv.highlightedLine = highlightLine
        tv.showLineNumbers = showLineNumbers
        tv.isLineWrappingEnabled = coordinator.lineWrappingEnabled
        coordinator.codeFoldingEnabled = codeFoldingEnabled
        if tv.isCodeFoldingEnabled != codeFoldingEnabled {
            tv.isCodeFoldingEnabled = codeFoldingEnabled
        }

        tv.characterPairs = characterPairs
        coordinator.findInteraction = findInteraction
        tv.isFindInteractionEnabled = findInteraction
        if tv.theme !== theme {
            tv.theme = theme
        }
        coordinator.commands.textView = tv
#if !os(visionOS)
        // small delay required otherwise issues with view update during view rendering occur
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let showInputAccessoryView {
                if showInputAccessoryView {
                    tv.inputAccessoryView = KeyboardToolsView(textView: tv)
                    tv.reloadInputViews()
                } else {
                    tv.inputAccessoryView = nil
                    tv.reloadInputViews()
                }
                self.showInputAccessoryView = nil
            }
        }
#endif
    }

    public static func dismantleUIView(_ uiView: TextView, coordinator: TextViewCoordinator) {
        // A newer TextViewUI shows this text view now; leave it as it is.
        if let store = coordinator.store, store.textView === uiView, store.owner !== coordinator {
            return
        }
#if !os(visionOS)
        if let toolsInputView = uiView.getUnderlyingInputAccessoryView() as? KeyboardToolsView {
            toolsInputView.cleanup()
        }
#endif
    }

    public class TextViewCoordinator: NSObject, TextViewDelegate, UIScrollViewDelegate, PTextViewDelegate, UIEditMenuInteractionDelegate {
        var language: TreeSitterLanguage? = nil
        var languageProvider: TreeSitterLanguageProvider? = nil
        var codeFoldingEnabled: Bool = false
        var lineHeightMultiplier: Double = 1.3
        var lineWrappingEnabled: Bool = true
        var showTabs: Bool = false
        var showSpaces: Bool = false
        var showLineNumbers: Bool = true
        var highlightLine: Int? = nil
        var autocorrectionType: TextAutoCorrection = .default
        var spellcheckType: SpellCheckType = .default
        var findInteraction: Bool = true
        var text: Binding<String>
        var keyboardOffset: Binding<CGFloat>
        var includeLookupSymbol: Bool
        var delegate: TextViewUIDelegate
        let commands: TextViewCommands
        var lastEnd: UITextPosition?
        var indentStrategy: IndentStrategy = .tab(length: 4)
        var characterPairTrailingComponentDeletionMode: CharacterPairTrailingComponentDeletionMode = .immediatelyFollowingLeadingComponent
        var updateKeyboardConnection: (Bool) -> ()
        /// The store of the text view, if the text view is kept.
        var store: TextViewUIStore?

        init (text: Binding<String>, keyboardOffset: Binding<CGFloat>, delegate: TextViewUIDelegate, commands: TextViewCommands, includeLookupSymbol: Bool, updateKeyboardConnection: @escaping (Bool) -> ()) {
            self.text = text
            self.keyboardOffset = keyboardOffset
            self.delegate = delegate
            self.commands = commands
            self.includeLookupSymbol = includeLookupSymbol
            self.updateKeyboardConnection = updateKeyboardConnection
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(keyboardDidConnect),
                name: .GCKeyboardDidConnect,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(keyboardDidDisconnect),
                name: .GCKeyboardDidDisconnect,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self, name: .GCKeyboardDidConnect, object: nil)
            NotificationCenter.default.removeObserver(self, name: .GCKeyboardDidDisconnect, object: nil)
        }

        @objc private func keyboardDidConnect(notification: Notification) {
            updateKeyboardConnection(true)
        }

        @objc private func keyboardDidDisconnect(notification: Notification) {
            updateKeyboardConnection(false)
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let pt = scrollView as? PTextView else { return }
            pt.overlayView.frame.origin.y = scrollView.contentOffset.y
            pt.publishLineAnchors()
        }

        public func textViewDidChange(_ textView: TextView) {
            let newText = textView.text
            text.wrappedValue =  newText
            delegate.uitextViewChanged(textView)

            if let last = lastEnd {
                switch textView.compare(last, to: textView.endOfDocument) {
                case .orderedAscending:
                    break
                case .orderedDescending:
                    (textView as? PTextView)?.updateBreakpointView()
                case .orderedSame:
                    break
                }
            } else {
                (textView as? PTextView)?.updateBreakpointView()
            }
            self.lastEnd = textView.endOfDocument
            // This is the code that you would need to extract location information:
            //            var region: CGRect? = nil
            //
            //            if let r = textView.selectedTextRange {
            //                region = textView.firstRect(for: r)
            //            }
            //            let range = textView.selectedRange
            //            let start = textView.textLocation(at: range.location)
            //            let end = textView.textLocation(at: range.location + range.length)
            //            guard let start, let end else {
            //                // If this happened, something very wrong went on
            //                print ("Start and end were not resolved out of the \(range) returned by TextView on textViewChange")
            //                return
            //            }
            //            onChange (textView, newText, region, (start, end))
        }

        public func textViewDidChangeSelection (_ textView: TextView) {
            delegate.uitextViewDidChangeSelection(textView)
        }

        public func textView(_ textView: TextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            //print ("Range is: loc: \(range.location) len: \(range.length)")

            return true
        }

        func lookup(_ textView: PTextView, at: UITextPosition, word: String) {
            delegate.uitextViewRequestWordLookup(textView, at: at, word: word)
        }

        func updateKeyboardLocation (_ textView: PTextView, _ location: CGFloat) {
            keyboardOffset.wrappedValue = location - textView.contentOffset.y
        }

        func lineAnchorsChanged(_ textView: PTextView, anchors: [Int: CGRect]) {
            delegate.uitextViewLineAnchorsChanged(textView, anchors: anchors)
        }

        func isCompletionActive(_ textView: PTextView) -> Bool {
            delegate.uitextViewIsCompletionActive(textView)
        }

        func handleCompletionKeyAction(_ textView: PTextView, action: TextViewCompletionKeyAction) -> Bool {
            delegate.uitextViewHandleCompletionKeyAction(textView, action: action)
        }

        public func textView(_ textView: TextView, canReplaceTextIn highlightedRange: HighlightedRange) -> Bool {
            return true
        }

        public func textViewTryCompletion() -> Bool {
            return delegate.uitextViewTryCompletion()
        }

        public func textViewIndent(_ textView: TextView, undo: Bool) {
            if undo {
                textView.shiftLeft()
            } else {
                textView.shiftRight()
            }
        }

        public func textViewDidInvalidateBreakpoints(_ textView: TextView, changeLineIndex: Int, diff: Int) {
            delegate.uitextViewDidInvalidateBreakpoints(textView, changeLineIndex: changeLineIndex, diff: diff)
        }

        public func textViewDidInvalidateBreakpoints(
            _ textView: TextView,
            changeLineIndex: Int,
            diff: Int,
            startsAtColumnZero: Bool
        ) {
            delegate.uitextViewDidInvalidateBreakpoints(
                textView,
                changeLineIndex: changeLineIndex,
                diff: diff,
                startsAtColumnZero: startsAtColumnZero
            )
        }

        public func textViewDidChangeCodeFolding(_ textView: TextView) {
            guard let ptv = textView as? PTextView else {
                return
            }
            ptv.updateBreakpointView()
            ptv.updateSignalConnectionViews()
            ptv.publishLineAnchors()
        }
    }
}

/// The autocorrection behavior of TextViewUI
public enum TextAutoCorrection {
    /// Specifies an appropriate autocorrection behavior for the current script system.
    case `default`
    /// Enables autocorrection behavior.
    case yes
    /// Disables autocorrection behavior.
    case no

}

/// The spell-checking style for the TextViewUI
public enum SpellCheckType {
    /// Specifies the default spell checking behavior
    case `default`
    /// Enables spell-checking behavior.
    case yes
    /// Disables spell-checking behavior.
    case no
}

extension EnvironmentValues {
    @Entry public var language: TreeSitterLanguage? = nil
    @Entry public var languageProvider: TreeSitterLanguageProvider? = nil
    @Entry public var codeFoldingEnabled: Bool = false
    @Entry public var lineHeightMultiplier: Double = 1.0
    @Entry public var showSpaces: Bool = false
    @Entry public var showTabs: Bool = false
    @Entry public var showLineNumbers: Bool = true
    @Entry public var includeLookupSymbol: Bool = false
    @Entry public var highlightLine: Int? = nil
    @Entry public var textViewStore: TextViewUIStore? = nil
    @Entry public var lineWrappingEnabled: Bool = true
    @Entry public var characterPairs: [CharacterPair] = []
    @Entry public var findInteraction: Bool = true
    @Entry public var globalWidth: CGFloat = 0.0
    @Entry public var spellChecking: SpellCheckType = .default
    @Entry public var autoCorrection: TextAutoCorrection = .default
    @Entry public var indentStrategy: IndentStrategy = .tab(length: 4)
    @Entry public var characterPairTrailingComponentDeletionMode: CharacterPairTrailingComponentDeletionMode = .disabled
    @Entry public var theme: Runestone.Theme = DefaultTheme()
}

extension View {
    /// Used to choose the indentation and coloring tree sitter for the text in the UI
    public func language(_ language: TreeSitterLanguage?) -> some View {
        environment(\.language, language)
    }

    /// Provides embedded Tree-sitter languages (for example inside Markdown fenced code blocks).
    public func languageProvider(_ value: TreeSitterLanguageProvider?) -> some View {
        environment(\.languageProvider, value)
    }

    /// Controls whether code folding is enabled in the gutter.
    public func codeFoldingEnabled(_ value: Bool) -> some View {
        environment(\.codeFoldingEnabled, value)
    }

    /// The line-height is multiplied with the value.
    public func lineHeightMultiplier (_ value: Double) -> some View {
        environment(\.lineHeightMultiplier, value)
    }

    /// The text view renders invisible spaces in RuneStone
    public func showSpaces (_ value: Bool) -> some View {
        environment(\.showSpaces, value)
    }

    /// The text view renders invisible tabs when enabled. The tabsSymbol is used to render tabs.
    public func showTabs (_ value: Bool) -> some View {
        environment(\.showTabs, value)
    }

    /// Enable to show line numbers in the gutter.
    public func showLineNumbers (_ value: Bool) -> some View {
        environment(\.showLineNumbers, value)
    }

    /// If not nil, highlights this line in the editor
    public func highlightLine (_ value: Int?) -> some View {
        environment(\.highlightLine, value)
    }

    /// Keeps the text view in `store`, so that a new view for the same
    /// document keeps the undo history, the selection and the scroll position.
    public func textViewStore (_ store: TextViewUIStore?) -> some View {
        environment(\.textViewStore, store)
    }

    /// Controls whether the "Lookup Symbol" menu is added to the text editor
    public func includeLookupSymbol (_ value: Bool) -> some View {
        environment(\.includeLookupSymbol, value)
    }

    /// Character pairs are used by the editor to automatically insert a trailing character when the user types the leading character.
    /// Common usages of this includes the " character to surround strings and { } to surround a scope.
    public func characterPairs (_ value: [CharacterPair]) -> some View {
        environment(\.characterPairs, value)
    }

    /// When line wrapping is disabled, users can scroll the text view horizontally to see the entire line.
    public func lineWrappingEnabled(_ value: Bool) -> some View {
        environment(\.lineWrappingEnabled, value)
    }

    /// Controls whether the built-in find-interaction UI is shown on the TextViewUI, defaults to true.
    /// If you set this to false, you can not request the find UI from it.
    public func findInteraction (_ enable: Bool) -> some View {
        environment(\.findInteraction, enable)
    }

    /// Controls the spell checking used by the TextViewUI
    public func spellChecking(_ value: SpellCheckType) -> some View {
        environment(\.spellChecking, value)
    }

    /// Controls the autocorrection used by the TextViewUI
    public func autoCorrection(_ value: TextAutoCorrection) -> some View {
        environment(\.autoCorrection, value)
    }

    /// Strategy to use when indenting text, defaults to tabs using 4 spaces to be rendered
    public func indentStrategy(_ value: IndentStrategy) -> some View {
        environment(\.indentStrategy, value)
    }

    /// Determines what should happen to the trailing component of a character pair when deleting the leading component.
    public func characterPairTrailingComponentDeletionMode(_ value: CharacterPairTrailingComponentDeletionMode) -> some View {
        environment(\.characterPairTrailingComponentDeletionMode, value)
    }

    /// Injects Runestone theme to environment
    public func theme(_ value: Runestone.Theme) -> some View {
        environment(\.theme, value)
    }
}

/// Create an instance of this variable to trigger various actions on the TextView externally
/// you pass a binding to this value, and then call methods of this to trigger certain actions.
public class TextViewCommands {
    public init () {
    }

    public var keyboardAnchor: UIView?

    /// The textview that provides the backing services
    public weak var textView: TextView? {
        didSet {
            if let textView, pendingTextView.count > 0 {
                DispatchQueue.main.async {
                    let copyPendingTasks = self.pendingTextView
                    self.pendingTextView = []
                    for callback in copyPendingTasks {
                        callback(textView)
                    }
                }
            }
        }
    }

    var pendingTextView: [(TextView) -> ()] = []

    /// The TextView might not be instantiated when your code runs, use this to call a method when the textView is realized
    public func onTextViewReady(callback: @escaping (TextView)->()) {
        if let textView {
            callback(textView)
        } else {
            pendingTextView.append(callback)
        }
    }

    /// Requests that the TextView navigates to the specified line
    public func requestGoto(line: Int, completion: (() -> ())? = nil) {
        onTextViewReady { textView in
            if textView.goToLine(line) {
                // For some reason goToLine does not always update the cursor position,
                // not really a problem, because textView.goToLine already does this
                // same thing for another workaround related to the caret position
                if textView.isFirstResponder {
                    textView.resignFirstResponder()
                    textView.becomeFirstResponder()
                }
                if let completion {
                    completion()
                }
            }
        }
    }
    
    public func becomeFirstResponder() {
        textView?.becomeFirstResponder()
    }

    /// Requests that the find UI is shown
    public func requestFind() {
        textView?.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    /// Requests that the find and replace UI is shown
    public func requestFindAndReplace() {
        textView?.findInteraction?.presentFindNavigator(showingReplace: true)
    }

    /// Returns the position in a document that is closest to a specified point.
    public func closestPosition (to point: CGPoint) -> UITextPosition? {
        return textView?.closestPosition(to: point)
    }

    /// Returns the range between two text positions.
    public func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
        return textView?.textRange(from: from, to: to)
    }

    /// Replaces the text that is in the specified range.
    public func replace(_ range: UITextRange, withText text: String) {
        textView?.replace(range, withText: text)
    }

    /// Replaces the `text` in the specified `line` with the provided `withText`, the line is matched based on the .regularExpression/.caseInsensitive bits in NSString.CompareOptions, other options are ignored
    public func replaceTextAt (line: Int, text: String, withText: String, options: NSString.CompareOptions) {
        guard let textView else { return }
        guard let lineLoc = textView.location(at: TextLocation(lineNumber: line, column: 0)),
              let endLocP1 = textView.location(at: TextLocation(lineNumber: line+1, column: 0)),
              endLocP1 > 0 else {
            return
        }
        let sq = SearchQuery(text: text, matchMethod: options.contains(.regularExpression) ? .regularExpression : .contains, isCaseSensitive: !options.contains(.caseInsensitive), range: NSRange(location: lineLoc, length: endLocP1-lineLoc))
        let results = textView.search(for: sq, replacingMatchesWith: withText)

        // TODO: we currently only handle in the UI the first element of a match, not multiple elements per line
        guard let op = results.first else {
            return
        }
        let batch = BatchReplaceSet(replacements: [BatchReplaceSet.Replacement(range: op.range, text: op.replacementText)])
        textView.replaceText(in: batch)
    }

    /// The current selection range of the text view as a UITextRange.
    public var selectedTextRange: UITextRange? {
        get {
            textView?.selectedTextRange
        }
        set {
            textView?.selectedTextRange = newValue
        }
    }

    public func toggleInlineComment(_ delimiter: String) {
        textView?.toggleInlineComment(delimiter)
    }

    public func indent() {
        textView?.shiftRight()
    }

    public func unIdent() {
        textView?.shiftLeft()
    }
    
    public func getBufferInfo() -> (currentLine: Int?, lineCount: Int)? {
        guard let textView else { return nil }
        
        let loc = textView.textLocation(at: textView.selectedRange.location)
        return (loc?.lineNumber ?? nil, textView.lineCount())
    }
}

protocol PTextViewDelegate: AnyObject {
    func updateKeyboardLocation(_ textView: PTextView, _ location: CGFloat)
    func lookup(_ textView: PTextView, at: UITextPosition, word: String)
    func lineAnchorsChanged(_ textView: PTextView, anchors: [Int: CGRect])
    func isCompletionActive(_ textView: PTextView) -> Bool
    func handleCompletionKeyAction(_ textView: PTextView, action: TextViewCompletionKeyAction) -> Bool
}

/// This is a subclass of TextView, which I use to implement the breakpoint features
class PTextView: TextView {
    // We put the breakpoint symbols here, under the line number text
    var underlayView: UIView
    var keyboardAnchor: KeyboardAnchorView
    private var keyboardAnchorBottomConstraint: NSLayoutConstraint?
    var includeLookupSymbol: Bool

    // We put the tap handler here, over the view, on the gutter
    var overlayView: OverlayView
    weak var ptDelegate: PTextViewDelegate?

    /// Test seam used by RunestoneUITests when no host window is present.
    /// Nil in production, where live `isFirstResponder` and `markedTextRange` are read.
    var completionKeyResponderStateProvider: (() -> (isFirstResponder: Bool, hasMarkedText: Bool))?

    /// Test seam used by RunestoneUITests to simulate collapsed fold ranges without
    /// bundling a Tree-sitter grammar inside RunestoneUI. Nil in production, where
    /// Runestone's `TextView.isLineHidden(_:)` is queried directly.
    var lineHiddenOverride: ((Int) -> Bool)?

    private func isLineFoldedHidden(_ lineIndex: Int) -> Bool {
        if let lineHiddenOverride {
            return lineHiddenOverride(lineIndex)
        }
        return isLineHidden(lineIndex)
    }

    private lazy var completionKeyCommands: [UIKeyCommand] = {
        let specs: [(input: String, action: Selector, repeatable: Bool)] = [
            (UIKeyCommand.inputDownArrow, #selector(completionSelectNext(_:)), true),
            (UIKeyCommand.inputUpArrow, #selector(completionSelectPrevious(_:)), true),
            ("\r", #selector(completionAccept(_:)), false),
            ("\t", #selector(completionAccept(_:)), false),
            (UIKeyCommand.inputEscape, #selector(completionDismiss(_:)), false),
        ]
        return specs.map { spec in
            let command = UIKeyCommand(input: spec.input, modifierFlags: [], action: spec.action)
            command.wantsPriorityOverSystemBehavior = true
            command.allowsAutomaticLocalization = false
            command.allowsAutomaticMirroring = false
            if #available(iOS 26.0, visionOS 26.0, *) {
                command.repeatBehavior = spec.repeatable ? .repeatable : .nonRepeatable
            }
            return command
        }
    }()

    private static let completionKeySelectors: Set<Selector> = [
        #selector(completionSelectNext(_:)),
        #selector(completionSelectPrevious(_:)),
        #selector(completionAccept(_:)),
        #selector(completionDismiss(_:)),
    ]

    static func shouldInterceptCompletionKeys(
        isFirstResponder: Bool,
        hasMarkedText: Bool,
        isCompletionActive: Bool
    ) -> Bool {
        guard isFirstResponder, !hasMarkedText else {
            return false
        }
        return isCompletionActive
    }

    private var shouldInterceptCompletionKeys: Bool {
        let state = completionKeyResponderStateProvider?() ?? (
            isFirstResponder: isFirstResponder,
            hasMarkedText: markedTextRange != nil
        )
        let isActive = ptDelegate?.isCompletionActive(self) ?? false
        return Self.shouldInterceptCompletionKeys(
            isFirstResponder: state.isFirstResponder,
            hasMarkedText: state.hasMarkedText,
            isCompletionActive: isActive
        )
    }

    var lineMarkerSpace: CGFloat {
        let f = theme.font
        return f.ascender + abs(f.descender) + f.leading
    }

    override var keyCommands: [UIKeyCommand]? {
        let base = super.keyCommands ?? []
        guard shouldInterceptCompletionKeys else {
            return base.isEmpty ? nil : base
        }
        return completionKeyCommands + base
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if Self.completionKeySelectors.contains(action) {
            return shouldInterceptCompletionKeys
        }
        let v = super.canPerformAction(action, withSender: sender)
        //print ("Can perform \(action) -> \(v)")
        return v
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if shouldInterceptCompletionKeys {
            let hasHorizontalArrow = presses.contains { press in
                guard let key = press.key else {
                    return false
                }
                return key.keyCode == .keyboardLeftArrow || key.keyCode == .keyboardRightArrow
            }
            if hasHorizontalArrow {
                _ = ptDelegate?.handleCompletionKeyAction(self, action: .dismiss)
            }
        }
        super.pressesBegan(presses, with: event)
    }

    @objc private func completionSelectNext(_ sender: UIKeyCommand) {
        _ = ptDelegate?.handleCompletionKeyAction(self, action: .selectNext)
    }

    @objc private func completionSelectPrevious(_ sender: UIKeyCommand) {
        _ = ptDelegate?.handleCompletionKeyAction(self, action: .selectPrevious)
    }

    @objc private func completionAccept(_ sender: UIKeyCommand) {
        _ = ptDelegate?.handleCompletionKeyAction(self, action: .accept)
    }

    @objc private func completionDismiss(_ sender: UIKeyCommand) {
        _ = ptDelegate?.handleCompletionKeyAction(self, action: .dismiss)
    }

    func getWordUnderSelection(pos: UITextRange) -> String? {
        if let left = tokenizer.position(from: pos.start, toBoundary: .word, inDirection: .layout(.left)),
           let right = tokenizer.position(from: pos.start, toBoundary: .word, inDirection: .layout(.right)),
           let range = textRange(from: left, to: right),
           let text = text(in: range) {
            return text
        }
        return nil
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        builder.remove(menu: .autoFill)
        builder.remove(menu: .share)

        if includeLookupSymbol {
            if let selection = selectedTextRange, let word = getWordUnderSelection (pos: selection) {
                // Need to callout and determine if this is:
                // * Needs a lookup option

                let action = UIAction(title: String(localized: .lookupSymbol)) { action in
                    self.ptDelegate?.lookup(self, at: selection.start, word: word)
                }
                builder.replace(menu: .lookup, with: UIMenu(title: "", image: nil, identifier: nil, options: [.displayInline], children: [action]))
            }
        } else {
            builder.remove(menu: .lookup)
        }
    }

    // This class exists just so that we can get nice information at debug time
    class BreakpointView: UIView {
    }

    /// Tap recognizer for the gutter that fails once a press is held too long or drifts,
    /// so long-press attempts to open the breakpoint context menu never accidentally toggle
    /// breakpoints when the user lifts their finger.
    final class GutterTapGestureRecognizer: UITapGestureRecognizer {
        var maximumPressDuration: TimeInterval = 0.25
        var maximumMovement: CGFloat = 12

        private var cancelTimer: Timer?
        private var initialLocation: CGPoint?

        override var state: UIGestureRecognizer.State {
            didSet {
                if state != oldValue {
                    invalidateTimer()
                }
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            initialLocation = touches.first?.location(in: view)
            invalidateTimer()
            scheduleTimer()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesMoved(touches, with: event)
            guard let initialLocation, let current = touches.first?.location(in: view) else {
                return
            }
            let dx = current.x - initialLocation.x
            let dy = current.y - initialLocation.y
            if dx * dx + dy * dy > maximumMovement * maximumMovement {
                failTap()
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            invalidateTimer()
            super.touchesEnded(touches, with: event)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            invalidateTimer()
            super.touchesCancelled(touches, with: event)
        }

        override func reset() {
            invalidateTimer()
            initialLocation = nil
            super.reset()
        }

        @objc private func failTap() {
            invalidateTimer()
            if state == .possible {
                state = .failed
            } else {
                state = .cancelled
            }
        }

        private func scheduleTimer() {
            cancelTimer = .scheduledTimer(
                timeInterval: maximumPressDuration,
                target: self,
                selector: #selector(failTap),
                userInfo: nil,
                repeats: false
            )
        }

        private func invalidateTimer() {
            cancelTimer?.invalidate()
            cancelTimer = nil
        }
    }

    // We put this window on top of the textview, so we can capture taps and context menus
    // on the gutter without interfering with Runestone's text-selection gestures.
    class OverlayView: UIView, UIContextMenuInteractionDelegate {
        weak var container: PTextView?
        private(set) var tapRecognizer: GutterTapGestureRecognizer?
        private var activePreviewLine: Int?
        private var previewSnapshotView: UIView?
        private let menuAnchorView: UIView = {
            let view = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 20))
            view.backgroundColor = .clear
            view.layer.cornerRadius = 5
            view.isUserInteractionEnabled = false
            return view
        }()

        override init (frame: CGRect) {
            self.container = nil
            super.init (frame: frame)

            // To debug if the view is in the right place, you can use this
            // backgroundColor = UIColor (red: 0.5, green: 0.0, blue: 0.0, alpha: 0.5)
            backgroundColor = UIColor.clear
            isUserInteractionEnabled = true
            addSubview(menuAnchorView)

            let tap = GutterTapGestureRecognizer(target: self, action: #selector(gutterTapped))
            tapRecognizer = tap
            addGestureRecognizer(tap)
            addInteraction(UIContextMenuInteraction(delegate: self))
        }

        required init?(coder: NSCoder) {
            fatalError()
        }

        private func lineNumber(at location: CGPoint) -> Int? {
            guard let container else {
                return nil
            }
            guard let tapLocation = container.closestPosition(
                to: CGPoint(x: location.x, y: location.y + container.contentOffset.y)
            ) else {
                return nil
            }
            let tapOffset = container.offset(from: container.beginningOfDocument, to: tapLocation)
            return container.textLocation(at: tapOffset)?.lineNumber
        }

        @objc
        func gutterTapped (sender: UITapGestureRecognizer) {
            guard let container else {
                return
            }
            guard let coordinator = container.editorDelegate as? TextViewUI.TextViewCoordinator else {
                return
            }
            guard sender.state == .ended else {
                return
            }
            let location = sender.location (in: self)
            if let line = container.signalConnectionMarkerLine(at: location) {
                coordinator.delegate.uitextViewSignalConnectionMarkerTapped(container, line: line)
                return
            }
            if let line = lineNumber(at: location) {
                coordinator.delegate.uitextViewGutterTapped(container, line: line)
            }
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let container,
                  let coordinator = container.editorDelegate as? TextViewUI.TextViewCoordinator else {
                return nil
            }
            if container.signalConnectionMarkerLine(at: location) != nil {
                return nil
            }
            guard let line = lineNumber(at: location) else {
                return nil
            }
            clearPreviewHighlight()
            let sourceRect = lineAnchorRect(for: line, fallbackLocation: location)
            menuAnchorView.frame = sourceRect
            activePreviewLine = line
            guard let menu = coordinator.delegate.uitextViewGutterContextMenu(
                container,
                line: line,
                sourceView: self,
                sourceRect: sourceRect
            ) else {
                activePreviewLine = nil
                return nil
            }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                menu
            }
        }

        private func lineAnchorRect(for line: Int, fallbackLocation: CGPoint) -> CGRect {
            if let container {
                let tl = TextLocation(lineNumber: line, column: 0)
                if let loc = container.location(at: tl),
                   let pos = container.position(from: container.beginningOfDocument, offset: loc) {
                    let caret = container.caretRect(for: pos)
                    let y = caret.minY - container.contentOffset.y
                    if caret.height > 0 {
                        return CGRect(
                            x: 0,
                            y: max(0, y),
                            width: max(bounds.width, 1),
                            height: caret.height
                        )
                    }
                }
            }
            return CGRect(
                x: 0,
                y: max(0, fallbackLocation.y - 10),
                width: max(bounds.width, 1),
                height: 20
            )
        }

        private func clearPreviewHighlight() {
            previewSnapshotView?.removeFromSuperview()
            previewSnapshotView = nil
            menuAnchorView.backgroundColor = .clear
        }

        private func makeMenuPreview(forHighlight: Bool) -> UITargetedPreview? {
            guard menuAnchorView.window != nil else {
                return nil
            }
            clearPreviewHighlight()
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear

            if forHighlight,
               let container,
               let line = activePreviewLine,
               let bpView = container.breakpointViews[line],
               !bpView.isHidden,
               bpView.window != nil {
                // Snapshot the composite gutter badge (ribbon + line number + indicator) so
                // Haptic Touch lifts the full breakpoint badge with its pointed silhouette.
                let rectInOverlay = convert(bpView.bounds, from: bpView)
                let rectInContainer = container.convert(bpView.bounds, from: bpView)
                menuAnchorView.frame = rectInOverlay
                if let snapshot = container.resizableSnapshotView(
                    from: rectInContainer,
                    afterScreenUpdates: false,
                    withCapInsets: .zero
                ) {
                    snapshot.frame = menuAnchorView.bounds
                    snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    snapshot.isUserInteractionEnabled = false
                    menuAnchorView.addSubview(snapshot)
                    previewSnapshotView = snapshot
                }
                parameters.visiblePath = bpView.ribbonPath(in: menuAnchorView.bounds)
                return UITargetedPreview(view: menuAnchorView, parameters: parameters)
            }

            if forHighlight {
                menuAnchorView.backgroundColor = UIColor.tintColor.withAlphaComponent(0.24)
            } else {
                parameters.shadowPath = UIBezierPath()
            }
            parameters.visiblePath = UIBezierPath(roundedRect: menuAnchorView.bounds, cornerRadius: 5)
            return UITargetedPreview(view: menuAnchorView, parameters: parameters)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            highlightPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            makeMenuPreview(forHighlight: true)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            dismissalPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            makeMenuPreview(forHighlight: false)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            if let tapRecognizer, tapRecognizer.isEnabled {
                tapRecognizer.isEnabled = false
                tapRecognizer.isEnabled = true
            }
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            let clearHighlight = { [weak self] in
                self?.clearPreviewHighlight()
                self?.activePreviewLine = nil
            }
            if let animator {
                animator.addCompletion(clearHighlight)
            } else {
                clearHighlight()
            }
        }
    }

    /// This view sole purpose is to track the location of the bottom we can render on
    class KeyboardAnchorView: UIView {
        weak var container: PTextView? = nil

        public override var frame: CGRect {
            get {
                super.frame
            }
            set {
                super.frame = newValue
                if let container {
                    container.ptDelegate?.updateKeyboardLocation(container, frame.minY)
                }
            }
        }
        public override var bounds: CGRect {
            get {
                super.bounds
            }
            set {
                super.bounds = newValue
                if let container {
                    container.ptDelegate?.updateKeyboardLocation(container, frame.minY)
                }
            }
        }
    }

    override public init(frame: CGRect) {
        underlayView = BreakpointView(frame: frame)
        underlayView.backgroundColor = UIColor.clear
        overlayView = OverlayView (frame: frame)
        keyboardAnchor = KeyboardAnchorView()
        keyboardAnchor.backgroundColor = .red
        keyboardAnchor.translatesAutoresizingMaskIntoConstraints = false
        includeLookupSymbol = false
        super.init (frame: frame)
        overlayView.container = self
        keyboardAnchor.container = self
        addSubview(overlayView)
        addSubview(keyboardAnchor)

        NSLayoutConstraint.activate([
            keyboardAnchor.leadingAnchor.constraint(equalTo: leadingAnchor),
            keyboardAnchor.trailingAnchor.constraint(equalTo: trailingAnchor),
            keyboardAnchor.heightAnchor.constraint(equalToConstant: 10),
            keyboardAnchor.widthAnchor.constraint(equalToConstant: 10)
        ])
        updateKeyboardAnchorConstraint()
    }

    public required init?(coder: NSCoder) {
        fatalError("Not implemented")
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        updateKeyboardAnchorConstraint()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let f = frame
        overlayView.frame = CGRect(
            x: 0,
            y: contentOffset.y,
            width: max(0, safeAreaInsets.left + gutterWidth - foldingGutterWidth),
            height: f.height
        )

        let host = lineNumbersContainerView
        if underlayView.superview == nil {
            underlayView.frame = host.frame
            host.addSubview(underlayView)
        }
        underlayView.frame = host.frame

        bringSubviewToFront(overlayView)
        updateBreakpointView()
        updateSignalConnectionViews()
        publishLineAnchors()
    }

    private func updateKeyboardAnchorConstraint() {
        keyboardAnchorBottomConstraint?.isActive = false
        keyboardAnchorBottomConstraint = nil
        guard let window else {
            return
        }

        // Anchor the keyboard marker to the window so we avoid mixing layout guides from different view hierarchies.
        let constraint = keyboardAnchor.bottomAnchor.constraint(equalTo: window.keyboardLayoutGuide.topAnchor)
        constraint.isActive = true
        keyboardAnchorBottomConstraint = constraint
    }

    var breakpointViews: [Int: PointedRectangleView] = [:]
    var disabledBreakpoints: Set<Int> = []
    var conditionalBreakpoints: Set<Int> = []
    var signalConnectionMarkers: [Int: TextViewSignalConnectionMarker] = [:]
    var signalConnectionViews: [Int: UIView] = [:]


    func setBreakpoints (
        new: Set<Int>,
        disabled: Set<Int> = [],
        conditional: Set<Int> = []
    ) {
        let removed = breakpoints.subtracting(new)
        for line in removed {
            if let view = breakpointViews [line] {
                view.removeFromSuperview()
                breakpointViews.removeValue(forKey: line)
            }
        }
        let added = new.subtracting(breakpoints)
        let styleChanged = disabled != disabledBreakpoints || conditional != conditionalBreakpoints
        self.breakpoints = new
        self.disabledBreakpoints = disabled
        self.conditionalBreakpoints = conditional
        updateBreakpointView(for: styleChanged ? new : added)
        publishLineAnchors()
    }

    /// The viewport-relative line rectangles that were most recently reported via the delegate,
    /// used to avoid flooding the delegate with redundant updates while scrolling.
    var lastPublishedLineAnchors: [Int: CGRect] = [:]

    /// Computes the viewport-relative rectangle of every line in `breakpoints` and reports the
    /// set to the delegate when it differs from the last reported value.  This is invoked from
    /// `layoutSubviews`, which UIScrollView triggers on every scroll, resize or text edit, so
    /// external UI tracking these lines stays glued to them.
    func publishLineAnchors() {
        var anchors: [Int: CGRect] = [:]
        for line in breakpoints {
            if isLineFoldedHidden(line) {
                continue
            }
            let tl = TextLocation(lineNumber: line, column: 0)
            guard let loc = location(at: tl),
                  let p = position(from: beginningOfDocument, offset: loc) else {
                continue
            }
            // caretRect is in content coordinates; shift by the scroll position to
            // get the location in the viewport.
            anchors[line] = caretRect(for: p).offsetBy(dx: 0, dy: -contentOffset.y)
        }
        if anchors != lastPublishedLineAnchors {
            lastPublishedLineAnchors = anchors
            ptDelegate?.lineAnchorsChanged(self, anchors: anchors)
        }
    }

    func setSignalConnectionMarkers(new: [TextViewSignalConnectionMarker]) {
        var updatedMarkers: [Int: TextViewSignalConnectionMarker] = [:]
        for marker in new where marker.line >= 0 {
            updatedMarkers[marker.line] = marker
        }
        signalMarkerDebugLog("Runestone setSignalConnectionMarkers count=\(updatedMarkers.count) lines=\(updatedMarkers.keys.sorted())")

        let removed = Set(signalConnectionMarkers.keys).subtracting(updatedMarkers.keys)
        for line in removed {
            if let view = signalConnectionViews[line] {
                view.removeFromSuperview()
                signalConnectionViews.removeValue(forKey: line)
            }
        }

        signalConnectionMarkers = updatedMarkers
        updateSignalConnectionViews(for: Set(updatedMarkers.keys))
        updateBreakpointView()
    }

    func updateBreakpointView() {
        updateBreakpointView(for: breakpoints)
    }

    func updateBreakpointView (for breakpoints: Set<Int>) {
        for bpLine in breakpoints {
            if isLineFoldedHidden(bpLine) {
                breakpointViews[bpLine]?.isHidden = true
                continue
            }
            let tl = TextLocation (lineNumber: bpLine, column: 0)
            guard let loc = location(at: tl) else {
                if let v = breakpointViews.removeValue(forKey: bpLine) {
                    v.removeFromSuperview()
                }
                continue
            }
            guard let p = position(from: beginningOfDocument, offset: loc) else {
                if let v = breakpointViews.removeValue(forKey: bpLine) {
                    v.removeFromSuperview()
                }
                continue
            }
            let rect = caretRect(for: p)
            let bpFrame = CGRect(
                x: gutterLeadingPadding,
                y: rect.minY,
                width: max(0, gutterWidth - foldingGutterWidth - gutterLeadingPadding - 5 - reservedWidthForSignalMarker(on: bpLine, lineHeight: rect.height)),
                height: rect.height
            )
            let isDisabled = disabledBreakpoints.contains(bpLine)
            let isConditional = conditionalBreakpoints.contains(bpLine)
            if let bpView = breakpointViews [bpLine] {
                bpView.isHidden = false
                bpView.frame = bpFrame
                bpView.updateAppearance(isDisabled: isDisabled, isConditional: isConditional)
            } else {
                let prv = PointedRectangleView(frame: bpFrame)
                prv.isHidden = false
                prv.backgroundColor = UIColor.clear
                prv.updateAppearance(isDisabled: isDisabled, isConditional: isConditional)
                underlayView.addSubview(prv)
                breakpointViews [bpLine] = prv
            }
        }
    }

    func updateSignalConnectionViews() {
        updateSignalConnectionViews(for: Set(signalConnectionMarkers.keys))
    }

    func updateSignalConnectionViews(for lines: Set<Int>) {
        for line in lines {
            guard let marker = signalConnectionMarkers[line] else {
                if let view = signalConnectionViews.removeValue(forKey: line) {
                    view.removeFromSuperview()
                }
                continue
            }
            if isLineFoldedHidden(line) {
                signalConnectionViews[line]?.isHidden = true
                continue
            }
            let tl = TextLocation(lineNumber: line, column: 0)
            guard let loc = location(at: tl),
                  let position = position(from: beginningOfDocument, offset: loc) else {
                signalMarkerDebugLog("Runestone updateSignalConnectionViews unable to resolve line=\(line) detail=\(marker.detailText)")
                if let view = signalConnectionViews.removeValue(forKey: line) {
                    view.removeFromSuperview()
                }
                continue
            }

            let rect = caretRect(for: position)
            let markerFrame = signalConnectionMarkerFrame(for: rect)
            if let existingView = signalConnectionViews[line] as? SignalConnectionView {
                existingView.isHidden = false
                existingView.frame = markerFrame
                existingView.configure(with: marker)
            } else {
                let markerView = SignalConnectionView(frame: markerFrame)
                markerView.isHidden = false
                markerView.configure(with: marker)
                underlayView.addSubview(markerView)
                signalConnectionViews[line] = markerView
            }
        }
    }

    private func signalConnectionMarkerSize(for lineHeight: CGFloat) -> CGFloat {
        max(12, min(lineMarkerSpace - 4, lineHeight - 4))
    }

    private func reservedWidthForSignalMarker(on line: Int, lineHeight: CGFloat) -> CGFloat {
        guard signalConnectionMarkers[line] != nil else {
            return 0
        }
        return signalConnectionMarkerSize(for: lineHeight) + 6
    }

    private func signalConnectionMarkerFrame(for caretRect: CGRect) -> CGRect {
        let size = signalConnectionMarkerSize(for: caretRect.height)
        return CGRect(
            x: gutterWidth - foldingGutterWidth - size - 3,
            y: caretRect.minY + (caretRect.height - size) / 2,
            width: size,
            height: size
        )
    }

    func signalConnectionMarkerLine(at point: CGPoint) -> Int? {
        for (line, view) in signalConnectionViews {
            if view.isHidden {
                continue
            }
            if view.frame.insetBy(dx: -6, dy: -4).contains(point) {
                return line
            }
        }
        return nil
    }

    class PointedRectangleView: UIView {
        let arrowSize: CGFloat = 5
        private(set) var isDisabled: Bool = false
        private(set) var isConditional: Bool = false

        func updateAppearance(isDisabled: Bool, isConditional: Bool) {
            if self.isDisabled != isDisabled || self.isConditional != isConditional {
                self.isDisabled = isDisabled
                self.isConditional = isConditional
                setNeedsDisplay()
            }
        }

        func ribbonPath(in rect: CGRect) -> UIBezierPath {
            let startPoint = CGPoint(x: rect.minX, y: rect.midY)
            let topLeft = CGPoint(x: rect.minX, y: rect.minY)
            let topRight = CGPoint(x: rect.maxX - arrowSize, y: rect.minY)
            let pointRight = CGPoint(x: rect.maxX, y: rect.midY)
            let bottomRight = CGPoint(x: rect.maxX - arrowSize, y: rect.maxY)
            let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)

            let path = UIBezierPath()
            path.move(to: startPoint)
            path.addLine(to: topLeft)
            path.addLine(to: topRight)
            path.addLine(to: pointRight)
            path.addLine(to: bottomRight)
            path.addLine(to: bottomLeft)
            path.close()
            return path
        }

        override func draw(_ rect: CGRect) {
            let path = ribbonPath(in: rect)

            let fillColor = isDisabled ? UIColor.systemGray : UIColor.systemBlue
            fillColor.setFill()
            path.fill()

            let strokeColor = isDisabled ? UIColor.systemGray : UIColor.tintColor
            strokeColor.setStroke()
            path.lineWidth = 1
            path.stroke()

            if isConditional {
                // Keep the inner pointer's slanted edges strictly parallel to the outer ribbon tip
                // (outer slope dx/dy = arrowSize / halfOuterHeight).
                let halfOuterHeight = max(rect.height / 2, 1)
                let outerSlope = arrowSize / halfOuterHeight
                let innerHalfHeight = halfOuterHeight * 0.56
                let tipInset = max(1.6, arrowSize * 0.34)
                let tipX = rect.maxX - tipInset
                let innerRun = innerHalfHeight * outerSlope
                let baseX = max(rect.minX + 1, tipX - innerRun)
                let innerArrow = UIBezierPath()
                innerArrow.move(to: CGPoint(x: baseX, y: rect.midY - innerHalfHeight))
                innerArrow.addLine(to: CGPoint(x: tipX, y: rect.midY))
                innerArrow.addLine(to: CGPoint(x: baseX, y: rect.midY + innerHalfHeight))
                innerArrow.close()
                UIColor.white.setFill()
                innerArrow.fill()
            }
        }
    }

    class SignalConnectionView: UIView {
        private let imageView = UIImageView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = true
            accessibilityTraits = .image

            imageView.contentMode = .scaleAspectFit
            imageView.tintColor = UIColor.systemGreen
            imageView.isUserInteractionEnabled = false
            addSubview(imageView)
        }

        required init?(coder: NSCoder) {
            fatalError("Not implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            imageView.frame = bounds
            let symbolSize = max(8, min(bounds.width, bounds.height) * 0.58)
            let configuration = UIImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
            imageView.preferredSymbolConfiguration = configuration
            imageView.image = UIImage(systemName: "arrow.forward.square", withConfiguration: configuration)
                ?? UIImage(systemName: "circle.fill", withConfiguration: configuration)
        }

        func configure(with marker: TextViewSignalConnectionMarker) {
            accessibilityLabel = marker.detailText.isEmpty ? "Connected to signal" : marker.detailText
        }
    }
}

#if DEBUG
struct DemoPreview: View, TextViewUIDelegate {
    func uitextViewDidInvalidateBreakpoints(_ textView: Runestone.TextView, changeLineIndex: Int, diff: Int) {
        
    }
    
    @State var text = "Hello\n\tWorld\nCat"

    var body: some View {
        TextViewUI(text: $text, commands: TextViewCommands(), delegate: self)
            .highlightLine(0)
            .showTabs(true)
    }

}

#Preview {
    DemoPreview()
}
#endif

/// Default theme used by Runestone when no other theme has been set.
public class CodeEditorTheme: Runestone.Theme {
    public var font: UIFont = UIFont.monospacedSystemFont(ofSize: 16, weight: .regular)
    public var textColor: UIColor { base.textColor }
    public var gutterBackgroundColor: UIColor { base.gutterBackgroundColor }
    public var gutterHairlineColor: UIColor { base.gutterHairlineColor }
    public var lineNumberColor: UIColor { base.lineNumberColor }
    public var lineNumberFont: UIFont = UIFont.monospacedSystemFont(ofSize: 16, weight: .regular)
    public var selectedLineBackgroundColor: UIColor { base.selectedLineBackgroundColor }
    public var highlightedLineBackgroundColor: UIColor {base.highlightedLineBackgroundColor }
    public var selectedLinesLineNumberColor: UIColor { base.selectedLinesLineNumberColor }
    public var selectedLinesGutterBackgroundColor: UIColor {base.selectedLinesGutterBackgroundColor }
    public var invisibleCharactersColor: UIColor { base.invisibleCharactersColor }
    public var pageGuideHairlineColor: UIColor { base.pageGuideHairlineColor }
    public var pageGuideBackgroundColor: UIColor { base.pageGuideBackgroundColor }
    public var markedTextBackgroundColor: UIColor { base.markedTextBackgroundColor }

    public func textColor(for highlightName: String) -> UIColor? {
        base.textColor(for: highlightName)
    }

    var base: Runestone.Theme
    public init(base: Runestone.Theme = DefaultTheme(), fontFamily: String = "", fontSize: CGFloat = 16) {
        self.base = base
        self.setFont(fontFamily, fontSize)
    }

    public func setFont(_ family: String, _ size: CGFloat) {
        if family == "" || family == "System Font" {
            font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        } else {
            font = UIFont(name: family, size: size) ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        lineNumberFont = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
