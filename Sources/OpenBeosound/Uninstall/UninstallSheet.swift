import Foundation
import SwiftUI

/// The removal sheet: what will go, how big it is, then a live log of it going.
struct UninstallSheet: View {
    @ObservedObject var uninstaller: Uninstaller
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.line)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch uninstaller.phase {
                    case .review:   reviewBody
                    case .working, .finished: workBody
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().overlay(Theme.line)
            footer
        }
        .frame(width: 640, height: 580)
        .background(Theme.cream)
        .tinted()
        .task { await uninstaller.scan() }
    }

    // — header ————————————————————————————————————————————————

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if let image = Bundle.main.image(forResource: "AppIcon") ?? Bundle.main.image(forResource: "Logo256") {
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .opacity(uninstaller.phase == .finished ? 0.4 : 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Remove OpenBeosound").font(Theme.heading(18)).foregroundStyle(Theme.ink)
                Text(subtitle).font(Theme.body(11)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(16)
    }

    private var subtitle: String {
        switch uninstaller.phase {
        case .review:
            if uninstaller.scanning { return "Looking for everything this app has written…" }
            return "\(uninstaller.foundCount) of \(uninstaller.items.count) locations present · \(Uninstaller.size(uninstaller.totalBytes)) in total"
        case .working:  return "Removing…"
        case .finished: return "Freed \(Uninstaller.size(uninstaller.freed)) · \(uninstaller.onQuitItems.count) items go when the app quits"
        }
    }

    // — review ————————————————————————————————————————————————

    private var reviewBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This removes the app and everything it has stored on this Mac. Nothing outside the list below is touched, and your speakers keep their own settings — they are never contacted.")
                        .font(Theme.body(12)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if uninstaller.bundleBlocked {
                        Text("The folder holding the app is not writable, so the app bundle itself will have to be dragged to the Trash by hand. Everything else still goes.")
                            .font(Theme.body(11)).foregroundStyle(Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            itemGroup("Removed straight away", uninstaller.liveItems)
            itemGroup("Removed the moment the app quits", uninstaller.onQuitItems)

            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The app cannot delete the bundle it is running from, or the log it is still writing to. A small shell helper waits for this process to exit and finishes the job. This is all of it:")
                        .font(Theme.body(11)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Uninstaller.helperScript(trash: uninstaller.moveToTrash))
                        .font(Theme.mono(10)).foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.cream)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Picker("", selection: $uninstaller.moveToTrash) {
                        Text("Move the app to the Trash").tag(true)
                        Text("Delete it permanently").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                }
            }
        }
    }

    private func itemGroup(_ title: String, _ items: [RemovalItem]) -> some View {
        CardBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(Theme.heading(14)).foregroundStyle(Theme.ink)
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(item.exists ? Theme.terra : Theme.line)
                            .frame(width: 7, height: 7)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(Theme.body(12, weight: .semibold))
                                .foregroundStyle(item.exists ? Theme.ink : Theme.muted)
                            Text(item.displayPath)
                                .font(Theme.mono(10)).foregroundStyle(Theme.muted)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.detail)
                                .font(Theme.body(11)).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Text(status(of: item))
                            .font(Theme.mono(10))
                            .foregroundStyle(item.exists ? Theme.ink : Theme.muted)
                    }
                }
            }
        }
    }

    /// The right-hand column of a row: a size for a file, on/off for the login-item registration.
    private func status(of item: RemovalItem) -> String {
        if item.path == nil { return item.exists ? "enabled" : "not enabled" }
        return item.exists ? Uninstaller.size(item.bytes) : "not present"
    }

    // — working and finished ————————————————————————————————————

    private var workBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if uninstaller.phase == .finished {
                CardBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(uninstaller.failures == 0
                             ? "Everything removable while running is gone."
                             : "\(uninstaller.failures) \(uninstaller.failures == 1 ? "step" : "steps") failed. The log below says which.")
                            .font(Theme.body(13, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text("\(Uninstaller.size(uninstaller.freed)) freed. Quitting now removes the settings, the log, the panel's stored data and caches, and the app itself (\(uninstaller.moveToTrash ? "moved to the Trash" : "deleted permanently")).")
                            .font(Theme.body(12)).foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Log").font(Theme.heading(14)).foregroundStyle(Theme.ink)
                        Spacer()
                        Button("Copy") { uninstaller.copyLog() }
                            .font(Theme.body(11))
                            .buttonStyle(.borderless)
                            .foregroundStyle(Theme.terra)
                    }
                    console
                }
            }
        }
    }

    private var console: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(uninstaller.lines) { line in
                        HStack(alignment: .top, spacing: 8) {
                            Text(TimeText.time(line.at))
                                .font(Theme.mono(10)).foregroundStyle(Theme.muted)
                            Text(line.text)
                                .font(Theme.mono(10)).foregroundStyle(color(line.kind))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(line.id)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 300)
            .background(Theme.cream)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .onChange(of: uninstaller.lines.count) { _, _ in
                if let last = uninstaller.lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private func color(_ kind: Uninstaller.Line.Kind) -> Color {
        switch kind {
        case .step: return Theme.ink
        case .ok:   return Theme.olive
        case .skip: return Theme.muted
        case .fail: return Theme.err
        case .note: return Theme.terra
        }
    }

    // — footer ————————————————————————————————————————————————

    @ViewBuilder private var footer: some View {
        HStack(spacing: 8) {
            switch uninstaller.phase {
            case .review:
                Text("Nothing has been deleted yet.").font(Theme.body(11)).foregroundStyle(Theme.muted)
                Spacer()
                Button("Cancel") { dismiss() }
                Button(uninstaller.moveToTrash ? "Remove and Trash the app" : "Remove permanently") {
                    Task { await uninstaller.removeEverything() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.terra)
                .disabled(uninstaller.scanning || uninstaller.foundCount == 0)
            case .working:
                ProgressView().controlSize(.small)
                Text("Removing…").font(Theme.body(11)).foregroundStyle(Theme.muted)
                Spacer()
            case .finished:
                Text("Closing this window leaves the last \(uninstaller.onQuitItems.count) items in place.")
                    .font(Theme.body(11)).foregroundStyle(Theme.muted)
                Spacer()
                Button("Not now") { dismiss() }
                Button("Quit and finish") { uninstaller.finishAndQuit() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.terra)
            }
        }
        .padding(16)
    }
}
