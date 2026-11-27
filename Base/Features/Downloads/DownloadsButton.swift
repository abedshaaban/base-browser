import AppKit
import SwiftUI

/// Toolbar button that appears once something has been downloaded, with a popover listing downloads.
struct DownloadsButton: View {
    @State private var isPresented = false
    private var manager: DownloadManager { .shared }

    var body: some View {
        // The group is always in the hierarchy so the first download (which also makes the
        // button appear) can still open the popover.
        Group {
            if !manager.items.isEmpty {
                ToolbarIconButton(systemImage: "arrow.down.circle", help: ShortcutMap.current.hint("Downloads", .showDownloads)) { isPresented.toggle() }
                    .overlay {
                        if let progress = manager.overallProgress {
                            Circle()
                                .trim(from: 0, to: max(0.03, progress))
                                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(3)
                                .allowsHitTesting(false)
                                .animation(.easeOut(duration: 0.2), value: progress)
                        }
                    }
                    .popover(isPresented: $isPresented, arrowEdge: .bottom) { DownloadsList().systemAppearance() }
            }
        }
        .onChange(of: manager.revealRequest) {
            // Let the button finish appearing before anchoring a popover to it.
            Task { isPresented = true }
        }
    }
}

private struct DownloadsList: View {
    private var manager: DownloadManager { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                Button("Clear") { manager.clearInactive() }
                    .buttonStyle(.link)
                    .pointerStyle(.link)
                    .disabled(manager.items.allSatisfy(\.isActive))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(manager.items) { item in
                        DownloadRow(item: item)
                        if item.id != manager.items.last?.id { Divider().padding(.leading, 52) }
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 340)
    }
}

private struct DownloadRow: View {
    let item: DownloadManager.Item
    private var manager: DownloadManager { .shared }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: item.destination.pathExtension) ?? .data))
                .resizable()
                .frame(width: 28, height: 28)
                .opacity(item.state == .finished ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.filename)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isActive {
                    ProgressView(value: item.progress).controlSize(.small)
                }
                Text(status)
                    .font(.caption)
                    .foregroundStyle(isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            switch item.state {
            case .downloading:
                ToolbarIconButton(systemImage: "xmark.circle", help: "Cancel") { manager.cancel(item) }
            case .finished:
                ToolbarIconButton(systemImage: "magnifyingglass", help: "Show in Finder") { manager.revealInFinder(item) }
            case .failed, .cancelled:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if item.state == .finished { manager.open(item) } }
        .help(item.state == .finished ? "Double-click to open" : "")
    }

    private var isProblem: Bool {
        if case .failed = item.state { return true }
        return false
    }

    private var status: String {
        let source = item.sourceHost.map { " — \($0)" } ?? ""
        switch item.state {
        case .downloading: return "\(Int(item.progress * 100))%\(source)"
        case .finished: return "Done\(source)"
        case .failed(let reason): return "Failed: \(reason)"
        case .cancelled: return "Cancelled"
        }
    }
}
