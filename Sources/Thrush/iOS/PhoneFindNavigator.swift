#if os(iOS)
import ThrushCore
import UIKit

/// UIKit's find navigator over the viewport's find, so it finds the same matches as the Mac's find bar and the web,
/// in the same order. It reads "2 of 6", offers Match Case as its only option and doesn't replace.
///
/// Each keystroke in the navigator's field calls `performSearch` and then asks for the next result, so
/// `performSearch` only enters the query, and the highlight after it finds the query, which with a new query makes
/// the nearest match current without stepping. The navigator's up arrow asks for the result backward and its down
/// arrow forward, so backward finds next, up the screen.
@MainActor
final class PhoneFindNavigator: NSObject, UIFindInteractionDelegate {
    private unowned let metalView: TerminalMetalView
    private(set) lazy var interaction: UIFindInteraction = {
        let interaction = UIFindInteraction(sessionDelegate: self)
        // UIKit's options also ignore diacritics and match words. The viewport matches whole cells, with or without case.
        interaction.optionsMenuProvider = { [weak self] _ in
            UIMenu(options: .displayInline, children: [UIDeferredMenuElement.uncached { completion in
                completion(self.map { [$0.matchCaseAction] } ?? [])
            }])
        }
        return interaction
    }()
    /// UIKit keeps the first session it's given for every later find, and it can end a session again once it ended.
    private lazy var session = Session(navigator: self)
    /// Whether find is on, from when the navigator is asked to show until find ends. UIKit calls `performSearch`
    /// with the field's query as the navigator shows, before find begins, and again just after it ends, which finds
    /// nothing.
    private(set) var isFinding = false
    private var query = ""
    private(set) var matchCase = false
    /// The query and Match Case the viewport last found, until find ends.
    private var found: (query: String, matchCase: Bool)?
    /// Whether the field entered a query since the last highlight, which then finds rather than steps.
    private var entered = false
    private var shown: (count: Int, current: Int)?
    private var fieldHasKeyboard = false
    /// The keyboard's frame on the screen from its last change while find is on.
    private var keyboard: CGRect?

    init(metalView: TerminalMetalView) {
        self.metalView = metalView
        super.init()
        // The navigator's view never takes the keyboard, so UIKit leaves the keyboard to the field and this view.
        metalView.historyScrollView.addInteraction(interaction)
        for name in [UITextField.textDidBeginEditingNotification, UITextField.textDidEndEditingNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(fieldEditingChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChange(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    /// How far the keyboard covers `view` from its bottom while find is on. Once the navigator docks above the
    /// keyboard from where it floated with the keyboard down, as when its field takes the keyboard again or the
    /// phone turns, UIKit's keyboard layout guide ends short of the keyboard by the difference in the navigator's
    /// heights, and stays there. So the canvas takes the taller of the two. A turn reports frames for the other
    /// orientation along the way, which don't span the window.
    func keyboardInset(in view: UIView) -> CGFloat {
        guard let keyboard, let window = view.window else { return 0 }
        let frame = window.convert(keyboard, from: window.screen.coordinateSpace)
        guard abs(frame.width - window.bounds.width) <= 1 else { return 0 }
        return view.bounds.maxY - view.convert(frame, from: window).minY
    }

    @objc private func keyboardWillChange(_ notification: Notification) {
        guard isFinding else { return }
        keyboard = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        metalView.canvas?.setNeedsLayout()
    }

    /// Shows the navigator, with `query` in its field when given, which it finds from where the person is looking.
    func present(query: String? = nil) {
        if let query { use(query) }
        guard !interaction.isFindNavigatorVisible else { return }
        // The navigator's field takes the keyboard as it shows.
        (isFinding, fieldHasKeyboard) = (true, true)
        interaction.presentFindNavigator(showingReplace: false)
    }

    /// Makes `query` the navigator's query, and finds it while the navigator shows.
    func use(_ query: String) {
        interaction.searchText = query
        guard isFinding, found?.query != query else { return }
        self.query = query
        highlight(next: true)
    }

    /// Goes to the next match or the previous one. With the navigator closed, it opens it instead, which finds its
    /// last query from where the person is looking.
    func step(next: Bool) {
        guard isFinding else { return present() }
        entered = false
        highlight(next: next)
    }

    func dismiss() { interaction.dismissFindNavigator() }

    /// Tells the navigator when output changes the count or the current match.
    func update() {
        guard found != nil, shown.map({ $0 != metalView.matchCount }) ?? true else { return }
        showMatches()
    }

    private func enter(_ query: String) {
        guard isFinding else { return }
        self.query = query
        entered = true
    }

    private func highlight(next: Bool) {
        guard isFinding else { return }
        let query = (query: query, matchCase: matchCase)
        let stepping = !entered && found.map { $0 == query } ?? false
        defer { entered = false }
        // A query entered as it was, as presenting the navigator again does, keeps the current match.
        if entered, let found, found == query { return }
        found = query
        metalView.find(query.query, matchCase: query.matchCase, next: next)
        showMatches()
        guard !query.query.isEmpty else { return }
        let status = metalView.matchStatus(query: query.query)
        metalView.announce(stepping ? [status, metalView.currentMatchLine].compactMap { $0 }.joined(separator: ", ") : status)
    }

    private func showMatches() {
        shown = metalView.matchCount
        interaction.updateResultCount()
    }

    private var matchCaseAction: UIAction {
        UIAction(title: "Match Case", state: matchCase ? .on : .off) { [weak self] _ in
            guard let self else { return }
            matchCase.toggle()
            if found != nil { highlight(next: true) }
        }
    }

    /// Whether the navigator's field has the keyboard as find ends decides whether the terminal takes it back. The
    /// field lives in the keyboard's window, so a field in the terminal's own window is the app's. UIKit ends find
    /// before the field's editing, so a Done tapped in the field still finds it editing.
    @objc private func fieldEditingChanged(_ notification: Notification) {
        guard isFinding, (notification.object as? UIView)?.window !== metalView.window else { return }
        fieldHasKeyboard = notification.name == UITextField.textDidBeginEditingNotification
    }

    func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? { session }

    /// Ends find: the current match becomes the selection, quietly, with no handles or menu. If the navigator's
    /// field had the keyboard, the terminal takes it back, so the keyboard and the key row stay up.
    func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
        guard isFinding else { return }
        isFinding = false
        if found != nil {
            metalView.endFind()
            metalView.historyScrollView.selectionDidChangeQuietly()
        }
        (found, entered, shown, keyboard) = (nil, false, nil, nil)
        metalView.canvas?.setNeedsLayout()
        if fieldHasKeyboard { metalView.focusInput() }
        fieldHasKeyboard = false
    }

    private final class Session: UIFindSession {
        unowned let navigator: PhoneFindNavigator

        init(navigator: PhoneFindNavigator) {
            self.navigator = navigator
            super.init()
        }

        override var resultCount: Int { navigator.metalView.matchCount.count }
        override var highlightedResultIndex: Int {
            let current = navigator.metalView.matchCount.current
            return current > 0 ? current - 1 : NSNotFound
        }
        override var supportsReplacement: Bool { false }
        override func performSearch(query: String, options: UITextSearchOptions?) { navigator.enter(query) }
        override func highlightNextResult(in direction: UITextStorageDirection) {
            navigator.highlight(next: direction == .backward)
        }
        override func invalidateFoundResults() {}
    }
}
#endif
