import LedgerCore
import PhotosUI
import SwiftUI
import UIKit

struct EntryView: View {
    let model: LedgerHomeModel
    @State private var draft: EntryDraft
    @Namespace private var selectedType
    @State private var confirmDiscard = false
    @GestureState(resetTransaction: Transaction(animation: LedgerMotion.sheet)) private var pull: CGFloat = 0
    @State private var typing = false
    @State private var importing = false
    @State private var saving = false
    @State private var imports: [PhotosPickerItem] = []
    @State private var preview = false
    @State private var confirmPhoto: String?
    @State private var notice: String?
    @State private var fetchingRate = false
    @FocusState private var allocationFocus: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: LedgerHomeModel, input: HomeInput, current: String, type: LedgerEntryType,
        original: Fields? = nil, clipboardImage: Data? = nil, prefill: EntryPrefill? = nil
    ) {
        self.model = model
        _draft = State(
            initialValue: EntryDraft(
                input: input, current: current, type: type,
                original: original, clipboardImage: clipboardImage, prefill: prefill))
    }

    private var accent: Color { Color(uiColor: model.tint) }
    private var hidden: Bool {
        draft.categoryID == nil || typing || allocationFocus != nil || draft.collapsed || draft.choosing
    }
    private var busy: Bool { saving || importing }

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let height = max(250, (geo.size.height + safe.top + safe.bottom) * draft.heightPercent / 100)
            ZStack {
                VStack(spacing: 0) {
                    header
                        .contentShape(Rectangle())
                        .simultaneousGesture(closeGesture)
                    ScrollView {
                        if draft.trading {
                            TradePanel(
                                draft: $draft, model: model, notice: $notice,
                                allocationFocus: $allocationFocus, activate: activate)
                        } else {
                            EntryCategories(
                                draft: draft, expanded: $draft.expanded, accent: accent,
                                bottom: safe.bottom, select: choose)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
                    .background { Color.page.onTapGesture { stopTyping() } }
                    if draft.selected != nil {
                        bottom(height: height, safe: safe.bottom)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : LedgerMotion.sheet, value: draft.categoryID == nil)
                .background(Color.page.ignoresSafeArea())
                .ignoresSafeArea(.container, edges: .bottom)
                .disabled(saving || draft.choosing || preview)
                .accessibilityHidden(draft.choosing || preview)
                if draft.choosing {
                    TradeCategoryPicker(draft: draft, accent: accent, choose: choose) {
                        if draft.categoryID == nil { model.overlay = nil } else { draft.choosing = false }
                    }
                }
                if preview {
                    AttachmentViewer(keys: draft.photos.map(\.id), load: previewImage) { preview = false }
                }
            }
        }
        .offset(y: reduceMotion ? 0 : pull)
        .background {
            if pull > 0 && !reduceMotion {
                Color.black.opacity(0.10).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .confirmationDialog("放弃本次编辑？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃编辑", role: .destructive) {
                guard !busy else { return }
                model.overlay = nil
            }
            Button("继续编辑", role: .cancel) {}
        }
        .task { await loadExistingPhotos() }
        .task(id: draft.currency) { await loadRateIfNeeded() }
        .onChange(of: draft.choosing) { _, value in if value { stopTyping() } }
        .onChange(of: imports) { _, selected in
            guard !selected.isEmpty else { return }
            importing = true
            Task { await readPhotos(selected) }
        }
        .alert(
            "确定要删除这张图片吗？",
            isPresented: Binding(
                get: { confirmPhoto != nil }, set: { if !$0 { confirmPhoto = nil } }), presenting: confirmPhoto
        ) { id in
            Button("取消", role: .cancel) {}
            Button("确定", role: .destructive) { draft.removePhoto(id) }
        } message: { _ in
            Text("注意：保存账目后，该图片将从本地和云端永久删除，不可恢复。")
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("确定", role: .cancel) {}
        }
    }

    // A pull starts on the header only. Lists, category grids and photo strips
    // retain their own gestures. Never discard a populated draft by swiping.
    private var canPull: Bool {
        !busy && !preview && !draft.choosing && !confirmDiscard && notice == nil && confirmPhoto == nil
    }

    private var closeGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($pull) { value, distance, _ in
                let translation = value.translation
                guard canPull, !reduceMotion, translation.height > abs(translation.width) * 1.6 else { return }
                let y = translation.height
                distance = 340 * y / (340 + y)
            }
            .onEnded { value in
                guard canPull,
                    LedgerMotion.shouldClose(value.translation, predicted: value.predictedEndTranslation)
                else { return }
                if typing || allocationFocus != nil {
                    stopTyping()
                } else if draft.original != nil || draft.categoryID != nil || draft.amount.raw != "0"
                    || !draft.note.isEmpty || !draft.photos.isEmpty || model.entryPrefill != nil
                {
                    confirmDiscard = true
                } else {
                    model.overlay = nil
                }
            }
    }

    private var header: some View {
        HStack {
            Button("取消") { model.overlay = nil }
                .font(.system(size: 16)).foregroundStyle(Color.secondaryInk)
            Spacer()
            HStack(spacing: 0) {
                segment(.expense, draft.trading ? "买入" : "支出")
                segment(.income, draft.trading ? "卖出" : "收入")
            }
            .padding(2).background(Color.pair(0xe5e7eb, 0x27272a), in: RoundedRectangle(cornerRadius: 8))
            .animation(reduceMotion ? nil : LedgerMotion.selection, value: draft.type)
            Spacer()
            Color.clear.frame(width: 40, height: 1)
        }
        .padding(.horizontal, 16).frame(height: 56)
    }

    private func segment(_ type: LedgerEntryType, _ label: String) -> some View {
        let active = draft.type == type
        return Button {
            guard !active else { return }
            stopTyping()
            draft.changeType(type)
            model.play(.tick, haptic: .light)
        } label: {
            Text(label).font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.ink : .secondaryInk)
                .padding(.horizontal, 24).frame(height: 32)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 6).fill(Color.active).smallShadow()
                            .matchedGeometryEffect(id: "kind", in: selectedType)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func bottom(height: CGFloat, safe: CGFloat) -> some View {
        VStack(spacing: 0) {
            if !draft.photos.isEmpty { thumbnails }
            EntryNote(
                draft: $draft, typing: $typing, imports: $imports, accent: accent, hidden: hidden,
                paste: addPhotos, activate: { activate(.amount) },
                toggle: {
                    let wasHidden = hidden
                    stopTyping()
                    draft.collapsed = !wasHidden
                    model.play(.tick, haptic: .light)
                })
            if draft.trading {
                TradeSummary(draft: draft, accent: accent, loading: fetchingRate, activate: activate)
            }
            EntryKeypad(draft: $draft, model: model, safeBottom: safe, saving: busy, submit: submit)
                .frame(height: hidden ? 0 : height)
                .opacity(hidden ? 0 : 1).clipped().allowsHitTesting(!hidden).accessibilityHidden(hidden)
        }
        .padding(.bottom, hidden && !typing && allocationFocus == nil ? safe : 0)
        .animation(reduceMotion ? nil : LedgerMotion.sheet, value: hidden)
        .background(Color.card)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .shadow(color: .black.opacity(0.10), radius: 10, y: -5)
    }

    private var thumbnails: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(draft.photos) { item in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            stopTyping()
                            preview = true
                        } label: {
                            Group {
                                if let data = item.bytes, let image = UIImage(data: data) {
                                    Image(uiImage: image).resizable().scaledToFill()
                                } else if item.failed {
                                    LedgerIcon("Image", 20).foregroundStyle(Color.secondaryInk)
                                } else {
                                    ProgressView()
                                }
                            }
                            .frame(width: 64, height: 64).clipped()
                        }
                        .accessibilityLabel(item.failed ? "图片加载失败" : "预览图片")
                        Button {
                            confirmPhoto = item.id
                        } label: {
                            LedgerIcon("X", 12).foregroundStyle(.white).padding(4)
                                .background(
                                    Color.black.opacity(0.5), in: UnevenRoundedRectangle(bottomLeadingRadius: 8))
                        }
                        .accessibilityLabel("删除图片")
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.pair(0xe5e7eb, 0x3f3f46)))
                }
            }.padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden).frame(height: 88)
        .background(Color.pair(0xf9fafb, 0x18181b))
        .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
    }

    private func choose(_ item: Fields) {
        stopTyping()
        draft.choose(item)
        model.play(.click, haptic: .light)
    }
    private func stopTyping() {
        typing = false
        allocationFocus = nil
    }
    private func activate(_ field: EntryDraft.Field) {
        stopTyping()
        draft.field = field
        draft.collapsed = false
    }
    private func addPhotos(_ images: [Data]) {
        for data in images {
            guard UIImage(data: data) != nil else {
                notice = "图片读取失败，请重试。"
                continue
            }
            draft.photos.append(EntryPhoto(data: data))
            model.play(.success)
        }
    }
    private func readPhotos(_ choices: [PhotosPickerItem]) async {
        defer {
            imports = []
            importing = false
        }
        for item in choices {
            if let data = try? await item.loadTransferable(type: Data.self) {
                addPhotos([data])
            } else {
                notice = "图片读取失败，请重试。"
            }
        }
    }
    private func previewImage(_ key: String) async throws -> Data? {
        guard let photo = draft.photos.first(where: { $0.id == key }) else { return nil }
        if let bytes = photo.bytes { return bytes }
        guard photo.original else { return nil }
        return try await model.attachment(key)
    }

    private func loadExistingPhotos() async {
        for key in draft.photos.filter(\.original).map(\.id) {
            if Task.isCancelled { return }
            let data = try? await model.attachment(key)
            guard let i = draft.photos.firstIndex(where: { $0.id == key }) else { continue }
            draft.photos[i].bytes = data
            draft.photos[i].failed = data == nil
        }
    }
    private func loadRateIfNeeded() async {
        let code = draft.currency
        fetchingRate = false
        guard draft.trading, code != "CNY", draft.rate == nil else { return }
        fetchingRate = true
        let rate = try? await model.rateForEntry(code, force: true)
        guard !Task.isCancelled, code == draft.currency else { return }
        draft.previewRates[code] = rate
        fetchingRate = false
    }

    private func submit() {
        guard !busy, draft.selected != nil else { return }
        do { guard try draft.amount.result() > 0 else { return } } catch {
            notice = error.localizedDescription
            return
        }
        saving = true
        let snapshot = draft
        Task {
            defer { saving = false }
            do {
                var rate = snapshot.rate
                if snapshot.trading && snapshot.currency != "CNY" && snapshot.bookedRate == nil {
                    rate = try? await model.rateForEntry(snapshot.currency, force: false)
                }
                let request = try snapshot.saveRequest(rate: rate)
                try await model.saveFromEntry(request)
            } catch LedgerFailure.incompleteInventory {
                notice = "库存不足或买入记录已被使用，请核对日期、批次和数量。"
            } catch LedgerFailure.invalidRecord {
                notice = "保存失败，请检查分类、金额和账本。"
            } catch { notice = error.localizedDescription }
        }
    }
}
