import MaceyCore
import SwiftUI

/// Panel chrome. Routes the body on the top screen and reports its height so the panel can follow it.
struct LauncherRootView: View {
    let model: LauncherModel
    let onHeightChange: @MainActor (CGFloat) -> Void

    var body: some View {
        VStack(spacing: 0) {
            SearchBar(model: model)
            Rectangle().fill(Theme.divider).frame(height: 1)
            VStack(spacing: 0) { screenBody }
                .frame(maxWidth: .infinity, alignment: .top)
                .frame(minHeight: overlayMinimumHeight, alignment: .top)
                .allowsHitTesting(!model.actionsVisible)
                .overlay(alignment: .bottomTrailing) { actionsOverlay }
            Rectangle().fill(Theme.divider).frame(height: 1)
            FooterBar(
                screenTitle: model.top.title,
                primaryTitle: model.footerPrimaryTitle,
                alternateTitle: model.footerAlternateTitle,
                shortcuts: model.footerShortcuts,
                showsActions: model.footerShowsActions,
                onHint: { model.perform($0) }
            )
        }
        .frame(width: Theme.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.panelFill)
        .clipShape(RoundedRectangle(cornerRadius: Theme.panelRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.panelRadius)
                .strokeBorder(Theme.panelBorder, lineWidth: 1)
        )
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            onHeightChange(height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var screenBody: some View {
        if let url = model.previewURL {
            FilePreviewView(url: url)
        } else if let root = model.top as? RootScreenModel {
            switch root.content {
            case .calculator(let expression, let result):
                CalculatorCard(expression: expression, result: result)
                    .padding(.bottom, Theme.listPaddingBottom)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
                            model.actionsVisible = false
                            model.performPrimary()
                        }
                    }
            case .sections(let sections):
                if sections.isEmpty { pathStatus(searching: root.fileLookup != nil) }
                ResultList(
                    sections: sections,
                    selection: root.selection,
                    onSelect: { index in
                        model.actionsVisible = false
                        root.select(index)
                    },
                    onActivate: { index in activate(index) { root.select(index) } }
                )
            }
        } else if let fileScreen = model.top as? FileSearchScreenModel {
            if fileScreen.results.isEmpty { pathStatus(searching: fileScreen.lookup != nil) }
            ResultList(
                sections: fileScreen.results.isEmpty ? [] : [ResultSection(title: "Files", results: fileScreen.results)],
                selection: fileScreen.selection,
                onSelect: { index in
                    model.actionsVisible = false
                    fileScreen.select(index)
                },
                onActivate: { index in activate(index) { fileScreen.select(index) } }
            )
        } else if let scripts = model.top as? ScriptListScreenModel {
            ScriptListView(model: model, screen: scripts)
        } else if let input = model.top as? ScriptInputScreenModel {
            // One script can replace another in a single update; its argument fields must not be reused.
            ScriptInputView(model: model, screen: input)
                .id(ObjectIdentifier(input))
        } else if let askScreen = model.top as? AskAIScreenModel {
            AskAIView(model: model, screen: askScreen)
        } else if let clipScreen = model.top as? ClipboardScreenModel {
            ClipboardView(model: model, screen: clipScreen)
        } else if let snippetsScreen = model.top as? SnippetsScreenModel {
            SnippetsView(model: model, screen: snippetsScreen)
        } else if let editor = model.top as? SnippetEditorModel {
            SnippetEditorView(model: model, editor: editor)
        } else if let clipEditor = model.top as? ClipEditorModel {
            ClipEditorView(model: model, editor: clipEditor)
        } else if let windowsScreen = model.top as? WindowsScreenModel {
            WindowsView(model: model, screen: windowsScreen)
        } else if let switcher = model.top as? WindowSwitcherScreenModel {
            WindowSwitcherView(model: model, screen: switcher)
        } else if let savedLayouts = model.top as? SavedLayoutsScreenModel {
            SavedLayoutsView(model: model, screen: savedLayouts)
        } else if let browser = model.top as? DirectoryBrowserScreenModel {
            DirectoryBrowserView(model: model, screen: browser)
        } else if let pasteAccess = model.top as? PasteAccessScreenModel {
            PasteAccessView(model: model, screen: pasteAccess)
        } else if let pasteAs = model.top as? PasteAsScreenModel {
            PasteAsView(model: model, screen: pasteAs)
        } else if let clipDeletion = model.top as? ClipDeletionScreenModel {
            ClipDeletionView(model: model, screen: clipDeletion)
        } else if let prompts = model.top as? AIPromptsScreenModel {
            AIPromptsView(model: model, screen: prompts)
        } else if let promptEditor = model.top as? AIPromptEditorModel {
            AIPromptEditorView(model: model, editor: promptEditor)
        } else if let promptRun = model.top as? AIPromptRunModel {
            AIPromptRunView(model: model, screen: promptRun)
        } else if let emoji = model.top as? EmojiScreenModel {
            EmojiView(model: model, screen: emoji)
        } else if let screenshots = model.top as? ScreenshotsScreenModel {
            ScreenshotsView(model: model, screen: screenshots)
        }
    }

    @ViewBuilder
    private func pathStatus(searching: Bool) -> some View {
        if LauncherDestination.isPath(model.query.trimmingCharacters(in: .whitespacesAndNewlines)) {
            Text(searching ? "Looking up path…" : "No file or folder at this path")
                .foregroundStyle(Theme.secondaryText)
                .padding()
        }
    }

    @ViewBuilder
    private var actionsOverlay: some View {
        if model.actionsVisible, let result = model.top.selectedResult {
            ActionsOverlay(
                result: result,
                actions: model.filteredActions,
                selection: model.actionSelection,
                keyLabel: { model.keyLabel(for: $0) }
            ) { action in
                guard model.actionsVisible else { return }
                model.perform(action, on: result)
            }
            .padding(8)
        }
    }

    private var overlayMinimumHeight: CGFloat {
        guard model.actionsVisible, model.top.selectedResult != nil else { return 0 }
        return ActionsOverlay.height(actionCount: model.filteredActions.count) + 16
    }

    private func activate(_ index: Int, select: () -> Void) {
        model.actionsVisible = false
        select()
        model.performPrimary()
    }
}
