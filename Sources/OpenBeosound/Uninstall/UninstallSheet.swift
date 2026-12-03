import Foundation
import SwiftUI

/// The removal sheet: what will go, how big it is, then a live log of it going.
struct UninstallSheet: View {
    @ObservedObject var uninstaller: Uninstaller
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            if uninstaller.scanning { return "Looking for the data OpenBeosound keeps on this Mac…" }
            return "\(uninstaller.foundCount) of \(uninstaller.goingItems.count) locations present · \(Uninstaller.size(uninstaller.totalBytes)) in total"
        case .working:  return "Removing…"
        case .finished: return "Freed \(Uninstaller.size(uninstaller.freed)) · \(uninstaller.onQuitText) when the app quits"
        }
    }

    // — review ————————————————————————————————————————————————

    private var reviewBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text(uninstaller.appStays
                         ? "This removes the data OpenBeosound keeps on this Mac, but not the app itself. Nothing outside the list below is touched. Your speakers are never contacted and keep their own settings."
                         : "This removes the app and the data it keeps on this Mac. Nothing outside the list below is touched. Your speakers are never contacted and keep their own settings.")
                        .font(Theme.body(12)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if uninstaller.bundleBlocked {
                        Text("The app or the folder holding it is not writable, so the app itself stays where it is. Drag it to the Trash afterwards.")
                            .font(Theme.body(11)).foregroundStyle(Theme.pendingFg)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if uninstaller.bundleGone {
                        Text("The app is no longer where it was opened from, so the removal does not touch it. If it is not in the Trash yet, drag it there afterwards.")
                            .font(Theme.body(11)).foregroundStyle(Theme.pendingFg)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if uninstaller.appStays && uninstaller.translocated {
                        Text("macOS is running OpenBeosound from a temporary location, so the app itself stays where you opened it from. Drag it to the Trash afterwards.")
                            .font(Theme.body(11)).foregroundStyle(Theme.pendingFg)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            itemGroup("Removed straight away", uninstaller.liveItems)
            itemGroup("Removed the moment the app quits", uninstaller.onQuitItems)
            if !uninstaller.stayingItems.isEmpty {
                itemGroup("Stays where it is", uninstaller.stayingItems)
            }

            CardBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text(uninstaller.appStays
                         ? "The app cannot delete files it is still using, such as its settings and its log. A small shell helper waits for the app to quit and removes them. This is all of it:"
                         : "The app cannot delete files it is still using, such as itself, its settings and its log. A small shell helper waits for the app to quit and removes them. This is all of it:")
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
                    if !uninstaller.appStays {
                        Picker("What happens to the app", selection: $uninstaller.moveToTrash) {
                            Text("Move the app to the Trash").tag(true)
                            Text("Delete it permanently").tag(false)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                    }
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

    /// The right-hand column of a row: a size for a file, and for the login item whether it is registered.
    private func status(of item: RemovalItem) -> String {
        if item.path == nil { return item.exists ? "registered" : "not registered" }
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
                        Text(uninstaller.bundleGone
                             ? "\(Uninstaller.size(uninstaller.freed)) freed. Quitting now removes the settings, the log, the panel data, the caches, the cookies and the saved window state. The app itself is not touched: if it is not in the Trash yet, drag it there."
                             : uninstaller.appStays
                             ? "\(Uninstaller.size(uninstaller.freed)) freed. Quitting now removes the settings, the log, the panel data, the caches, the cookies and the saved window state. The app itself stays: drag it to the Trash by hand."
                             : "\(Uninstaller.size(uninstaller.freed)) freed. Quitting now removes the settings, the log, the panel data, the caches, the cookies, the saved window state and the app itself (\(uninstaller.moveToTrash ? "moved to the Trash" : "deleted permanently")).")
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
                            .foregroundStyle(Theme.terraText)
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
                guard let last = uninstaller.lines.last else { return }
                // With Reduce motion on, the log jumps to the new line instead of scrolling to it.
                if reduceMotion {
                    proxy.scrollTo(last.id, anchor: .bottom)
                } else {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private func color(_ kind: Uninstaller.Line.Kind) -> Color {
        switch kind {
        case .step: return Theme.ink
        case .ok:   return Theme.oliveText
        case .skip: return Theme.muted
        case .fail: return Theme.err
        case .note: return Theme.terraText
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
                Button(uninstaller.appStays ? "Remove everything else"
                       : uninstaller.moveToTrash ? "Remove and Trash the app" : "Remove permanently") {
                    Task { await uninstaller.removeEverything() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.prominentTint)
                .disabled(uninstaller.scanning || uninstaller.foundCount == 0)
            case .working:
                ProgressView().controlSize(.small)
                Text("Removing…").font(Theme.body(11)).foregroundStyle(Theme.muted)
                Spacer()
            case .finished:
                Text(uninstaller.onQuitCount == 1 ? "Closing this window leaves the last item in place."
                     : "Closing this window leaves the last \(uninstaller.onQuitCount) items in place.")
                    .font(Theme.body(11)).foregroundStyle(Theme.muted)
                Spacer()
                Button("Not now") { dismiss() }
                Button("Quit and finish") { uninstaller.finishAndQuit() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.prominentTint)
            }
        }
        .padding(16)
    }
}
