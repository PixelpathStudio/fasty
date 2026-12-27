import FastyCore
import SwiftUI

/// How you talk to Fasty, shared by onboarding and Settings (docs/LISTENING_REDESIGN.md 3.6).
struct ListeningModePicker: View {
    @ObservedObject var model: AppModel
    var label = "How you talk to Fasty"
    var radio = false

    var body: some View {
        if radio {
            Picker(label, selection: selection) { options }.pickerStyle(.radioGroup).labelsHidden()
        } else {
            Picker(label, selection: selection) { options }
        }
    }

    @ViewBuilder private var options: some View {
        ForEach(ListeningMode.offered, id: \.self) { Text($0.title).tag($0) }
    }

    private var selection: Binding<ListeningMode> {
        Binding(get: { model.settings.listeningMode }, set: { mode in
            model.settings.listeningMode = mode
            model.settingsChanged(model.settings)
        })
    }
}

/// Settings › Your voice, while you just talk: Fasty acts only on your voice (redesign 3.1).
struct YourVoiceSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section("Your voice") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your voice")
                    Text(model.voiceProfiles.isEmpty
                         ? "Not set up yet. About 30 seconds. Until then Fasty treats any voice as yours, except while sound plays."
                         : "Set up for " + ListFormatter.localizedString(byJoining: model.voiceProfiles) + ". Other voices and the Mac's sound never start anything.")
                        .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(model.voiceProfiles.isEmpty ? "Set up my voice" : "Set up again") { model.openEnrolment() }
            }
            toggle("Use headset microphone", \.useHeadsetMic, "Lets Fasty hear you through AirPods and other Bluetooth headsets. It lowers the headset's sound quality while Fasty listens.")
            toggle("Tell speech from media on this Mac", \.tellMediaApart, "While your Mac plays sound through its speakers, Fasty takes that sound out of what the microphone hears, so a video isn't taken for you and you can talk over it. Needs System Audio Recording permission.")
        }
    }

    /// A switch with its explanation under the title, in one row.
    private func toggle(_ title: String, _ path: WritableKeyPath<AppSettings, Bool>, _ note: String) -> some View {
        Toggle(isOn: Binding(get: { model.settings[keyPath: path] }, set: {
            model.settings[keyPath: path] = $0
            model.settingsChanged(model.settings)
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(note).font(.system(size: 11)).foregroundStyle(FastyTheme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
