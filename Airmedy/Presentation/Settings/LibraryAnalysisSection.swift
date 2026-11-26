import SwiftUI

struct LibraryAnalysisSection: View {
    let analysis: AnalysisSettingsModel
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale

    var body: some View {
        SettingsSection("analysis.title", symbol: "gauge") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("analysis.enable").fontWeight(.semibold)
                        Text("analysis.enable_desc")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Toggle("analysis.enable", isOn: Binding(
                        get: { analysis.settings.enabled }, set: { analysis.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .allowsHitTesting(!analysis.busy)
                    .focusable(!analysis.busy)
                    .accessibilityRespondsToUserInteraction(!analysis.busy)
                    .accessibilityIdentifier("analysis.enabled")
                }
                .padding(20)

                if analysis.settings.enabled || analysis.maxWorkers > 1 {
                    palette.text.opacity(0.045).frame(height: 1)
                }

                if analysis.settings.enabled {
                    let done = analysis.progress.libraryDone
                    let total = analysis.progress.libraryTotal
                    let percent = total > 0 ? done * 100 / total : 0
                    let formattedPercent = Double(percent).formatted(
                        .percent.scale(1).precision(.fractionLength(0)).locale(locale)
                    )
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("analysis.progress").fontWeight(.semibold)
                            if analysis.progress.state == .analyzing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        Text(String(
                            localized: "analysis.analyzed",
                            defaultValue: "Analyzed \(done)/\(total) tracks (\(formattedPercent))",
                            locale: locale
                        ))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                        .monospacedDigit()
                    }
                    .padding(20)
                }

                if analysis.settings.enabled && analysis.progress.failed > 0 {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("analysis.failed")
                            Text(analysis.progress.failed.formatted()).monospacedDigit()
                        }
                        ForEach(analysis.failures) { failure in
                            VStack(alignment: .leading) {
                                Text(failure.title)
                                Text(failure.path).font(.caption).foregroundStyle(palette.muted)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Button("analysis.retry") { analysis.retry() }
                            .disabled(analysis.busy)
                            .accessibilityIdentifier("analysis.retry")
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }

                if analysis.maxWorkers > 1 {
                    if analysis.settings.enabled {
                        palette.text.opacity(0.045).frame(height: 1)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("analysis.workers").fontWeight(.semibold)
                            Spacer(minLength: 0)
                            Text(String.localizedStringWithFormat(
                                String(localized: "analysis.worker_count_value", locale: locale), Int(analysis.workerChoice)
                            ))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                        }
                        Text("analysis.worker_count_desc")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                        HStack(spacing: 12) {
                            Text("1")
                            Slider(value: Bindable(analysis).workerChoice, in: 1...Double(analysis.maxWorkers), step: 1,
                                   onEditingChanged: { editing in if !editing { analysis.saveWorkerChoice() } }) {
                                Text("analysis.workers")
                            }
                                .labelsHidden()
                                .disabled(analysis.busy)
                                .focusable(!analysis.busy)
                                .accessibilityLabel(Text("analysis.workers"))
                                .accessibilityIdentifier("analysis.workers")
                            Text(analysis.maxWorkers.formatted())
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                        .monospacedDigit()
                    }
                    .disabled(!analysis.settings.enabled)
                    .allowsHitTesting(!analysis.busy)
                    .accessibilityRespondsToUserInteraction(!analysis.busy && analysis.settings.enabled)
                    .padding(20)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(palette.text.opacity(0.04)) }
        }
    }
}
