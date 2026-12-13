import Foundation
import SwiftUI

// MARK: - The physical case

/// The card case: two sections, each with 4 rows × 2 columns of full-size SD slots, and two microSD
/// slots under each full-size slot.
enum CardCase {
    static let sections = 2
    static let rows = 4
    static let columns = 2
    static let microsPerSlot = 2

    /// Full-size slots in reading order: "1-1" … "1-8", then "2-1" … "2-8" (section-slot).
    static let slots: [String] = (1...CardCase.sections).flatMap { (section: Int) -> [String] in
        (1...(CardCase.rows * CardCase.columns)).map { "\(section)-\($0)" }
    }

    static func slot(section: Int, row: Int, column: Int) -> String {
        "\(section)-\((row - 1) * columns + column)"
    }

    static func number(of slot: String) -> String {
        String(slot.split(separator: "-").last ?? "")
    }

    static func section(of slot: String) -> String {
        String(slot.split(separator: "-").first ?? "")
    }

    static func microLetter(_ index: Int) -> String {
        index == 0 ? "a" : "b"
    }
}

/// Where a card is.
enum CardSpot: Hashable, Codable {
    /// A full-size slot: an SD card, or a microSD card in an adapter sitting there.
    case slot(String)
    /// One of the two microSD slots under a full-size slot (index 0 = a, 1 = b).
    case micro(String, Int)
    /// In a camera.
    case device(UUID)
    /// Out of the case (in a computer, a bag…).
    case loose

    var isInCase: Bool {
        switch self {
        case .slot, .micro: return true
        case .device, .loose: return false
        }
    }

    /// Order in the case, so "the next empty card" goes slot by slot.
    var caseOrder: Int {
        switch self {
        case .slot(let slot): return (CardCase.slots.firstIndex(of: slot) ?? 999) * 3
        case .micro(let slot, let index): return (CardCase.slots.firstIndex(of: slot) ?? 999) * 3 + 1 + index
        case .device, .loose: return Int.max
        }
    }
}

// MARK: - Cards and cameras

struct MemoryCard: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case sd, micro
        var id: String { rawValue }
        var label: String { self == .sd ? "SD" : "microSD" }
    }

    enum Status: String, Codable, CaseIterable, Identifiable {
        case empty, full, backedUp
        var id: String { rawValue }

        var label: String {
            switch self {
            case .empty: return "Empty"
            case .full: return "Full"
            case .backedUp: return "Backed up"
            }
        }

        var symbol: String {
            switch self {
            case .empty: return "circle"
            case .full: return "circle.fill"
            case .backedUp: return "checkmark.circle.fill"
            }
        }

        func color(_ theme: Theme) -> Color {
            if theme.redMode { return theme.primary }
            switch self {
            case .empty: return .green
            case .full: return .orange
            case .backedUp: return Color(red: 0.35, green: 0.6, blue: 1)
            }
        }
    }

    var id = UUID()
    var kind: Kind
    /// Used for the default name ("SD 3", "micro 7") until it's given one.
    var number: Int
    /// What's written or stuck on it, e.g. "dragon".
    var name = ""
    var colorTag: String?
    var capacity = ""
    var notes = ""
    var status = Status.empty
    /// The camera that filled it.
    var source: String?
    var filledAt: Date?
    var spot = CardSpot.loose

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        return kind == .sd ? "SD \(number)" : "micro \(number)"
    }
}

/// Colours to tag a card with, to match a sticker or the card itself.
enum CardColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, pink, white, gray, black
    var id: String { rawValue }

    var color: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .white: return .white
        case .gray: return .gray
        case .black: return Color(white: 0.12)
        }
    }
}

struct CardDevice: Codable, Identifiable, Equatable {
    enum Takes: String, Codable, CaseIterable, Identifiable {
        case sd, micro, any
        var id: String { rawValue }

        var label: String {
            switch self {
            case .sd: return "SD"
            case .micro: return "microSD"
            case .any: return "Either"
            }
        }
    }

    var id = UUID()
    var name: String
    var takes: Takes

    func accepts(_ kind: MemoryCard.Kind) -> Bool {
        switch takes {
        case .any: return true
        case .sd: return kind == .sd
        case .micro: return kind == .micro
        }
    }

    static var defaults: [CardDevice] {
        [CardDevice(name: "857", takes: .any),
         CardDevice(name: "Insta360 X5", takes: .micro),
         CardDevice(name: "Other", takes: .any)]
    }
}

struct CardLogEntry: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var text: String
}

struct CardCaseData: Codable {
    var version = 1
    var cards: [MemoryCard] = []
    var devices: [CardDevice] = CardDevice.defaults
    /// Full-size slots holding a microSD adapter.
    var adapters: Set<String> = []
    var log: [CardLogEntry] = []
    var nextSDNumber = 1
    var nextMicroNumber = 1

    func card(at spot: CardSpot) -> MemoryCard? {
        cards.first { $0.spot == spot }
    }

    func device(_ id: UUID) -> CardDevice? {
        devices.first { $0.id == id }
    }

    /// Whether a card of this kind can go in this spot (ignoring what's there now).
    func allows(_ kind: MemoryCard.Kind, at spot: CardSpot) -> Bool {
        switch spot {
        case .slot(let slot): return adapters.contains(slot) ? kind == .micro : kind == .sd
        case .micro: return kind == .micro
        case .device(let id): return device(id)?.accepts(kind) ?? false
        case .loose: return true
        }
    }

    func isFree(_ spot: CardSpot) -> Bool {
        spot == .loose || card(at: spot) == nil
    }

    /// First free place in the case for a card of this kind (microSD: the micro slots, then adapters).
    func freeSpot(for kind: MemoryCard.Kind) -> CardSpot? {
        var spots: [CardSpot] = []
        for slot in CardCase.slots {
            if kind == .sd {
                spots.append(.slot(slot))
            } else {
                for index in 0..<CardCase.microsPerSlot { spots.append(.micro(slot, index)) }
            }
        }
        if kind == .micro {
            spots += CardCase.slots.filter { adapters.contains($0) }.map { CardSpot.slot($0) }
        }
        return spots.first { allows(kind, at: $0) && isFree($0) }
    }

    func describe(_ spot: CardSpot) -> String {
        switch spot {
        case .slot(let slot):
            let place = "section \(CardCase.section(of: slot)), slot \(CardCase.number(of: slot))"
            return adapters.contains(slot) ? place + " (adapter)" : place
        case .micro(let slot, let index):
            return "section \(CardCase.section(of: slot)), slot \(CardCase.number(of: slot)) micro \(CardCase.microLetter(index))"
        case .device(let id):
            return device(id)?.name ?? "a camera"
        case .loose:
            return "out of the case"
        }
    }
}

// MARK: - Store

/// Keeps track of the cards, saved on the phone after every change.
final class CardStore: ObservableObject {
    @Published private(set) var data: CardCaseData
    /// What to do with the actual cards after a quick action, e.g. "Put “dragon” into Insta360 X5…".
    @Published var instructions: String? {
        didSet { instructionsMatchUndo = false }
    }
    /// True while `instructions` describes the change that Undo would reverse (so the banner can
    /// offer Undo next to it without undoing something else).
    @Published private(set) var instructionsMatchUndo = false
    @Published private(set) var canUndo = false
    private var undoData: CardCaseData?

    /// The saved file (also what "Save a backup" shares).
    static let fileURL: URL = {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return folder.appendingPathComponent("SD cards.json")
    }()

    init() {
        if let raw = try? Data(contentsOf: Self.fileURL) {
            if let decoded = try? Self.decoder.decode(CardCaseData.self, from: raw) {
                data = decoded
                return
            }
            // Never overwrite a file that can't be read; keep it to one side.
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = Self.fileURL.deletingLastPathComponent().appendingPathComponent("SD cards unreadable \(stamp).json")
            try? FileManager.default.moveItem(at: Self.fileURL, to: aside)
        }
        data = CardCaseData()
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Self.encoder.encode(data).write(to: Self.fileURL, options: .atomic)
        } catch {
            instructions = "Couldn't save the card list: \(error.localizedDescription)"
        }
    }

    /// Makes a change that can be undone. `body` returns the log entry (nil = nothing to log).
    private func change(_ body: (inout CardCaseData) -> String?) {
        let before = data
        var copy = data
        guard let entry = body(&copy) else { return }
        undoData = before
        canUndo = true
        // Older instructions no longer go with what Undo would reverse.
        instructions = nil
        copy.log.insert(CardLogEntry(date: Date(), text: entry), at: 0)
        if copy.log.count > 1000 { copy.log.removeLast(copy.log.count - 1000) }
        data = copy
        save()
    }

    /// Shows instructions for the change just made, with Undo next to them.
    private func showForLastChange(_ message: String) {
        instructions = message
        instructionsMatchUndo = canUndo
    }

    func undo() {
        guard let undoData else { return }
        data = undoData
        self.undoData = nil
        canUndo = false
        instructions = "Undone."
        save()
    }

    private static func quoted(_ name: String) -> String {
        "“\(name)”"
    }

    // MARK: Cards

    /// Adds a new card at `spot` and returns its id.
    @discardableResult
    func addCard(_ kind: MemoryCard.Kind, at spot: CardSpot) -> UUID {
        let id = UUID()
        change { d in
            guard d.allows(kind, at: spot), d.isFree(spot) else { return nil }
            let number: Int
            if kind == .sd {
                number = d.nextSDNumber
                d.nextSDNumber += 1
            } else {
                number = d.nextMicroNumber
                d.nextMicroNumber += 1
            }
            let card = MemoryCard(id: id, kind: kind, number: number, spot: spot)
            d.cards.append(card)
            return "Added \(card.displayName) (\(kind.label)) at \(d.describe(spot))"
        }
        return id
    }

    /// Saves edits to a card's name, colour, size or notes (not undoable, not logged).
    func update(_ card: MemoryCard) {
        guard let index = data.cards.firstIndex(where: { $0.id == card.id }), data.cards[index] != card else { return }
        data.cards[index] = card
        undoData = nil
        canUndo = false
        save()
    }

    func setStatus(_ cardID: UUID, _ status: MemoryCard.Status) {
        change { d in
            guard let index = d.cards.firstIndex(where: { $0.id == cardID }), d.cards[index].status != status else { return nil }
            d.cards[index].status = status
            switch status {
            case .empty:
                // Wiped: the old contents' details no longer apply (the log keeps them).
                d.cards[index].source = nil
                d.cards[index].filledAt = nil
            case .full:
                if d.cards[index].filledAt == nil { d.cards[index].filledAt = Date() }
            case .backedUp:
                break
            }
            return "\(d.cards[index].displayName): marked \(status.label.lowercased())"
        }
    }

    /// Moves a card to a free spot in the case (or out of it). Returns false if it can't go there.
    @discardableResult
    func move(_ cardID: UUID, to spot: CardSpot) -> Bool {
        guard let card = data.cards.first(where: { $0.id == cardID }) else { return false }
        if case .device(let deviceID) = spot {
            guard data.device(deviceID)?.accepts(card.kind) == true else { return false }
            load(cardID, into: deviceID)
            return true
        }
        if case .device(let deviceID) = card.spot {
            guard spot == .loose || (data.allows(card.kind, at: spot) && data.isFree(spot)) else { return false }
            unload(deviceID, to: spot)
            return true
        }
        guard spot != card.spot, data.allows(card.kind, at: spot), data.isFree(spot) else { return false }
        change { d in
            guard let index = d.cards.firstIndex(where: { $0.id == cardID }) else { return nil }
            let from = d.describe(d.cards[index].spot)
            d.cards[index].spot = spot
            return "Moved \(d.cards[index].displayName): \(from) → \(d.describe(spot))"
        }
        return true
    }

    func delete(_ cardID: UUID) {
        change { d in
            guard let index = d.cards.firstIndex(where: { $0.id == cardID }) else { return nil }
            let card = d.cards.remove(at: index)
            return "Deleted \(card.displayName)"
        }
    }

    func setAdapter(_ slot: String, present: Bool) {
        change { d in
            guard d.card(at: .slot(slot)) == nil, d.adapters.contains(slot) != present else { return nil }
            if present {
                d.adapters.insert(slot)
                return "Put a microSD adapter in \(d.describe(.slot(slot)))"
            }
            d.adapters.remove(slot)
            return "Took the adapter out of \(d.describe(.slot(slot)))"
        }
    }

    // MARK: Cameras

    /// Puts a card into a camera. The card that was in the camera comes out marked Full (with the date
    /// and the camera) and goes where the new card came from, or into the next free slot.
    func load(_ cardID: UUID, into deviceID: UUID) {
        var message: String?
        change { d in
            guard let index = d.cards.firstIndex(where: { $0.id == cardID }),
                  let device = d.device(deviceID),
                  device.accepts(d.cards[index].kind),
                  d.cards[index].spot != .device(deviceID) else { return nil }
            let from = d.cards[index].spot
            let incoming = d.cards[index].displayName
            var steps = ["Put \(Self.quoted(incoming)) (from \(d.describe(from))) into \(device.name)."]
            var entry = "\(device.name): put in \(incoming) from \(d.describe(from))"
            // A card taken from another camera leaves that camera empty.
            d.cards[index].spot = .device(deviceID)
            if let oldIndex = d.cards.firstIndex(where: { $0.spot == .device(deviceID) && $0.id != cardID }) {
                var old = d.cards[oldIndex]
                old.status = .full
                old.source = device.name
                old.filledAt = Date()
                let destination: CardSpot
                if from.isInCase && d.allows(old.kind, at: from) && d.isFree(from) {
                    destination = from
                } else {
                    destination = d.freeSpot(for: old.kind) ?? .loose
                }
                old.spot = destination
                d.cards[oldIndex] = old
                if destination == .loose {
                    steps.append("No free slot for the old card \(Self.quoted(old.displayName)): keep it out of the case.")
                } else {
                    steps.append("Put the old card \(Self.quoted(old.displayName)) into \(d.describe(destination)).")
                }
                entry += "; took out \(old.displayName) (full) → \(d.describe(destination))"
            }
            message = steps.joined(separator: " ")
            return entry
        }
        if let message { showForLastChange(message) }
    }

    /// Storm-chasing swap: loads the next empty card in the case into the camera (empty cards first,
    /// then backed-up ones, never full ones) and puts the old card where the new one was.
    func quickSwap(_ deviceID: UUID) {
        guard let device = data.device(deviceID) else { return }
        let current = data.card(at: .device(deviceID))
        let preferred: MemoryCard.Kind = current?.kind ?? (device.takes == .micro ? .micro : .sd)
        func rank(_ card: MemoryCard) -> Int {
            (card.status == .empty ? 0 : 2) + (card.kind == preferred ? 0 : 1)
        }
        let candidates = data.cards
            .filter { $0.spot.isInCase && $0.status != .full && device.accepts($0.kind) }
            .sorted { a, b in
                rank(a) != rank(b) ? rank(a) < rank(b) : a.spot.caseOrder < b.spot.caseOrder
            }
        guard let pick = candidates.first else {
            let kind = device.takes == .any ? "" : device.takes.label + " "
            instructions = "No empty or backed-up \(kind)card in the case for \(device.name)."
            return
        }
        load(pick.id, into: deviceID)
    }

    /// Takes the card out of a camera, marked Full, into `spot` (or the next free slot).
    func unload(_ deviceID: UUID, to spot: CardSpot? = nil) {
        var message: String?
        change { d in
            guard let index = d.cards.firstIndex(where: { $0.spot == .device(deviceID) }),
                  let device = d.device(deviceID) else { return nil }
            var card = d.cards[index]
            card.status = .full
            card.source = device.name
            card.filledAt = Date()
            let destination: CardSpot
            if let spot, !spot.isDevice, d.allows(card.kind, at: spot), d.isFree(spot) {
                destination = spot
            } else {
                destination = d.freeSpot(for: card.kind) ?? .loose
            }
            card.spot = destination
            d.cards[index] = card
            message = destination == .loose
                ? "No free slot: keep \(Self.quoted(card.displayName)) from \(device.name) out of the case."
                : "Put \(Self.quoted(card.displayName)) from \(device.name) into \(d.describe(destination))."
            return "\(device.name): took out \(card.displayName) (full) → \(d.describe(destination))"
        }
        if let message { showForLastChange(message) }
    }

    func addDevice() {
        change { d in
            d.devices.append(CardDevice(name: "Camera \(d.devices.count + 1)", takes: .any))
            return "Added a camera"
        }
    }

    /// Renames a camera or changes what it takes (not undoable, not logged).
    func editDevice(_ id: UUID, _ edit: (inout CardDevice) -> Void) {
        guard let index = data.devices.firstIndex(where: { $0.id == id }) else { return }
        var device = data.devices[index]
        edit(&device)
        guard device != data.devices[index] else { return }
        data.devices[index] = device
        undoData = nil
        canUndo = false
        save()
    }

    func deleteDevice(_ id: UUID) {
        change { d in
            guard let index = d.devices.firstIndex(where: { $0.id == id }) else { return nil }
            let device = d.devices.remove(at: index)
            for i in d.cards.indices where d.cards[i].spot == .device(id) { d.cards[i].spot = .loose }
            return "Removed the camera \(device.name)"
        }
    }

    func clearLog() {
        change { d in
            guard !d.log.isEmpty else { return nil }
            d.log.removeAll()
            return "Cleared the log"
        }
    }

    // MARK: Backup

    /// Replaces everything with a saved backup (undoable).
    func restore(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let raw = try? Data(contentsOf: url),
              let restored = try? Self.decoder.decode(CardCaseData.self, from: raw) else {
            instructions = "That file isn't an SD card backup from CamerApp."
            return
        }
        change { d in
            d = restored
            return "Restored a backup (\(restored.cards.count) cards)"
        }
        showForLastChange("Backup restored: \(restored.cards.count) cards.")
    }

    /// Plain-text overview to paste anywhere.
    var summary: String {
        let d = data
        let date = Date().formatted(date: .abbreviated, time: .shortened)
        var lines = ["SD cards, \(date)"]
        for device in d.devices {
            let card = d.card(at: .device(device.id))
            lines.append("In \(device.name): \(card.map { "\($0.displayName) (\($0.kind.label))" } ?? "no card")")
        }
        for status in MemoryCard.Status.allCases {
            let cards = d.cards.filter { $0.status == status && !$0.spot.isDevice }
                .sorted { $0.spot.caseOrder < $1.spot.caseOrder }
            guard !cards.isEmpty else { continue }
            lines.append("")
            lines.append("\(status.label) (\(cards.count)):")
            for card in cards {
                var line = "• \(card.displayName) (\(card.kind.label)) — \(d.describe(card.spot))"
                if let filled = card.filledAt, status != .empty {
                    line += ", filled \(filled.formatted(date: .abbreviated, time: .omitted))"
                    if let source = card.source { line += " by \(source)" }
                }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension CardSpot {
    var isDevice: Bool {
        if case .device = self { return true }
        return false
    }
}
