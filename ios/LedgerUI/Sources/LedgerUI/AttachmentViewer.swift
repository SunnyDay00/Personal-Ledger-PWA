import SwiftUI
import UIKit

/// Shared by persisted attachment keys and images which have not been saved yet.
/// Only a foreground user action mounts this view. Page order follows the input keys.
public struct AttachmentViewer: View {
    private let keys: [String]
    private let initial: [Data]
    private let load: (String) async throws -> Data?
    private let close: () -> Void
    @State private var pages: [UIImage] = []
    @State private var index = 0
    @State private var loading = true

    public init(keys: [String], load: @escaping (String) async throws -> Data?, close: @escaping () -> Void) {
        self.keys = keys
        self.initial = []
        self.load = load
        self.close = close
    }

    public init(images: [Data], close: @escaping () -> Void) {
        self.keys = []
        self.initial = images
        self.load = { _ in nil }
        self.close = close
    }

    static func wrapped(_ index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (index + delta + count) % count
    }

    public var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.9))
                .ignoresSafeArea().onTapGesture(perform: close)
            VStack(spacing: 0) {
                HStack {
                    Text("\(index + 1) / \(keys.isEmpty ? initial.count : keys.count)")
                        .font(.system(size: 14, weight: .medium))
                    Spacer()
                    control("X", "关闭", size: 20, padding: 8, action: close)
                }
                .padding(16)
                content.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
                if pages.count > 1 {
                    HStack(spacing: 32) {
                        control("ChevronLeft", "上一张", size: 24, padding: 12) {
                            index = Self.wrapped(index, by: -1, count: pages.count)
                        }
                        control("ChevronRight", "下一张", size: 24, padding: 12) {
                            index = Self.wrapped(index, by: 1, count: pages.count)
                        }
                    }
                    .padding(32)
                }
            }
            .foregroundStyle(.white)
        }
        .accessibilityAction(.escape, close)
        .task(id: keys) {
            loading = true
            index = 0
            var loaded = initial.compactMap { UIImage(data: $0) }
            for key in keys {
                guard !Task.isCancelled else { return }
                do {
                    if let bytes = try await load(key), let image = UIImage(data: bytes) {
                        loaded.append(image)
                    }
                } catch is CancellationError { return } catch { continue }
            }
            guard !Task.isCancelled else { return }
            pages = loaded
            loading = false
        }
    }

    @ViewBuilder private var content: some View {
        if loading {
            VStack(spacing: 8) {
                TimelineView(.animation) { frame in
                    let turn = frame.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                    LedgerIcon("Loader", 32).rotationEffect(.degrees(turn * 360))
                }
                Text("加载中...").font(.system(size: 14))
            }
        } else if pages.indices.contains(index) {
            Image(uiImage: pages[index]).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.25), radius: 25, y: 12)
                .accessibilityLabel("图片 \(index + 1)")
        } else {
            Text("图片加载失败").font(.system(size: 16)).foregroundStyle(.white.opacity(0.5))
        }
    }

    private func control(
        _ name: String, _ label: String, size: CGFloat, padding: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            LedgerIcon(name, size).padding(padding).background(.white.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}
