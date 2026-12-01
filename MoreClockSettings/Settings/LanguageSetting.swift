import MoreClockKit
import SwiftUI

/// The same per-app language override used by macOS. Bundle localization and layout
/// direction are recreated on relaunch; there is no separate in-app translation override.
struct LanguageSetting: View {
    @Bindable var session: SettingsSession

    var body: some View {
        Section {
            Picker("Language", selection: Binding(
                get: { session.language.selectedLanguage ?? "" },
                set: { choice in
                    session.selectLanguage(choice.isEmpty ? nil : choice)
                }
            )) {
                Text("System Default").tag("")
                Divider()
                ForEach(languageChoices, id: \.code) { language in
                    Text(verbatim: language.name).tag(language.code)
                }
            }
            .disabled(session.isRelaunching)

            if session.language.requiresRelaunch {
                HStack {
                    Spacer()
                    Button("Relaunch Now", action: session.relaunchNow)
                        .disabled(session.isRelaunching)
                }
            }
        } footer: {
            Text("Language changes take effect after relaunch.")
        }
        .alert("Relaunch MoreClock?", isPresented: $session.showsRelaunchPrompt) {
            Button("Relaunch Now", action: session.relaunchNow)
            Button("Later", role: .cancel) {}
        } message: {
            Text("Relaunch MoreClock to apply the new language.")
        }
        .alert("Couldn’t Relaunch MoreClock", isPresented: Binding(
            get: { session.relaunchError != nil },
            set: { if !$0 { session.relaunchError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(session.relaunchError ?? "")
        }
    }

    private var languageChoices: [(code: String, name: String)] {
        session.language.supportedLanguages.map { code in
            (code: code, name: (Locale(identifier: code).localizedString(forIdentifier: code) ?? code).localizedCapitalized)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
