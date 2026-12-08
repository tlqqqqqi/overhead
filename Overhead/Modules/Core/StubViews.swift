import SwiftUI

/// Stand-in content for a module that is not built yet. A real module replaces its stub and
/// stops using these.
extension ModuleSection {
    static func stub(_ id: SectionID, title: String, symbol: String, size: CGSize = ShellLook.openSize) -> ModuleSection {
        ModuleSection(id: id, title: title, symbol: symbol, size: size) {
            AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    Label(title, systemImage: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Placeholder - the \(title.lowercased()) module fills this.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            )
        }
    }
}

extension ModuleWidget {
    static func stub(_ id: String, title: String, symbol: String, width: CGFloat) -> ModuleWidget {
        ModuleWidget(id: id, title: title, width: width) {
            AnyView(
                VStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            )
        }
    }
}
