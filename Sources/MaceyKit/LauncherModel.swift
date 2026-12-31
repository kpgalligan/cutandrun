import Foundation
import MaceyCore
import Observation

/// Carries out every effect except `.pushScreen`, which `LauncherModel` handles itself.
@MainActor
public protocol ActionPerforming: AnyObject {
    func perform(_ effect: ActionEffect)
}

/// One screen on the launcher's navigation stack.
@MainActor
public protocol ScreenModel: AnyObject, Observable {
    var title: String { get }
    var placeholder: String { get }
    var query: String { get set }
    var selectedResult: SearchResult? { get }
    func moveSelection(by delta: Int)
    /// The action Cmd Return performs on `selectedResult`, nil when there is none.
    var alternateAction: ResultAction? { get }
    /// Whether the footer shows the Cmd Return hint. The key works either way.
    var showsAlternateHint: Bool { get }
    /// Whether the footer shows the Return hint. False while Return types a line in a text editor.
    var showsPrimaryHint: Bool { get }
    /// Runs a `.screenCommand` id or a `ScreenCommand` sent by `LauncherModel`.
    func perform(command: String)
    /// Called once when the screen leaves the stack.
    func teardown()
    /// Cmd-letter and Shift Return shortcuts for actions on `selectedResult`, shown in the footer.
    var shortcuts: [ScreenShortcut] { get }
}

/// A Cmd-letter key or Shift Return that performs `action` on the top screen's selected result.
public struct ScreenShortcut: Hashable, Sendable {
    /// The `key` for Shift Return.
    public static let shiftReturn = "shift-return"

    /// One lowercase letter, pressed with Command, or `shiftReturn`.
    public let key: String
    public let title: String
    public let action: ResultAction
    /// Whether the footer shows it. False when it does the same as Return; the key still works.
    public let showsHint: Bool

    public init(key: String, title: String, action: ResultAction, showsHint: Bool = true) {
        self.key = key
        self.title = title
        self.action = action
        self.showsHint = showsHint
    }

    var keyLabel: String {
        key == Self.shiftReturn ? "Shift Return" : "Cmd \(key.uppercased())"
    }
}

/// One of the footer's key hints, which can also be clicked.
enum FooterHint: Equatable {
    case primary
    case alternate
    case shortcut(ScreenShortcut)
    case actions
}

extension ScreenModel {
    public var shortcuts: [ScreenShortcut] { [] }
    public var alternateAction: ResultAction? { nil }
    public var showsAlternateHint: Bool { true }
    public var showsPrimaryHint: Bool { true }
    public func perform(command: String) {}
    public func teardown() {}
}

/// Commands `LauncherModel` sends to the top screen.
public enum ScreenCommand {
    public static let tab = "tab"
    public static let backTab = "backtab"
}

@MainActor
@Observable
public final class LauncherModel {
    public let root: RootScreenModel
    @ObservationIgnored private let performer: any ActionPerforming
    @ObservationIgnored private let usage: UsageStore
    @ObservationIgnored private let makeScreen: @MainActor (ScreenID, String) -> (any ScreenModel)?

    public private(set) var stack: [any ScreenModel]
    /// The highlighted row of the action list, 0 while it is closed.
    public var actionSelection: Int { menu?.selection ?? 0 }
    @ObservationIgnored public var onDismiss: (@MainActor () -> Void)?
    /// Called at the start of every `prepareForShow(opening:query:)`.
    @ObservationIgnored public var onShow: (@MainActor () -> Void)?

    @ObservationIgnored private let appControls: @MainActor (URL) -> [AppControl]
    private var menuResult: SearchResult?
    @ObservationIgnored private var observingMenuSelection = false
    private var menuActions: [ResultAction] = []
    private var menuSelection = 0
    public var actionQuery = "" {
        didSet { menuSelection = 0 }
    }
    /// How long Return does nothing after the action list closed on its own, so a press meant for the list
    /// does not run the result's first action.
    public static let returnHold: TimeInterval = 1
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }
    /// When the action list closed on its own; nil when Return is not held.
    @ObservationIgnored private var closedItselfAt: Date?
    private var preview: (url: URL, result: SearchResult)?
    public var previewURL: URL? {
        guard let preview, preview.result == top.selectedResult else { return nil }
        return preview.url
    }

    public var filteredActions: [ResultAction] {
        menu?.filtered ?? []
    }

    private struct Menu {
        let result: SearchResult
        let actions: [ResultAction]
        let filtered: [ResultAction]
        let selection: Int
    }

    /// The open action list, nil when it is closed. When the selected result changed but kept its id, this
    /// is the list of the new result with the same action highlighted, even before `followSelection` stores
    /// it. nil too when that action is gone.
    private var menu: Menu? {
        guard let menuResult, let result = top.selectedResult, result.id == menuResult.id else { return nil }
        let shown = matchingQuery(menuActions)
        if result == menuResult {
            return Menu(result: result, actions: menuActions, filtered: shown, selection: menuSelection)
        }
        let actions = listedActions(of: result)
        let filtered = matchingQuery(actions)
        guard shown.indices.contains(menuSelection) else {
            return Menu(result: result, actions: actions, filtered: filtered, selection: 0)
        }
        let highlighted = shown[menuSelection].id
        return filtered.firstIndex { $0.id == highlighted }.map {
            Menu(result: result, actions: actions, filtered: filtered, selection: $0)
        }
    }

    private func matchingQuery(_ actions: [ResultAction]) -> [ResultAction] {
        actionQuery.isEmpty ? actions : actions.filter { $0.title.localizedCaseInsensitiveContains(actionQuery) }
    }

    /// The actions of `result`, and the controls of an app that is running.
    private func listedActions(of result: SearchResult) -> [ResultAction] {
        guard result.kind == .app, case .open(let url) = result.actions.first?.effect else { return result.actions }
        return result.actions + appControls(url).map {
            ResultAction(id: $0.rawValue, title: $0.title, effect: .appControl($0, url))
        }
    }

    public var inputText: String {
        get { actionsVisible ? actionQuery : query }
        set {
            followSelection()
            if actionsVisible { actionQuery = newValue }
            else { query = newValue }
        }
    }

    /// The id of each screen above the root, in `stack` order.
    private var pushedIDs: [ScreenID] = []

    public init(
        root: RootScreenModel,
        performer: any ActionPerforming,
        usage: UsageStore,
        appControls: @escaping @MainActor (URL) -> [AppControl] = { _ in [] },
        makeScreen: @escaping @MainActor (ScreenID, String) -> (any ScreenModel)?
    ) {
        self.root = root
        self.performer = performer
        self.usage = usage
        self.appControls = appControls
        self.makeScreen = makeScreen
        self.stack = [root]
    }

    public var top: any ScreenModel {
        stack.last ?? root
    }

    /// The top screen's id, nil on the root.
    public var topScreenID: ScreenID? {
        pushedIDs.last
    }

    /// Whether the Cmd K action list is shown. Every change resets `actionSelection`;
    /// it cannot become true while the top screen has no selected result. It stays true when the selected
    /// result changes but keeps its id and the highlighted action.
    public var actionsVisible: Bool {
        get { menu != nil }
        set {
            closedItselfAt = nil
            actionQuery = ""
            menuResult = newValue ? top.selectedResult : nil
            menuActions = menuResult.map(listedActions) ?? []
            guard menuResult != nil else { return }
            preview = nil
            if top === root { root.select(root.selection) }
            observeMenuSelection()
        }
    }

    /// Brings the stored list up to date with the selected result, or closes it and holds Return.
    private func followSelection() {
        guard let stored = menuResult, stored != top.selectedResult else { return }
        if let menu {
            menuResult = menu.result
            menuActions = menu.actions
            menuSelection = menu.selection
        } else {
            actionsVisible = false
            closedItselfAt = now()
        }
    }

    private var holdsReturn: Bool {
        guard let closedItselfAt else { return false }
        return (0..<Self.returnHold).contains(now().timeIntervalSince(closedItselfAt))
    }

    /// Selection and actions can change asynchronously, for example when a stream finishes.
    private func observeMenuSelection() {
        guard !observingMenuSelection else { return }
        observingMenuSelection = true
        withObservationTracking {
            _ = top.selectedResult
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observingMenuSelection = false
                self.followSelection()
                if self.menuResult != nil { self.observeMenuSelection() }
            }
        }
    }

    /// The top screen's query. Changing it hides the action list.
    public var query: String {
        get { top.query }
        set {
            guard newValue != top.query else { return }
            actionsVisible = false
            preview = nil
            top.query = newValue
        }
    }

    public func moveSelection(by delta: Int) {
        followSelection()
        closedItselfAt = nil
        preview = nil
        if actionsVisible {
            let last = max(filteredActions.count - 1, 0)
            menuSelection = min(max(menuSelection + delta, 0), last)
        } else {
            top.moveSelection(by: delta)
        }
    }

    /// Left (-1) or Right (1) in the emoji grid. Returns false, so that the key moves the caret, on every
    /// other screen, while the action list or a preview is open and when the grid is empty.
    @discardableResult
    public func moveSelectionSideways(by delta: Int) -> Bool {
        followSelection()
        guard !actionsVisible, previewURL == nil, let emoji = top as? EmojiScreenModel,
              emoji.moveSideways(by: delta) else { return false }
        closedItselfAt = nil
        preview = nil
        return true
    }

    public func performPrimary() {
        followSelection()
        reportReturnWithoutResult()
        guard !holdsReturn else { return }
        guard previewURL == nil, let result = top.selectedResult else { return }
        let actions = menuResult != nil ? filteredActions : result.actions
        let index = menuResult != nil ? actionSelection : 0
        guard actions.indices.contains(index) else { return }
        perform(actions[index], on: result)
    }

    /// Return and Cmd Return do nothing while a prompt's request runs, but one pressed just before the answer
    /// is complete must not be followed by one that pastes it.
    private func reportReturnWithoutResult() {
        guard let run = top as? AIPromptRunModel, run.selectedResult == nil else { return }
        run.returnPressedWhileBusy()
    }

    public func perform(_ action: ResultAction, on result: SearchResult) {
        followSelection()
        guard result == top.selectedResult else { return }
        if menuResult != nil {
            guard filteredActions.contains(action) else { return }
        } else {
            guard result.actions.contains(action) || top.alternateAction == action
                || top.shortcuts.contains(where: { $0.action == action }) else { return }
        }
        let rootQuery = top === root && action == result.actions.first && action.id != "fallback" ? root.query : nil
        actionsVisible = false
        preview = nil
        switch action.effect {
        case .enterQuery(let terms):
            query = terms
        case .previewFile(let url):
            preview = (url, result)
        case .appControl(let control, let url):
            guard result.kind == .app, result == top.selectedResult, appControls(url).contains(control) else { return }
            performer.perform(action.effect)
            onDismiss?()
        case .pushScreen(let screen, let query):
            push(screen, query: query)
            if let rootQuery, top !== root {
                root.recordPrimary(result, query: rootQuery, usage: usage)
            }
        case .screenCommand(let id):
            top.perform(command: id)
        case .dismissingCommand(let id):
            top.perform(command: id)
            onDismiss?()
        case .configureHotKey:
            performer.perform(action.effect)
            onDismiss?()
        default:
            performer.perform(action.effect)
            if let rootQuery {
                root.recordPrimary(result, query: rootQuery, usage: usage)
            }
            onDismiss?()
        }
    }

    /// Cmd-letter or Shift Return: performs the top screen's shortcut for `key` on its selected result.
    /// With the action list open it performs the row that shows the key. Returns whether there was an
    /// action to perform; a repeat performs nothing.
    @discardableResult
    public func performShortcut(_ key: String, isRepeat: Bool = false) -> Bool {
        followSelection()
        guard let result = top.selectedResult,
              let shortcut = top.shortcuts.first(where: { $0.key == key }),
              let action = actionsVisible ? listedAction(showing: shortcut.keyLabel) : shortcut.action
        else { return false }
        if !isRepeat { perform(action, on: result) }
        return true
    }

    /// The key that performs `action` on the top screen, as the action list shows it. Titles are not
    /// compared: the same action can have a shorter one in the footer.
    func keyLabel(for action: ResultAction) -> String? {
        if let alternate = top.alternateAction, alternate.id == action.id, alternate.effect == action.effect {
            return Self.alternateKeyLabel
        }
        return top.shortcuts.first { $0.action.id == action.id && $0.action.effect == action.effect }?.keyLabel
    }

    private static let alternateKeyLabel = "Cmd Return"

    private func listedAction(showing label: String) -> ResultAction? {
        filteredActions.first { keyLabel(for: $0) == label }
    }

    /// Page Up (-1) or Page Down (1) in the clipboard, screenshot or Paste As preview or a prompt's text;
    /// returns whether the screen took the key.
    @discardableResult
    public func scrollPreview(pages: Int) -> Bool {
        guard !actionsVisible, previewURL == nil else { return false }
        if let run = top as? AIPromptRunModel { return run.scrollPreview(pages: pages) }
        if let pasteAs = top as? PasteAsScreenModel { return pasteAs.scrollPreview(pages: pages) }
        if let screenshots = top as? ScreenshotsScreenModel { return screenshots.scrollPreview(pages: pages) }
        return (top as? ClipboardScreenModel)?.scrollPreview(pages: pages) ?? false
    }

    // MARK: Footer

    /// False while nothing is selected, when Cmd K has nothing to list.
    var footerShowsActions: Bool {
        actionsVisible || top.selectedResult != nil
    }

    var footerPrimaryTitle: String? {
        guard previewURL == nil, actionsVisible || top.showsPrimaryHint, let result = top.selectedResult else { return nil }
        let actions = actionsVisible ? filteredActions : result.actions
        let index = actionsVisible ? actionSelection : 0
        return actions.indices.contains(index) ? actions[index].title : nil
    }

    var footerAlternateTitle: String? {
        guard !actionsVisible, previewURL == nil, top.selectedResult != nil, top.showsAlternateHint else { return nil }
        return top.alternateAction?.title
    }

    var footerShortcuts: [ScreenShortcut] {
        guard !actionsVisible, previewURL == nil, top.selectedResult != nil else { return [] }
        return top.shortcuts.filter(\.showsHint)
    }

    /// A click on a footer hint: does what its key does.
    func perform(_ hint: FooterHint) {
        switch hint {
        case .primary:
            performPrimary()
        case .alternate:
            performAlternate()
        case .shortcut(let shortcut):
            performShortcut(shortcut.key)
        case .actions:
            actionsVisible.toggle()
        }
    }

    /// Hides the action list and removes the top screen unless it is the root.
    public func pop() {
        preview = nil
        actionsVisible = false
        guard stack.count > 1 else { return }
        let removed = stack.removeLast()
        pushedIDs.removeLast()
        removed.teardown()
    }

    /// What the search bar says Esc does on a pushed screen, or with the action list or a preview open.
    var escapeHint: String {
        guard previewURL == nil, !actionsVisible, let clipboard = top as? ClipboardScreenModel,
              !clipboard.picks.isEmpty else { return "Esc to go back" }
        return "Esc to deselect all"
    }

    public func escape() {
        if previewURL != nil {
            preview = nil
        } else if actionsVisible {
            actionsVisible = false
        } else if (top as? ClipboardScreenModel)?.deselectAll() == true {
            return
        } else if stack.count > 1 {
            (top as? ScriptInputScreenModel)?.stopRun()
            pop()
        } else if !top.query.isEmpty {
            closedItselfAt = nil
            top.query = ""
        } else {
            onDismiss?()
        }
    }

    public func push(_ screen: ScreenID, query: String) {
        preview = nil
        actionsVisible = false
        if let model = makeScreen(screen, query) {
            stack.append(model)
            pushedIDs.append(screen)
        }
    }

    /// Tab: on the root, asks AI with the root query; elsewhere the top screen handles it.
    public func handleTab() {
        guard menuResult == nil else { return }
        preview = nil
        if stack.count == 1 {
            let question = root.query.trimmingCharacters(in: .whitespacesAndNewlines)
            push(.askAI, query: question)
        } else {
            top.perform(command: ScreenCommand.tab)
        }
    }

    /// Shift Tab: sends `ScreenCommand.backTab` to the top screen. No-op on the root or while the action list is open.
    public func handleBackTab() {
        guard menuResult == nil, stack.count > 1 else { return }
        preview = nil
        top.perform(command: ScreenCommand.backTab)
    }

    /// Cmd Return: performs the top screen's alternate action on its selected result. With the action
    /// list open it performs the row that shows the key.
    public func performAlternate() {
        followSelection()
        reportReturnWithoutResult()
        guard let result = top.selectedResult,
              let action = actionsVisible ? listedAction(showing: Self.alternateKeyLabel) : top.alternateAction
        else { return }
        perform(action, on: result)
    }

    public func panelDidHide() {
        preview = nil
        actionsVisible = false
        popToRoot()
    }

    /// Whether the top screen is the script with this result id.
    func isShowing(script id: String) -> Bool {
        (top as? ScriptInputScreenModel)?.scriptID == id
    }

    /// Whether any screen on the stack runs this prompt, such as below the paste prompt.
    func isShowing(prompt id: UUID) -> Bool {
        stack.contains { ($0 as? AIPromptRunModel)?.promptID == id }
    }

    /// The text the AI Prompts list was given, nil while another screen is on top.
    var handoffOnTop: AIPromptHandoff? {
        (top as? AIPromptsScreenModel)?.given
    }

    /// Resets to a new AI Prompts list on `handoff`; nil stands for a menu item that came with no text. Returns
    /// false, changing nothing, while a prompt's request runs.
    @discardableResult
    func prepareForShow(given handoff: AIPromptHandoff?) -> Bool {
        guard !stack.contains(where: { ($0 as? AIPromptRunModel)?.isBusy == true }) else { return false }
        prepareForShow(opening: .aiPrompts)
        (top as? AIPromptsScreenModel)?.take(handoff)
        return true
    }

    /// Resets to an empty root, then pushes `screen` with `query` when given.
    public func prepareForShow(opening screen: ScreenID? = nil, query: String = "") {
        preview = nil
        onShow?()
        popToRoot()
        root.query = ""
        actionsVisible = false
        let root = self.root
        Task { await root.refreshApps() }
        if let screen {
            push(screen, query: query)
        }
    }

    private func popToRoot() {
        let removed = stack.dropFirst()
        stack = [root]
        pushedIDs = []
        for screen in removed.reversed() {
            screen.teardown()
        }
    }
}
