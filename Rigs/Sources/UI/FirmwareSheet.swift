import RigKit
import SwiftUI

/// The newest firmware for the rig, what it changes in Dr. Dabber's own
/// words, and how to get it.
struct FirmwareSheet: View {
    /// What the rig itself says it runs. Nil if it doesn't say.
    let rigVersion: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        let r = model.firmware.record
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(r.update == nil ? "Rig firmware" : "New rig firmware").font(.rig(26, .light)).tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Text("Done").font(.rig(16, .medium)).foregroundStyle(Theme.accent)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    versions(r)
                    if r.update != nil { howTo }
                    notes(r)
                    actions(r)
                }
                .padding(.top, 12).padding(.bottom, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 24).padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Theme.ink)
        .font(.rig(16))
        .background(Theme.sheet)
        .keepsStopInReach()
        .presentationDetents([.large])
        .presentationCornerRadius(0)
        .presentationBackground(Theme.sheet)
    }

    private func versions(_ r: FirmwareUpdate.Record) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(r.latest ?? "Not checked yet").font(.geist(34, .light)).tracking(-0.6)
            Text(rigVersion.map { "Your rig has \($0)." } ?? "Your rig doesn't say which version it has. The Dr. Dabber app may show it.")
                .font(.rig(15)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let at = r.checkedAt {
                Text("Checked \(at.formatted(date: .abbreviated, time: .shortened))").font(.rig(13)).foregroundStyle(Theme.ink3)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var howTo: some View {
        Text("To install it, close Rigs and open the Dr. Dabber app. Charge the rig first and keep the phone next to it until it's done.")
            .font(.rig(15)).fixedSize(horizontal: false, vertical: true)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
            .overlay(Rectangle().strokeBorder(Theme.line, lineWidth: 1))
            .padding(.top, 18)
    }

    @ViewBuilder private func notes(_ r: FirmwareUpdate.Record) -> some View {
        let shown = r.relevantNotes
        if let latest = r.latest, !r.latestHasNotes {
            Text("Dr. Dabber hasn't published what's in \(latest)." + (shown.isEmpty ? "" : " These are the newest notes, for \(shown[0].version)."))
                .font(.rig(15)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18)
        }
        ForEach(shown) { n in
            VStack(alignment: .leading, spacing: 8) {
                Text(["What's in \(n.version)", n.date].compactMap { $0 }.joined(separator: " · "))
                    .font(.rig(13, .medium)).foregroundStyle(Theme.ink3)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(n.lines.enumerated()), id: \.offset) { _, line in
                    switch line {
                    case let .heading(t): Text(t).font(.rig(17, .medium)).padding(.top, 8)
                    case let .text(t): Text(t).font(.rig(15)).foregroundStyle(Theme.ink2)
                    case let .bullet(t):
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Rectangle().fill(Theme.accent).frame(width: 5, height: 5).offset(y: -3).accessibilityHidden(true)
                            Text(t).font(.rig(15)).foregroundStyle(Theme.ink2)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 24)
        }
    }

    private func actions(_ r: FirmwareUpdate.Record) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let p = model.firmware.problem { Notice(tone: .error, text: p) }
            if r.update != nil, rigVersion == nil {
                SmallButton(title: "I've installed it") { model.firmware.markInstalled() }
            }
            SmallButton(title: model.firmware.isChecking ? "Checking…" : "Check now") { Task { await model.firmware.check() } }
                .disabled(model.firmware.isChecking)
            SmallButton(title: "All patch notes") { openURL(FirmwareUpdate.notesURL) }
        }
        .padding(.top, 28)
    }
}
