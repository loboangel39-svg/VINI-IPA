import SwiftUI

@main
struct PatchManagerVisualCheckApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                PatchManagerVisualView()
            }
        }
    }
}

struct SimulatedPatch: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let bundleID: String
    let fileCount: Int
    let folderCount: Int
    let sizeLabel: String
}

struct PatchManagerVisualView: View {
    private let patches: [SimulatedPatch] = [
        .init(name: "Free Fire HUD", bundleID: "com.dts.freefireth", fileCount: 12, folderCount: 2, sizeLabel: "2.4 MB"),
        .init(name: "Sensibilidad Pro", bundleID: "com.dts.freefireth", fileCount: 4, folderCount: 1, sizeLabel: "860 KB"),
        .init(name: "UI Limpia", bundleID: "com.example.app", fileCount: 7, folderCount: 0, sizeLabel: "1.1 MB")
    ]

    @State private var selectedIDs: Set<UUID> = []
    @State private var appliedMessage: String?

    private var selectedCount: Int { selectedIDs.count }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: patches.isEmpty ? "shippingbox" : "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(patches.isEmpty ? Color.secondary : Color.green)
                        .frame(width: 20, height: 20)
                    Text(patches.isEmpty ? "No hay recursos disponibles." : "Recursos disponibles.")
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 8)
                    if !patches.isEmpty {
                        Text("\(patches.count) disponible(s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                ForEach(patches) { item in
                    PatchRow(item: item, isSelected: selectedIDs.contains(item.id))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if selectedIDs.contains(item.id) {
                                selectedIDs.remove(item.id)
                            } else {
                                selectedIDs.insert(item.id)
                            }
                        }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Parches")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            applyBar
        }
        .alert("Aplicado", isPresented: Binding(
            get: { appliedMessage != nil },
            set: { if !$0 { appliedMessage = nil } }
        )) {
            Button("OK", role: .cancel) { appliedMessage = nil }
        } message: {
            Text(appliedMessage ?? "")
        }
    }

    private var applyBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedCount == 1 ? "1 seleccionado" : "\(selectedCount) seleccionados")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(selectedCount > 0 ? .primary : .secondary)
                    Text("Selecciona uno o varios parches para aplicar.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button {
                    appliedMessage = "Selección aplicada (simulada): \(selectedCount) parche(s)."
                } label: {
                    Text(selectedCount > 0 ? "Aplicar (\(selectedCount))" : "Aplicar")
                        .font(.headline)
                        .frame(minWidth: 140)
                }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .disabled(selectedCount == 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(.bar)
        }
    }
}

struct PatchRow: View {
    let item: SimulatedPatch
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(item.bundleID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Label("\(item.fileCount)", systemImage: "doc")
                    Label("\(item.folderCount)", systemImage: "folder")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
            Text(item.sizeLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .listRowBackground(
            ZStack {
                Color(.secondarySystemGroupedBackground)
                if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.green.opacity(0.14))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.green.opacity(0.45), lineWidth: 1)
                }
            }
        )
        .animation(.easeInOut(duration: 0.15), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
