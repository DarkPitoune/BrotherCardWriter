import SwiftUI

struct WriteStatusView: View {
    @Bindable var state: AppState
    @State private var showLogs = false
    @State private var cubeAngle: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            detectionBanner

            HStack(spacing: 0) {
                selectedFileColumn
                Divider()
                cardPreviewColumn
                    .rotation3DEffect(.degrees(cubeAngle), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            }
            .frame(maxHeight: .infinity)

            Divider()

            controlPanel
        }
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: state.writeSuccess) { _, isSuccess in
            if isSuccess { spinCube() }
        }
    }

    private func spinCube() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 1.2)) {
            cubeAngle += 360
        }
    }

    // MARK: - Detection banner

    private var detectionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: state.isCardDetected ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(state.isCardDetected ? .green : .orange)
                .font(.system(size: 13, weight: .semibold))
            Text(state.isCardDetected ? "Lecteur de carte détecté" : "Lecteur de carte non détecté")
                .font(.callout)
                .foregroundStyle(state.isCardDetected ? .primary : .secondary)
            Spacer()
            if !state.isCardDetected {
                Text("Branchez le lecteur USB").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            (state.isCardDetected ? Color.green : Color.orange)
                .opacity(0.08)
        )
    }

    // MARK: - Control panel (write button, progress, status, log disclosure)

    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    state.startWrite()
                } label: {
                    Label(writeButtonLabel, systemImage: "arrow.down.to.line.compact")
                        .frame(minWidth: 180)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canWrite)
                .keyboardShortcut(.return, modifiers: [.command])

                Spacer()

                statusPill
            }

            if state.isWriting || !state.writePhase.isEmpty {
                progressBlock
            }

            if let err = state.writeError {
                statusBanner(text: err, color: .red, icon: "xmark.octagon.fill")
            } else if state.writeSuccess {
                statusBanner(
                    text: "Écriture vérifiée octet par octet — la carte est prête.",
                    color: .green,
                    icon: "checkmark.seal.fill"
                )
            }

            DisclosureGroup(isExpanded: $showLogs) {
                logView
            } label: {
                HStack {
                    Image(systemName: "text.alignleft").font(.caption)
                    Text("Détails techniques")
                        .font(.caption)
                    if !state.writeLog.isEmpty {
                        Text("(\(state.writeLog.count) ligne\(state.writeLog.count == 1 ? "" : "s"))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.secondary)
            }
            .disclosureGroupStyle(.automatic)
        }
        .padding(16)
    }

    private var writeButtonLabel: String {
        state.isWriting ? "Écriture en cours…" : "Écrire sur la carte"
    }

    @ViewBuilder
    private var statusPill: some View {
        if state.isWriting {
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text("En cours").font(.caption).foregroundStyle(.secondary)
            }
        } else if state.writeSuccess {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Vérifiée").font(.caption).foregroundStyle(.green)
            }
        } else if state.writeError != nil {
            HStack(spacing: 5) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                Text("Erreur").font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(state.writePhase.isEmpty ? "Initialisation…" : state.writePhase)
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(state.writeProgress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            ProgressView(value: state.writeProgress)
                .progressViewStyle(.linear)
        }
    }

    private func statusBanner(text: String, color: Color, icon: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption).foregroundStyle(.primary)
            Spacer()
        }
        .padding(10)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if state.writeLog.isEmpty {
                        Text("Aucun journal pour le moment.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(state.writeLog.enumerated()), id: \.offset) { idx, line in
                            Text(line)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.85))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(idx)
                        }
                    }
                }
                .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .frame(height: 150)
            .onChange(of: state.writeLog.count) { _, count in
                if count > 0 { withAnimation { proxy.scrollTo(count - 1, anchor: .bottom) } }
            }
        }
    }

    // MARK: - Preview columns

    @ViewBuilder
    private var cardPreviewColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Carte actuelle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if state.isReadingCard {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                Button {
                    state.readCard()
                } label: {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
                .buttonStyle(.plain)
                .disabled(state.isReadingCard || !state.isCardDetected)
                .help("Lire la carte")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            ZStack {
                if let err = state.cardReadError {
                    ZStack {
                        Color(nsColor: .controlBackgroundColor)
                        Text(err).font(.caption2).foregroundStyle(.red)
                            .multilineTextAlignment(.center).padding(8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    StitchPreviewView(
                        stitches: state.cardStitches,
                        emptyIcon: state.isCardDetected ? "square.and.arrow.up" : "cable.connector.slash",
                        emptyText: state.isCardDetected ? "Appuyez sur ↻ pour lire" : "Lecteur non connecté"
                    )
                }

                if state.isReadingCard {
                    ZStack {
                        Color.black.opacity(0.35)
                        VStack(spacing: 10) {
                            ProgressView().controlSize(.large).tint(.white)
                            Text("Lecture de la carte…")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.white)
                        }
                        .padding(20)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: state.isReadingCard)
        }
        .frame(maxWidth: .infinity)
    }

    private var selectedFileColumn: some View {
        VStack(spacing: 0) {
            Text("Fichier sélectionné")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

            ZStack {
                if let err = state.designError {
                    ZStack {
                        Color(nsColor: .controlBackgroundColor)
                        Text(err).font(.caption2).foregroundStyle(.red)
                            .multilineTextAlignment(.center).padding(8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if state.isConverting {
                    Color(nsColor: .controlBackgroundColor)
                } else {
                    StitchPreviewView(
                        stitches: state.selectedDesign?.stitches ?? [],
                        emptyIcon: "doc.badge.questionmark",
                        emptyText: "Sélectionnez un fichier"
                    )
                }

                if state.isConverting {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.large)
                        Text("Conversion Ink/Stitch…")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: state.isConverting)

            if let design = state.selectedDesign {
                designFooter(design)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func designFooter(_ design: PreparedDesign) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(design.sizeDescription) · \(design.cardUsage.formatted(.percent.precision(.fractionLength(0)))) de la carte")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if let issue = design.issue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var canWrite: Bool {
        guard state.isCardDetected, !state.isWriting else { return false }
        guard let design = state.selectedDesign else { return false }
        return design.issue == nil
    }
}
