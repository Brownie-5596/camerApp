import SwiftUI
import UniformTypeIdentifiers

/// A slot that was tapped.
private struct SpotChoice: Identifiable {
    let spot: CardSpot
    var id: String { "\(spot)" }
}

/// The card case: what's in each camera, and every slot with what's in it.
struct CardHolderView: View {
    @ObservedObject var store: CardStore
    let theme: Theme
    @Environment(\.dismiss) private var dismiss
    @State private var section = 1
    @State private var choice: SpotChoice?
    /// A card waiting to be dropped into the next slot tapped.
    @State private var movingCard: UUID?
    @State private var showList = false
    @State private var showLog = false
    @State private var showDevices = false
    @State private var importing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let text = store.instructions { instructionBanner(text) }
                    if let id = movingCard, let card = store.data.cards.first(where: { $0.id == id }) {
                        movingBanner(card)
                    }
                    cameras
                    counts
                    Picker("Section", selection: $section) {
                        ForEach(1...CardCase.sections, id: \.self) { number in
                            Text("Section \(number)").tag(number)
                        }
                    }
                    .pickerStyle(.segmented)
                    caseGrid
                    legend
                }
                .padding(16)
            }
            .background(Color.black)
            .foregroundStyle(theme.primary)
            .navigationTitle("SD cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { menu }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $choice) { choice in
                SlotSheet(store: store, spot: choice.spot, theme: theme) { id in movingCard = id }
                    .presentationBackground(.black)
            }
            .sheet(isPresented: $showList) {
                CardListView(store: store, theme: theme)
                    .presentationBackground(.black)
            }
            .sheet(isPresented: $showLog) {
                CardLogView(store: store, theme: theme)
                    .presentationBackground(.black)
            }
            .sheet(isPresented: $showDevices) {
                CardDevicesView(store: store, theme: theme)
                    .presentationBackground(.black)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result { store.restore(from: url) }
            }
        }
    }

    private var menu: some View {
        Menu {
            Button { showList = true } label: { Label("All cards", systemImage: "list.bullet") }
            Button { showLog = true } label: { Label("Log", systemImage: "clock") }
            Button { showDevices = true } label: { Label("Cameras", systemImage: "camera") }
            Button {
                UIPasteboard.general.string = store.summary
                store.instructions = "Summary copied. Paste it into Notes or a message."
            } label: { Label("Copy summary", systemImage: "doc.on.doc") }
            ShareLink(item: CardStore.fileURL) { Label("Save a backup", systemImage: "square.and.arrow.up") }
            Button { importing = true } label: { Label("Restore a backup…", systemImage: "square.and.arrow.down") }
            if store.canUndo {
                Button { store.undo() } label: { Label("Undo last change", systemImage: "arrow.uturn.backward") }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    // MARK: Banners

    private func instructionBanner(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.callout.bold())
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                // Only when the text describes the change Undo would reverse.
                if store.canUndo && store.instructionsMatchUndo {
                    Button("Undo") { store.undo() }
                        .buttonStyle(.bordered)
                }
                Spacer()
                Button("OK") { store.instructions = nil }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(theme.accent.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.accent, lineWidth: 1))
    }

    private func movingBanner(_ card: MemoryCard) -> some View {
        HStack {
            Text("Tap a free slot for “\(card.displayName)”")
                .font(.callout.bold())
            Spacer()
            Button("Cancel") { movingCard = nil }
                .buttonStyle(.bordered)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).stroke(theme.accent, lineWidth: 1))
    }

    // MARK: Cameras

    private var cameras: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("IN CAMERAS")
                .font(.caption.bold())
                .foregroundStyle(theme.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                ForEach(store.data.devices) { device in
                    cameraTile(device)
                }
            }
            Text("SWAP puts the next empty card from the case in the camera and tells you where the old one goes (it's marked full with today's date).")
                .font(.caption2)
                .foregroundStyle(theme.secondary)
        }
    }

    private func cameraTile(_ device: CardDevice) -> some View {
        let card = store.data.card(at: .device(device.id))
        return VStack(alignment: .leading, spacing: 6) {
            Text(device.name)
                .font(.subheadline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 4) {
                if let card {
                    CardSwatch(card: card)
                    Text(card.displayName)
                        .lineLimit(1)
                } else {
                    Text("No card")
                        .foregroundStyle(theme.secondary)
                }
            }
            .font(.caption)
            Button {
                movingCard = nil
                store.quickSwap(device.id)
            } label: {
                Text(card == nil ? "LOAD" : "SWAP")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(theme.accent.opacity(0.25), in: Capsule())
            }
            .foregroundStyle(theme.accent)
            if card != nil {
                Button("Take out") { store.unload(device.id) }
                    .font(.caption2)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.07)))
    }

    // MARK: The case

    private var counts: some View {
        let inCase = store.data.cards.filter { $0.spot.isInCase }
        func line(_ kind: MemoryCard.Kind) -> String {
            let cards = inCase.filter { $0.kind == kind }
            let parts = MemoryCard.Status.allCases.map { status in
                "\(cards.filter { $0.status == status }.count) \(status.label.lowercased())"
            }
            return "\(kind.label): " + parts.joined(separator: " · ")
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(line(.sd))
            Text(line(.micro))
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(theme.secondary)
    }

    private var caseGrid: some View {
        VStack(spacing: 10) {
            ForEach(1...CardCase.rows, id: \.self) { row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(1...CardCase.columns, id: \.self) { column in
                        cell(CardCase.slot(section: section, row: row, column: column))
                    }
                }
            }
        }
    }

    private func cell(_ slot: String) -> some View {
        VStack(spacing: 5) {
            fullSlotTile(slot)
            HStack(spacing: 5) {
                ForEach(0..<CardCase.microsPerSlot, id: \.self) { index in
                    microTile(slot, index)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func fullSlotTile(_ slot: String) -> some View {
        let spot = CardSpot.slot(slot)
        let card = store.data.card(at: spot)
        let adapter = store.data.adapters.contains(slot)
        return Button { tapped(spot) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(CardCase.number(of: slot))
                        .font(.caption2.bold())
                        .foregroundStyle(theme.secondary)
                    if adapter {
                        Text("ADAPTER")
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .overlay(Capsule().stroke(theme.secondary, lineWidth: 1))
                            .foregroundStyle(theme.secondary)
                    }
                    Spacer(minLength: 0)
                    if let card {
                        Image(systemName: card.status.symbol)
                            .font(.caption2)
                            .foregroundStyle(card.status.color(theme))
                    }
                }
                if let card {
                    HStack(spacing: 4) {
                        CardSwatch(card: card)
                        Text(card.displayName)
                            .font(.footnote.bold())
                            .lineLimit(1)
                    }
                    Text(statusText(card))
                        .font(.caption2)
                        .foregroundStyle(card.status.color(theme))
                        .lineLimit(1)
                } else {
                    Text(adapter ? "Empty adapter" : "Empty slot")
                        .font(.caption)
                        .foregroundStyle(theme.secondary)
                    Text(" ")
                        .font(.caption2)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(tileBackground(card: card, spot: spot, radius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func microTile(_ slot: String, _ index: Int) -> some View {
        let spot = CardSpot.micro(slot, index)
        let card = store.data.card(at: spot)
        return Button { tapped(spot) } label: {
            HStack(spacing: 3) {
                if let card {
                    CardSwatch(card: card)
                    Text(card.displayName)
                        .font(.caption2.bold())
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: card.status.symbol)
                        .font(.system(size: 9))
                        .foregroundStyle(card.status.color(theme))
                } else {
                    Text("micro \(CardCase.microLetter(index))")
                        .font(.caption2)
                        .foregroundStyle(theme.secondary)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(tileBackground(card: card, spot: spot, radius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func statusText(_ card: MemoryCard) -> String {
        guard card.status != .empty, let filled = card.filledAt else { return card.status.label }
        return "\(card.status.label) · \(filled.formatted(.dateTime.month(.abbreviated).day()))"
    }

    /// Whether the card being moved can be dropped here.
    private func canDrop(at spot: CardSpot) -> Bool {
        guard let id = movingCard, let card = store.data.cards.first(where: { $0.id == id }) else { return false }
        return store.data.allows(card.kind, at: spot) && store.data.isFree(spot)
    }

    @ViewBuilder
    private func tileBackground(card: MemoryCard?, spot: CardSpot, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        if let card {
            shape
                .fill(card.status.color(theme).opacity(0.18))
                .overlay(shape.stroke(card.status.color(theme), lineWidth: 1.5))
        } else if canDrop(at: spot) {
            shape.stroke(theme.accent, lineWidth: 2)
        } else {
            shape.stroke(theme.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }

    private func tapped(_ spot: CardSpot) {
        // The card being moved was deleted, undone or replaced by a restore: leave move mode.
        if let id = movingCard, !store.data.cards.contains(where: { $0.id == id }) {
            movingCard = nil
        }
        if let id = movingCard {
            if store.move(id, to: spot) {
                movingCard = nil
            } else {
                store.instructions = "That slot is taken or doesn't fit this card. Tap another, or Cancel."
            }
            return
        }
        choice = SpotChoice(spot: spot)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(MemoryCard.Status.allCases) { status in
                Label(status.label, systemImage: status.symbol)
                    .foregroundStyle(status.color(theme))
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - A slot

/// Everything you can do with one slot: swap its card into a camera, mark it, move it, or fill an empty slot.
private struct SlotSheet: View {
    @ObservedObject var store: CardStore
    let spot: CardSpot
    let theme: Theme
    let onMove: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var newCard: UUID?

    var body: some View {
        NavigationStack {
            List {
                if let card = store.data.card(at: spot) {
                    cardSections(card)
                } else {
                    emptySections
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .foregroundStyle(theme.primary)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $newCard) { id in
                CardEditor(store: store, cardID: id, theme: theme)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var title: String {
        let text = store.data.describe(spot)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    @ViewBuilder
    private func cardSections(_ card: MemoryCard) -> some View {
        Section {
            NavigationLink {
                CardEditor(store: store, cardID: card.id, theme: theme)
            } label: {
                CardRow(card: card, place: nil, store: store, theme: theme)
            }
        } footer: {
            Text("Tap to give it a name (what's written on it), a colour, its size or notes.")
        }

        let cameras = store.data.devices.filter { $0.accepts(card.kind) }
        if !cameras.isEmpty {
            Section {
                ForEach(cameras) { device in
                    Button {
                        store.load(card.id, into: device.id)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Put in \(device.name)")
                                .font(.headline)
                            Text(swapDetail(device))
                                .font(.caption)
                                .foregroundStyle(theme.secondary)
                        }
                    }
                }
            } header: {
                Text("Swap into a camera")
            }
        }

        Section("Mark as") {
            HStack(spacing: 8) {
                ForEach(MemoryCard.Status.allCases) { status in
                    Button {
                        store.setStatus(card.id, status)
                    } label: {
                        Label(status.label, systemImage: status.symbol)
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(card.status == status ? status.color(theme) : theme.secondary)
                }
            }
        }

        Section {
            Button("Move to another slot…") {
                onMove(card.id)
                dismiss()
            }
            Button("Take out of the case") {
                store.move(card.id, to: .loose)
            }
        }
    }

    private func swapDetail(_ device: CardDevice) -> String {
        guard let old = store.data.card(at: .device(device.id)) else { return "The camera is empty" }
        return "“\(old.displayName)” comes out, marked full, and goes in its place"
    }

    /// What kind of card this empty spot takes.
    private var slotKind: MemoryCard.Kind {
        if case .slot(let slot) = spot, !store.data.adapters.contains(slot) { return .sd }
        return .micro
    }

    @ViewBuilder
    private var emptySections: some View {
        Section {
            Button("New \(slotKind.label) card here") {
                newCard = store.addCard(slotKind, at: spot)
            }
            if case .slot(let slot) = spot {
                if store.data.adapters.contains(slot) {
                    Button("Take the adapter out", role: .destructive) {
                        store.setAdapter(slot, present: false)
                    }
                } else {
                    Button("Put a microSD adapter here") {
                        store.setAdapter(slot, present: true)
                    }
                }
            }
        } header: {
            Text("Add")
        } footer: {
            if case .slot(let slot) = spot, store.data.adapters.contains(slot) {
                Text("This slot has a microSD adapter: it holds a microSD card.")
            }
        }

        let cameras = store.data.devices.filter { device in
            guard let card = store.data.card(at: .device(device.id)) else { return false }
            return store.data.allows(card.kind, at: spot)
        }
        if !cameras.isEmpty {
            Section("Take a card out of a camera") {
                ForEach(cameras) { device in
                    Button {
                        store.unload(device.id, to: spot)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("From \(device.name)")
                                .font(.headline)
                            Text("“\(store.data.card(at: .device(device.id))?.displayName ?? "")” goes here, marked full")
                                .font(.caption)
                                .foregroundStyle(theme.secondary)
                        }
                    }
                }
            }
        }

        let loose = store.data.cards.filter { $0.spot == .loose && store.data.allows($0.kind, at: spot) }
        if !loose.isEmpty {
            Section("Put back a card that's out of the case") {
                ForEach(loose) { card in
                    Button {
                        store.move(card.id, to: spot)
                        dismiss()
                    } label: {
                        CardRow(card: card, place: nil, store: store, theme: theme)
                    }
                }
            }
        }
    }
}

// MARK: - Card details

/// A small square in the card's colour tag (or its type when it has none).
struct CardSwatch: View {
    let card: MemoryCard

    var body: some View {
        let tag = card.colorTag.flatMap { CardColor(rawValue: $0) }
        RoundedRectangle(cornerRadius: 2)
            .fill(tag?.color ?? Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(tag == nil ? 0.5 : 0.25), lineWidth: 1))
            .frame(width: card.kind == .sd ? 9 : 7, height: card.kind == .sd ? 11 : 9)
    }
}

/// One card in a list: name, type, status and where it is.
struct CardRow: View {
    let card: MemoryCard
    /// Where it is; nil to leave it out (it's obvious from context).
    let place: String?
    @ObservedObject var store: CardStore
    let theme: Theme

    var body: some View {
        HStack(spacing: 10) {
            CardSwatch(card: card)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(card.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(card.kind.label)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .overlay(Capsule().stroke(theme.secondary, lineWidth: 1))
                        .foregroundStyle(theme.secondary)
                }
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(theme.secondary)
                }
            }
            Spacer(minLength: 4)
            if case .device = card.spot {
                Label("In camera", systemImage: "camera.fill")
                    .font(.caption.bold())
                    .foregroundStyle(theme.accent)
            } else {
                Label(card.status.label, systemImage: card.status.symbol)
                    .font(.caption.bold())
                    .foregroundStyle(card.status.color(theme))
            }
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let place { parts.append(place) }
        if card.status != .empty, let filled = card.filledAt {
            var text = "filled \(filled.formatted(date: .abbreviated, time: .shortened))"
            if let source = card.source { text += " by \(source)" }
            parts.append(text)
        }
        if !card.capacity.isEmpty { parts.append(card.capacity) }
        return parts.joined(separator: " · ")
    }
}

/// Name, colour, size, status and notes for one card.
struct CardEditor: View {
    @ObservedObject var store: CardStore
    let cardID: UUID
    let theme: Theme
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    private static let sizes = ["32 GB", "64 GB", "128 GB", "256 GB", "512 GB", "1 TB"]

    var body: some View {
        Group {
            if let card = store.data.cards.first(where: { $0.id == cardID }) {
                form(card)
            } else {
                Text("This card was deleted.")
                    .foregroundStyle(theme.secondary)
            }
        }
        .navigationTitle("Card")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Edits go straight to the store, so nothing is lost if the sheet is swiped away.
    private func binding<Value>(_ keyPath: WritableKeyPath<MemoryCard, Value>, _ card: MemoryCard) -> Binding<Value> {
        Binding(
            get: { (store.data.cards.first { $0.id == cardID } ?? card)[keyPath: keyPath] },
            set: { value in
                guard var current = store.data.cards.first(where: { $0.id == cardID }) else { return }
                current[keyPath: keyPath] = value
                store.update(current)
            })
    }

    private func form(_ card: MemoryCard) -> some View {
        Form {
            Section {
                TextField("e.g. dragon, blue tape, 256 red", text: binding(\.name, card))
                    .textInputAutocapitalization(.never)
                colorRow(card)
            } header: {
                Text("What it looks like")
            } footer: {
                Text("Whatever is written or stuck on it, so you can spot it. Left blank it's called “\(card.kind == .sd ? "SD" : "micro") \(card.number)”.")
            }

            Section("Card") {
                Picker("Type", selection: binding(\.kind, card)) {
                    ForEach(MemoryCard.Kind.allCases) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .disabled(card.spot != .loose)
                TextField("Size, e.g. 128 GB", text: binding(\.capacity, card))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Self.sizes, id: \.self) { size in
                            Button(size) { binding(\.capacity, card).wrappedValue = size }
                                .buttonStyle(.bordered)
                                .font(.caption)
                        }
                    }
                }
            }

            Section("What's on it") {
                Picker("Status", selection: Binding(get: { card.status }, set: { store.setStatus(cardID, $0) })) {
                    ForEach(MemoryCard.Status.allCases) { status in
                        Text(status.label).tag(status)
                    }
                }
                .pickerStyle(.segmented)
                if card.status != .empty {
                    Picker("Filled by", selection: binding(\.source, card)) {
                        Text("—").tag(String?.none)
                        ForEach(store.data.devices) { device in
                            Text(device.name).tag(String?.some(device.name))
                        }
                        if let source = card.source, !store.data.devices.contains(where: { $0.name == source }) {
                            Text(source).tag(String?.some(source))
                        }
                    }
                    DatePicker("Filled on",
                               selection: Binding(get: { card.filledAt ?? Date() },
                                                  set: { binding(\.filledAt, card).wrappedValue = $0 }))
                }
            }

            Section("Notes") {
                TextField("Notes", text: binding(\.notes, card), axis: .vertical)
            }

            Section {
                LabeledContent("Where", value: store.data.describe(card.spot))
            }

            Section {
                Button("Delete this card", role: .destructive) { confirmDelete = true }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .foregroundStyle(theme.primary)
        .confirmationDialog("Delete “\(card.displayName)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                store.delete(cardID)
                dismiss()
            }
        }
    }

    private func colorRow(_ card: MemoryCard) -> some View {
        let tag = binding(\.colorTag, card)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button {
                    tag.wrappedValue = nil
                } label: {
                    Image(systemName: "nosign")
                        .frame(width: 28, height: 28)
                        .overlay(Circle().stroke(card.colorTag == nil ? theme.accent : Color.clear, lineWidth: 2))
                }
                .buttonStyle(.borderless)
                ForEach(CardColor.allCases) { color in
                    Button {
                        tag.wrappedValue = color.rawValue
                    } label: {
                        Circle()
                            .fill(color.color)
                            .frame(width: 24, height: 24)
                            .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 1))
                            .padding(2)
                            .overlay(Circle().stroke(card.colorTag == color.rawValue ? theme.accent : Color.clear, lineWidth: 2))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(color.rawValue)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Lists

/// Every card, filtered and sorted.
struct CardListView: View {
    @ObservedObject var store: CardStore
    let theme: Theme
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Filter.all
    @State private var order = Order.place
    @State private var search = ""

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case empty = "Empty"
        case full = "Full"
        case backedUp = "Backed up"
        case inCameras = "In cameras"
        case out = "Out of the case"
        var id: String { rawValue }
    }

    enum Order: String, CaseIterable, Identifiable {
        case place = "Place"
        case date = "Date"
        case name = "Name"
        var id: String { rawValue }
    }

    private var cards: [MemoryCard] {
        var cards = store.data.cards.filter { card in
            switch filter {
            case .all: return true
            case .empty: return card.status == .empty && !card.spot.isDevice
            case .full: return card.status == .full && !card.spot.isDevice
            case .backedUp: return card.status == .backedUp && !card.spot.isDevice
            case .inCameras: return card.spot.isDevice
            case .out: return card.spot == .loose
            }
        }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            cards = cards.filter { card in
                [card.displayName, card.notes, card.capacity, card.source ?? ""]
                    .contains { $0.lowercased().contains(query) }
            }
        }
        switch order {
        case .place:
            return cards.sorted { $0.spot.caseOrder < $1.spot.caseOrder }
        case .date:
            return cards.sorted { ($0.filledAt ?? .distantPast) > ($1.filledAt ?? .distantPast) }
        case .name:
            return cards.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }
                    Picker("Sort by", selection: $order) {
                        ForEach(Order.allCases) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    if cards.isEmpty {
                        Text(store.data.cards.isEmpty
                             ? "No cards yet. Tap a slot in the case to add one, or use + for a card that's out of the case."
                             : "No cards match.")
                            .foregroundStyle(theme.secondary)
                    }
                    ForEach(cards) { card in
                        NavigationLink {
                            CardEditor(store: store, cardID: card.id, theme: theme)
                        } label: {
                            CardRow(card: card, place: store.data.describe(card.spot), store: store, theme: theme)
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Names, notes, sizes")
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .foregroundStyle(theme.primary)
            .navigationTitle("All cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Menu {
                        Button("New SD card (out of the case)") { store.addCard(.sd, at: .loose) }
                        Button("New microSD card (out of the case)") { store.addCard(.micro, at: .loose) }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Everything that happened, newest first.
struct CardLogView: View {
    @ObservedObject var store: CardStore
    let theme: Theme
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                if store.data.log.isEmpty {
                    Text("Nothing yet. Swaps, new cards and changes show up here with the date and time.")
                        .foregroundStyle(theme.secondary)
                }
                ForEach(store.data.log) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.text)
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(theme.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .foregroundStyle(theme.primary)
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { confirmClear = true }
                        .disabled(store.data.log.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Clear the log?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear log", role: .destructive) { store.clearLog() }
            }
        }
    }
}

/// The cameras cards go into, and which card type each takes.
struct CardDevicesView: View {
    @ObservedObject var store: CardStore
    let theme: Theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.data.devices) { device in
                    Section {
                        TextField("Name", text: Binding(
                            get: { store.data.device(device.id)?.name ?? "" },
                            set: { name in store.editDevice(device.id) { $0.name = name } }))
                        Picker("Takes", selection: Binding(
                            get: { store.data.device(device.id)?.takes ?? .any },
                            set: { takes in store.editDevice(device.id) { $0.takes = takes } })) {
                            ForEach(CardDevice.Takes.allCases) { takes in
                                Text(takes.label).tag(takes)
                            }
                        }
                        Button("Remove this camera", role: .destructive) {
                            store.deleteDevice(device.id)
                        }
                    }
                }
                Section {
                    Button("Add a camera") { store.addDevice() }
                } footer: {
                    Text("“Takes” decides which cards SWAP picks: SD, microSD or either. A card in a removed camera is kept as out of the case.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .foregroundStyle(theme.primary)
            .navigationTitle("Cameras")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
