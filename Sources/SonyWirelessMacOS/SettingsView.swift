import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var showTitle = true

    private let ink = Color(red: 0.13, green: 0.14, blue: 0.17)
    private let subtleInk = Color(red: 0.38, green: 0.40, blue: 0.45)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showTitle {
                Text("Settings")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(ink)
            }

            sectionHeader("Downloads")

            setting(
                "Newest photos first",
                isOn: $model.newestFirst,
                detail: model.newestFirst
                    ? "Your latest shots arrive first, so you can start editing while older ones load."
                    : "Downloads from the start: oldest photos first."
            )

            setting(
                "Organize by date",
                isOn: $model.organizeByDate,
                detail: "Save into folders like Images/2026-12-16, by the date each photo was taken."
            )

            VStack(alignment: .leading, spacing: 6) {
                Text("Save to")
                    .font(.body)
                    .foregroundStyle(ink)
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .foregroundStyle(subtleInk)
                    Text(model.destinationPath)
                        .font(.callout)
                        .foregroundStyle(subtleInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Change…") { model.chooseDestinationFolder() }
                        .controlSize(.small)
                }
            }

            Divider()

            sectionHeader("General")

            setting(
                "Open at login",
                isOn: Binding(
                    get: { model.launchAtLoginEnabled },
                    set: { model.setLaunchAtLoginEnabled($0) }
                ),
                detail: "Keeps watching for the camera in the menu bar after you log in."
            )

            setting(
                "Advanced mode",
                isOn: $model.isAdvancedMode,
                detail: "Shows the camera address, receiver controls, logs and unpairing."
            )
        }
        .padding(20)
        .frame(width: showTitle ? 360 : 420, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.985, green: 0.987, blue: 0.992))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.black.opacity(0.05), lineWidth: 1)
        )
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(subtleInk)
    }

    private func setting(_ title: String, isOn: Binding<Bool>, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: isOn) {
                Text(title).foregroundStyle(ink)
            }
            .toggleStyle(.switch)

            Text(detail)
                .font(.callout)
                .foregroundStyle(subtleInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
