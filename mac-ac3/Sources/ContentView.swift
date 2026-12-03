import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: Model
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DropZone(targeted: targeted, bitrate: model.bitrate)
                .contentShape(Rectangle())
                .onTapGesture { model.pickFiles() }
                .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
                    model.handleDrop(providers)
                }

            HStack(spacing: 8) {
                Text("Битрейт AC3:")
                Picker("", selection: $model.bitrate) {
                    ForEach(AudioConverter.bitrates, id: \.self) { kbps in
                        Text("\(kbps) кбит/с").tag(kbps)
                    }
                }
                .labelsHidden()
                .pickerStyle(MenuPickerStyle())
                .frame(width: 140)
                .disabled(model.busy)
                Spacer(minLength: 0)
            }

            Text(model.status)
                .foregroundColor(statusColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            ProgressView(value: model.progress)
                .progressViewStyle(LinearProgressViewStyle())

            List(model.log) { entry in
                HStack(spacing: 8) {
                    Circle()
                        .fill(entry.ok ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                    Text(entry.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundColor(entry.ok ? .primary : .red)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.reveal(entry) }
                .help(entry.ok ? "Двойной клик — показать в Finder" : entry.text)
            }
            .frame(height: 130)
        }
        .padding(16)
        .frame(minWidth: 420, minHeight: 430)
    }

    private var statusColor: Color {
        switch model.statusKind {
        case .idle: return .secondary
        case .working: return .primary
        case .ok: return .green
        case .failed: return .red
        }
    }
}

struct DropZone: View {
    let targeted: Bool
    let bitrate: Int
    private let bars: [CGFloat] = [0.35, 0.7, 1, 0.55, 0.85, 0.45, 0.25]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(targeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.5),
                              style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            VStack(spacing: 6) {
                HStack(alignment: .center, spacing: 5) {
                    ForEach(bars.indices, id: \.self) { i in
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: max(6, 44 * bars[i]))
                    }
                }
                .frame(height: 44)
                .padding(.bottom, 12)

                Text(targeted ? "Отпустите файл" : "Перетащите WAV сюда")
                    .font(.system(size: 20, weight: .semibold))
                Text("или нажмите, чтобы выбрать")
                    .foregroundColor(.secondary)
                Text("AC3 (Dolby Digital)  ·  \(bitrate) кбит/с  ·  без контейнера")
                    .font(.caption)
                    .foregroundColor(.accentColor)
                    .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
