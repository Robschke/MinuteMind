// Purpose: OpenChatsStore, saves the Claude chats open in MinuteMind (`open-chats.json`) so they
//          open again after the next launch, each resuming its own Claude Code conversation, and
//          OpenChatsRestore, which decides per saved chat whether it resumes or starts over.
// Dependencies: Foundation; Sources/App/Supporting/WorkspaceTerminalStore.swift (assistantKey,
//               maxSessions)
// Used by: Sources/App/Supporting/WorkspaceTerminalStore.swift (openChats(), restore, saveOpenChats),
//          Sources/App/ViewModels/AppViewModel+OpenChats.swift (restore at launch)
// Notes: A chat is a Claude tab (plain terminals are not saved: a shell has nothing to resume).
//        Saved per chat: its strip family (a project's workspace or the Claude (General) window;
//        torn-off windows are not restored, so their tabs come back in the strip they descend
//        from, after its own), number, model, the user's name for it, Claude's title, the unread
//        mark, which one was selected, and Claude Code's session ID with its transcript file.
//        A chat resumes (`claude --resume <id>`) only when its transcript is still on disk. A
//        chat without a conversation yet (nothing was sent) starts a new one in its place, as
//        it was. A chat whose transcript is gone starts a new one too, with a line in the
//        terminal saying so and without the old title; a chat of a deleted project is dropped.
//        The session ID is a lowercase UUID and checked as one, since it ends up in a shell
//        command line.

import Foundation

/// One Claude chat that was open, as saved.
struct OpenChat: Codable, Equatable {
    /// The strip family it belongs to: a project's workspace (the project ID) or the Claude
    /// (General) window (`WorkspaceTerminalStore.assistantKey`).
    var rootID: UUID
    /// The project whose repo it runs in (General: `ProjectRepositoryService.generalProjectID`).
    var projectID: UUID
    /// "Claude 2".
    var number: Int
    /// Claude Code model alias ("opus", "sonnet").
    var model: String
    /// Claude Code's session ID of the conversation in the tab.
    var claudeSessionID: String?
    /// Where Claude Code keeps that conversation (from its hooks).
    var transcriptPath: String?
    /// The transcript existed: something was said in the conversation.
    var hasConversation: Bool
    /// The title Claude Code set; empty when none arrived.
    var title: String
    /// The name the user gave the tab.
    var customName: String?
    /// Unread: a finished turn not looked at, or marked unread by the user.
    var unread: Bool
    /// The tab that was focused in its strip family.
    var selected: Bool

    /// Claude Code's flags for the conversation a tab starts with: resuming a saved one, or a
    /// new one under an ID chosen up front (so the tab knows it before the first hook).
    static func launchArguments(resume: String?, newSessionID: String) -> String {
        if let resume { return "--resume \(resume)" }
        return "--session-id \(newSessionID)"
    }

    /// Only a UUID is passed to Claude Code as a session ID.
    static func isValidSessionID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil
    }
}

/// The conversation a hook payload reports: Claude Code puts `session_id` and
/// `transcript_path` in every hook's JSON. A `/clear` or `/resume` in the tab switches it.
struct HookConversation: Equatable {
    let sessionID: String
    let transcriptPath: String?

    /// Nil for payloads without a session (the launch command's own `ClaudeExited`).
    init?(payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let sessionID = object["session_id"] as? String, OpenChat.isValidSessionID(sessionID)
        else { return nil }
        self.sessionID = sessionID
        let path = object["transcript_path"] as? String
        self.transcriptPath = (path?.isEmpty ?? true) ? nil : path
    }

    init(sessionID: String, transcriptPath: String?) {
        self.sessionID = sessionID
        self.transcriptPath = transcriptPath
    }
}

/// Reads and writes `open-chats.json`.
final class OpenChatsStore {
    private struct File: Codable {
        var chats: [OpenChat]
    }

    let fileURL: URL
    /// What was written last, so an unchanged list is not written again.
    private var lastSaved: [OpenChat]?

    init(baseDirectory: URL) {
        self.fileURL = baseDirectory.appendingPathComponent("open-chats.json")
    }

    /// The saved chats; none when the file is missing or unreadable.
    func load() -> [OpenChat] {
        guard let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(File.self, from: data)
        else { return [] }
        lastSaved = file.chats
        return file.chats
    }

    /// Writes the chats unless they are what was written last. Returns whether it wrote.
    @discardableResult
    func save(_ chats: [OpenChat]) -> Bool {
        guard chats != lastSaved else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(File(chats: chats)).write(to: fileURL, options: .atomic)
            lastSaved = chats
            return true
        } catch {
            return false
        }
    }
}

/// Which saved chats open again and how.
enum OpenChatsRestore {
    struct Item: Equatable {
        let chat: OpenChat
        /// The Claude Code session to resume; nil starts a new conversation in the chat's place.
        let resumeSessionID: String?
        /// The chat had a conversation whose transcript is gone: it starts over and says so.
        let conversationLost: Bool
    }

    /// The line a chat that starts over shows above Claude.
    static let lostConversationNotice =
        "MinuteMind could not find this chat's earlier conversation, so it starts a new one."

    /// The saved chats in order, minus those of projects that no longer exist (`spaces`: the
    /// projects and General) or of an unknown strip, and minus any beyond the per-project limit.
    @MainActor
    static func plan(
        _ chats: [OpenChat], spaces: Set<UUID>, transcriptExists: (String) -> Bool
    ) -> [Item] {
        var perRoot: [UUID: Int] = [:]
        var items: [Item] = []
        for chat in chats {
            guard spaces.contains(chat.projectID),
                  chat.rootID == chat.projectID || chat.rootID == WorkspaceTerminalStore.assistantKey,
                  perRoot[chat.rootID, default: 0] < WorkspaceTerminalStore.maxSessions
            else { continue }
            perRoot[chat.rootID, default: 0] += 1
            var resume: String?
            if chat.hasConversation, let id = chat.claudeSessionID, OpenChat.isValidSessionID(id),
               let path = chat.transcriptPath, transcriptExists(path) {
                resume = id.lowercased()
            }
            items.append(Item(chat: chat, resumeSessionID: resume, conversationLost: chat.hasConversation && resume == nil))
        }
        return items
    }
}
