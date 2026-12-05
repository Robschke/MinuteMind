// Purpose: Opens the Claude chats that were open when MinuteMind last quit, each resuming its
//          own Claude Code conversation in its project's workspace (or the Claude (General)
//          window), and from then on keeps `open-chats.json` up to date.
// Dependencies: Sources/App/Store/OpenChatsStore.swift (file, restore plan),
//               Sources/App/Supporting/WorkspaceTerminalStore.swift (beginRestore, restore),
//               Sources/App/ViewModels/AppViewModel+Cockpit.swift (cockpitProject),
//               Sources/App/ViewModels/AppViewModel.swift (workspaceLaunch)
// Used by: Sources/App/ViewModels/AppViewModel.swift (init)
// Notes: Never in test processes: the file is the real app's. The restore runs right after
//        launch, once AppKit is up (terminal views are NSViews); workspaces shown before that
//        hold back their first session so they do not get a new one on top of the restored.

import Foundation

extension AppViewModel {
    /// `baseDirectory`: the app's folder in Application Support.
    func setupOpenChats(baseDirectory: URL) {
        guard !Self.isTestProcess else { return }
        workspaceTerminals.beginRestore()
        DispatchQueue.main.async { [weak self] in
            self?.restoreOpenChats(from: OpenChatsStore(baseDirectory: baseDirectory))
        }
    }

    private func restoreOpenChats(from file: OpenChatsStore) {
        let spaces = Set(projects.map(\.id)).union([ProjectRepositoryService.generalProjectID])
        let items = OpenChatsRestore.plan(file.load(), spaces: spaces) { path in
            FileManager.default.fileExists(atPath: path)
        }
        workspaceTerminals.restore(items, launcher: { [weak self] projectID in
            guard let self, let project = self.cockpitProject(projectID) else { return nil }
            return { self.workspaceLaunch(for: project, kind: $0) }
        }, savingTo: file)
    }
}
