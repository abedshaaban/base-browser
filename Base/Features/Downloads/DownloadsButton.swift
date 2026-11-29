import AppKit
import SwiftUI

/// Toolbar button that appears once something has been downloaded, with a popover listing downloads.
///
/// It shows what is going on without opening anything: it springs in with the first download, the
/// arrow drops each time a download starts, a ring fills while files come in (it spins when the
/// size isn't known), and a green tick shows for a moment when one is done.
struct DownloadsButton: View {
    @State private var isPresented = false
    @State private var isHovered = false
    @State private var showsDone = false
    @State private var doneTimer: Task<Void, Never>?
    private var manager: DownloadManager { .shared }

    var body: some View {
        // The group is always in the hierarchy so the first download (which also makes the
        // button appear) can still open the popover.
        Group {
            if !manager.items.isEmpty {
                Button { isPresented.toggle() } label: { icon }
                    .buttonStyle(ToolbarIconButtonStyle(isHighlighted: isHovered || isPresented))
                    .pointerStyle(.link)
                    .onHover { isHovered = $0 }
                    .help(ShortcutMap.current.hint("Downloads", .showDownloads))
                    .popover(isPresented: $isPresented, arrowEdge: .bottom) { DownloadsList().systemAppearance() }
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.45), value: manager.items.isEmpty)
        .onChange(of: manager.revealRequest) {
            // Let the button finish appearing before anchoring a popover to it.
            Task { isPresented = true }
        }
        .onChange(of: manager.finishedCount) { flashDone() }
    }

    private var icon: some View {
        let isDownloading = manager.isDownloading && !showsDone
        return ZStack {
            if isDownloading {
                DownloadRing(progress: manager.overallProgress)
                    .padding(5)
                    .transition(.opacity)
            }
            Image(systemName: showsDone ? "checkmark.circle.fill" : isDownloading ? "arrow.down" : "arrow.down.circle")
                .font(.system(size: isDownloading ? 9 : 13, weight: isDownloading ? .bold : .medium))
                .foregroundStyle(showsDone ? AnyShapeStyle(Color.green) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce.down.byLayer, options: .speed(0.8), value: manager.startedCount)
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.2), value: isDownloading)
    }

    /// The tick, for a moment; a download finishing during it starts the moment over.
    private func flashDone() {
        doneTimer?.cancel()
        withAnimation { showsDone = true }
        doneTimer = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation { showsDone = false }
        }
    }
}

/// A ring that fills with `progress`, or spins when it is nil (the size isn't known).
private struct DownloadRing: View {
    let progress: Double?

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.15), lineWidth: 2)
            if let progress {
                arc(to: max(0.04, progress))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.25), value: progress)
            } else {
                // Redrawn with the display only while it shows.
                TimelineView(.animation) { context in
                    let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
                    arc(to: 0.28).rotationEffect(.degrees(turn * 360 - 90))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func arc(to end: Double) -> some View {
        Circle()
            .trim(from: 0, to: end)
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}

private struct DownloadsList: View {
    private var manager: DownloadManager { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                Button("Clear") { withAnimation { manager.clearInactive() } }
                    .buttonStyle(.link)
                    .pointerStyle(.link)
                    .disabled(manager.items.allSatisfy(\.isActive))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(manager.items) { item in
                        DownloadRow(item: item)
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 340)
        }
        .frame(width: 360)
    }
}

/// One download. A finished one opens with a click on the row, and has buttons to open it and to
/// show it in the Finder; right-click has those and more.
private struct DownloadRow: View {
    let item: DownloadManager.Item
    @State private var isHovered = false
    private var manager: DownloadManager { .shared }

    private var isFinished: Bool { item.state == .finished }
    /// Finished, and the file is still where it was saved.
    private var canOpen: Bool { isFinished && manager.fileExists(item) }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: item.destination.pathExtension) ?? .data))
                .resizable()
                .frame(width: 32, height: 32)
                .opacity(canOpen ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.filename)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isActive {
                    if item.isSizeKnown {
                        ProgressView(value: item.progress).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                }
                Text(status)
                    .font(.caption)
                    .foregroundStyle(isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                switch item.state {
                case .downloading:
                    ToolbarIconButton(systemImage: "xmark.circle", help: "Cancel") { manager.cancel(item) }
                case .finished where canOpen:
                    ToolbarIconButton(systemImage: "arrow.up.forward.app", help: "Open") { manager.open(item) }
                    ToolbarIconButton(systemImage: "magnifyingglass", help: "Show in Finder") { manager.revealInFinder(item) }
                case .finished, .failed, .cancelled:
                    EmptyView()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(isHovered && canOpen ? 0.07 : 0))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { if canOpen { manager.open(item) } }
        .pointerStyle(canOpen ? .link : nil)
        .help(canOpen ? "Click to open" : "")
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        if canOpen {
            Button("Open") { manager.open(item) }
            Button("Show in Finder") { manager.revealInFinder(item) }
            Divider()
        }
        if item.sourceURL != nil {
            Button("Copy Download Address") { manager.copySourceAddress(item) }
        }
        if item.isActive {
            Button("Cancel Download") { manager.cancel(item) }
        } else {
            Button("Remove from List") { withAnimation { manager.remove(item) } }
        }
    }

    /// "12.3 MB of 27 MB — About 20 seconds left"; "12.3 MB so far" when the size isn't known.
    private var downloadingStatus: String {
        guard item.receivedBytes > 0 else { return "Starting…" }
        let received = Self.size(item.receivedBytes)
        guard let total = item.totalBytes else { return "\(received) so far" }
        let amounts = "\(received) of \(Self.size(total))"
        guard let seconds = item.secondsLeft else { return amounts }
        return "\(amounts) — \(DownloadEstimate.text(secondsLeft: seconds))"
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var isProblem: Bool {
        if case .failed = item.state { return true }
        return false
    }

    private var status: String {
        let source = item.sourceHost.map { " — \($0)" } ?? ""
        switch item.state {
        case .downloading: return downloadingStatus
        case .finished: return canOpen ? "Done\(source)" : "Moved or deleted"
        case .failed(let reason): return "Failed: \(reason)"
        case .cancelled: return "Cancelled"
        }
    }
}
