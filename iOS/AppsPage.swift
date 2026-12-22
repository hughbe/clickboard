import ClickboardKit
import SwiftUI

/// Switches between the Mac's running apps, and opens others.
struct AppsPage: View {
    @Environment(RemoteClient.self) private var client
    @State private var search = ""

    private var runningApps: [RunningApp] {
        client.status.runningApps.filter { matches($0.name) }
    }

    private var otherApps: [InstalledApp] {
        let running = Set(client.status.runningApps.compactMap(\.bundleID))
        return client.installedApps.filter { !running.contains($0.bundleID) && matches($0.name) }
    }

    var body: some View {
        List {
            if !runningApps.isEmpty {
                Section("Open Now") {
                    ForEach(runningApps) { app in
                        Button {
                            client.send(.activateApp(processID: app.processID))
                        } label: {
                            RunningAppRow(app: app, icon: client.appIcons[app.processID])
                        }
                        .foregroundStyle(.primary)
                        .swipeActions {
                            // Not `.destructive`, which would remove the row before the app has quit.
                            Button("Quit", systemImage: "xmark") {
                                client.send(.quitApp(processID: app.processID))
                            }
                            .tint(.red)
                            Button("Hide", systemImage: "eye.slash") {
                                client.send(.hideApp(processID: app.processID))
                            }
                        }
                    }
                }
            }
            if !otherApps.isEmpty {
                Section("All Apps") {
                    ForEach(otherApps) { app in
                        Button(app.name) {
                            client.send(.openApp(bundleID: app.bundleID))
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .searchable(text: $search, prompt: "Search Apps")
        .overlay {
            if runningApps.isEmpty, otherApps.isEmpty, !search.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    private func matches(_ name: String) -> Bool {
        search.isEmpty || name.localizedStandardContains(search)
    }
}

private struct RunningAppRow: View {
    let app: RunningApp
    let icon: Data?

    var body: some View {
        HStack(spacing: 12) {
            if let image = icon.flatMap(UIImage.init(data:)) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: 32, height: 32)
            } else {
                Image(systemName: "app")
                    .frame(width: 32, height: 32)
            }
            Text(app.name)
                .opacity(app.isHidden ? 0.5 : 1)
            Spacer()
            if app.isActive {
                Text("In front")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
