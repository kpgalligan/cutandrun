import MaceyCore
import SwiftUI

/// The Screenshots tab of Settings: the switch, what the search is doing, what to do about it and what it keeps.
struct ScreenshotSettingsView: View {
    private static let captions = [
        "Cut and Run reads the text and QR codes in the screenshots macOS saves, on this Mac only. New ones are read at once, older ones while on power. Your files are never changed or deleted.",
        "It keeps the text and the file details of the newest 5,000 screenshots, never the pictures, Wi-Fi passwords or login secrets. Past 25 MB of text, the oldest are found by name only. Turning this off deletes all of it.",
        "Not searched: PDF screenshots, screen recordings, other pictures, subfolders and files that are only in the cloud. A screenshot over 50 MB or 48 megapixels can be opened but not pasted.",
    ]

    let model: ScreenshotSettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Search screenshots", isOn: Binding(
                    get: { model.isEnabled },
                    set: { model.setEnabled($0) }
                ))
                if let notice = model.notice { caption(notice) }
                if let words = model.words {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(words.title)
                            .fixedSize(horizontal: false, vertical: true)
                        if !words.detail.isEmpty { caption(words.detail) }
                    }
                    .accessibilityElement(children: .combine)
                }
                if !model.remedies.isEmpty {
                    HStack {
                        ForEach(model.remedies, id: \.self) { remedy in
                            Button(model.title(of: remedy)) { model.perform(remedy) }
                        }
                        .disabled(model.isLooking)
                        if model.isLooking {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Looking in the folder")
                        }
                    }
                }
            }
            if !model.details.isEmpty {
                Section {
                    ForEach(model.details, id: \.label) { detail in
                        LabeledContent(detail.label) {
                            Text(detail.value)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Self.captions, id: \.self) { caption($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
