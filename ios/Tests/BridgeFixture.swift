import Foundation

/// The Python fixture drives these stages in separate processes so every read
/// exercises the persisted iPhone state after a simulated app termination.
@main
struct BridgeFixture {
    @MainActor
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let phase = CommandLine.arguments[2]
        let archive = PhoneArchive(directory: root.appendingPathComponent("phone"))
        let library = PhoneLibrary(archive: archive)
        let folder = root.appendingPathComponent("exchange")
        await library.load()
        if phase == "send" {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await library.select(folder)
            guard let destination = library.destination else { preconditionFailure("Missing destination") }
            var item = PhoneMeeting(title: "Weekly plan — Café", audioExtension: "caf")
            item.capture = .saved
            item.notes = "My private note"
            item.delivery = try PhoneDelivery(item: item, destination: destination.id, review: true)
            try library.save(item)
            try Data("sample".utf8).write(to: archive.audio(item)!)
            await library.syncNow()
            precondition(library.issues.isEmpty && library.meetings.first?.delivery?.sha256 != nil)
            let initial = try MacExchange(folder: folder).published()
            precondition(initial == nil)
            return
        }
        precondition(library.meetings.count == 1)
        var edit = library.meetings[0]
        await library.syncNow(includePublished: true)
        precondition(library.issues.isEmpty)
        let item = library.meetings[0]
        precondition(item.notes == (phase == "error" ? "Updated while sync was running" : "My private note"))
        precondition(item.delivery?.response?.status.rawValue == phase)
        if phase == "imported" {
            precondition(item.delivery?.response?.page == nil && item.returnedNotes == "")
            precondition(item.returnedTranscript == "")
        } else if phase == "review" {
            precondition(item.delivery?.response?.page == nil)
            precondition(item.delivery?.response?.message?.contains("Review") == true)
        } else if phase == "published" {
            let page = "https://chatgpt.com/space/page_Fixture"
            precondition(item.delivery?.response?.page?.absoluteString == page)
            precondition(item.returnedNotes.contains("Budget approved"))
            precondition(item.returnedTranscript == "Approved the budget.")
            precondition(item.displayNotes == "My private note")
            let links = try MacExchange(folder: folder).published()
            precondition(links?.count == 1 && links?.first?.title == item.title && links?.first?.url == page)
            edit.notes = "Updated while sync was running"
            try library.saveEdits(edit)
            precondition(library.meetings[0].delivery?.isPublished == true)
        } else if phase == "error" {
            precondition(item.delivery?.response?.page == nil && item.delivery?.isPublished == false)
            precondition(item.returnedNotes.contains("Budget approved") && item.returnedTranscript == "Approved the budget.")
            let links = try MacExchange(folder: folder).published()
            precondition(links?.isEmpty == true)
            try library.configure(nil)
            let connection = try archive.loadDestination()
            precondition(connection == nil)
        }
    }
}
