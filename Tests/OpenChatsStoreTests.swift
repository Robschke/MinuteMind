// Purpose: Tests for saving and restoring the open Claude chats: the open-chats.json round trip,
//          which saved chats resume, start over or are dropped, the conversation a hook payload
//          reports, and the Claude Code flags a tab starts with.
// Dependencies: Sources/App/Store/OpenChatsStore.swift (OpenChat, HookConversation,
//               OpenChatsStore, OpenChatsRestore), Sources/App/Supporting/WorkspaceTerminalStore.swift
//               (assistantKey, maxSessions)
// Notes: Only the pure parts are tested; restoring into the terminal store would start real
//        Claude processes.

import Foundation
import Testing

@testable import MinuteMindApp

@Suite("OpenChats Tests")
@MainActor
struct OpenChatsStoreTests {
    private let project = UUID()
    private let sessionID = "5f0c6d1e-2b7a-4c39-9e51-0a8d3f2b6c71"

    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func chat(
        root: UUID? = nil, project: UUID? = nil, number: Int = 1, sessionID: String? = nil,
        transcript: String? = "/t/a.jsonl", hasConversation: Bool = true, selected: Bool = false
    ) -> OpenChat {
        let project = project ?? self.project
        return OpenChat(
            rootID: root ?? project, projectID: project, number: number, model: "opus",
            claudeSessionID: sessionID ?? self.sessionID, transcriptPath: transcript,
            hasConversation: hasConversation, title: "Fix login", customName: nil, unread: false,
            selected: selected)
    }

    // MARK: - File

    @Test func savedChatsLoadAgainInOrder() throws {
        let dir = try tempDirectory()
        var first = chat(number: 2, selected: true)
        first.customName = "Release notes"
        first.unread = true
        let second = chat(number: 1, sessionID: "a3c2e1f0-1111-4222-8333-944455556666", hasConversation: false)
        #expect(OpenChatsStore(baseDirectory: dir).save([first, second]))

        let loaded = OpenChatsStore(baseDirectory: dir).load()
        #expect(loaded == [first, second])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("open-chats.json").path))
    }

    @Test func anUnchangedListIsNotWrittenAgain() throws {
        let store = OpenChatsStore(baseDirectory: try tempDirectory())
        #expect(store.save([chat()]))
        #expect(!store.save([chat()]))
        #expect(store.save([]))
        #expect(store.load().isEmpty)
    }

    @Test func aMissingOrBrokenFileMeansNoChats() throws {
        let dir = try tempDirectory()
        let store = OpenChatsStore(baseDirectory: dir)
        #expect(store.load().isEmpty)
        try Data("{ not json".utf8).write(to: store.fileURL)
        #expect(store.load().isEmpty)
    }

    // MARK: - Restore plan

    @Test func aChatWithItsTranscriptResumes() {
        let items = OpenChatsRestore.plan([chat()], spaces: [project]) { $0 == "/t/a.jsonl" }
        #expect(items.count == 1)
        #expect(items.first?.resumeSessionID == sessionID)
        #expect(items.first?.conversationLost == false)
    }

    @Test func aChatWhoseTranscriptIsGoneStartsOverAndSaysSo() {
        let items = OpenChatsRestore.plan([chat()], spaces: [project]) { _ in false }
        #expect(items.count == 1)
        #expect(items.first?.resumeSessionID == nil)
        #expect(items.first?.conversationLost == true)
    }

    @Test func aChatNothingWasSaidInStartsOverQuietly() {
        let items = OpenChatsRestore.plan(
            [chat(transcript: nil, hasConversation: false)], spaces: [project]) { _ in true }
        #expect(items.first?.resumeSessionID == nil)
        #expect(items.first?.conversationLost == false)
    }

    @Test func onlyAUUIDIsResumed() {
        let items = OpenChatsRestore.plan(
            [chat(sessionID: "x; rm -rf ~")], spaces: [project]) { _ in true }
        #expect(items.first?.resumeSessionID == nil)
        #expect(items.first?.conversationLost == true)
    }

    @Test func chatsOfDeletedProjectsAndUnknownStripsAreDropped() {
        let gone = UUID()
        let general = ProjectRepositoryService.generalProjectID
        let chats = [
            chat(project: gone),
            chat(root: UUID()),
            chat(root: WorkspaceTerminalStore.assistantKey, project: general),
            chat(number: 3),
        ]
        let items = OpenChatsRestore.plan(chats, spaces: [project, general]) { _ in true }
        #expect(items.map(\.chat.rootID) == [WorkspaceTerminalStore.assistantKey, project])
        #expect(items.map(\.chat.number) == [1, 3])
    }

    @Test func noRootGetsMoreThanTheSessionLimit() {
        let chats = (1...(WorkspaceTerminalStore.maxSessions + 2)).map { chat(number: $0) }
        let items = OpenChatsRestore.plan(chats, spaces: [project]) { _ in true }
        #expect(items.count == WorkspaceTerminalStore.maxSessions)
        #expect(items.map(\.chat.number) == Array(1...WorkspaceTerminalStore.maxSessions))
    }

    // MARK: - Hooks and launch flags

    @Test func hookPayloadsReportTheConversation() {
        let payload = Data("""
            {"hook_event_name":"SessionStart","source":"startup","session_id":"\(sessionID)",
             "transcript_path":"/Users/x/.claude/projects/-a/\(sessionID).jsonl","cwd":"/a"}
            """.utf8)
        #expect(HookConversation(payload: payload)
            == HookConversation(sessionID: sessionID, transcriptPath: "/Users/x/.claude/projects/-a/\(sessionID).jsonl"))

        let noPath = Data(#"{"hook_event_name":"Stop","session_id":"\#(sessionID)","transcript_path":""}"#.utf8)
        #expect(HookConversation(payload: noPath)?.transcriptPath == nil)
    }

    @Test func payloadsWithoutASessionReportNone() {
        #expect(HookConversation(payload: Data(#"{"hook_event_name":"ClaudeExited","exit_code":0}"#.utf8)) == nil)
        #expect(HookConversation(payload: Data(#"{"session_id":"not-a-uuid"}"#.utf8)) == nil)
        #expect(HookConversation(payload: Data("garbage".utf8)) == nil)
    }

    @Test func aTabResumesOrStartsUnderItsOwnID() {
        #expect(OpenChat.launchArguments(resume: sessionID, newSessionID: "n") == "--resume \(sessionID)")
        #expect(OpenChat.launchArguments(resume: nil, newSessionID: sessionID) == "--session-id \(sessionID)")
    }
}
