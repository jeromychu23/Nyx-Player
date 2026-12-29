import SwiftUI

typealias SettingsHandler = (SettingsAction) -> Void

struct SettingFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain)
            .padding(.horizontal, 9).frame(height: 21)
            .background(Color(rgb: 0x343737), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.13), lineWidth: 0.7))
    }
}

struct SettingPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let label: (Value) -> String
    @Environment(\.controlActiveState) private var active

    init(_ title: String, _ selection: Binding<Value>, _ choices: [Value], label: @escaping (Value) -> String) {
        self.title = title
        self._selection = selection
        self.choices = choices
        self.label = label
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(choices, id: \.self) { value in Text(label(value)).tag(value) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(label(selection)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(active == .inactive ? Color.clear : Color(rgb: 0x166ae2),
                                in: RoundedRectangle(cornerRadius: 4))
            }
            .foregroundStyle(Color(rgb: 0xe0e1e1))
            .padding(.leading, 8).padding(.trailing, 2).frame(height: 20)
            .background(Color(rgb: 0x5d6161), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.10), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.17), radius: 1, y: 1)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(title).accessibilityValue(label(selection))
    }
}

struct SettingRow<Content: View>: View {
    let title: String
    let feature: SettingsFeature
    let imageKind: SystemImageKind
    @ViewBuilder let content: () -> Content

    init(_ title: String, _ feature: SettingsFeature, imageKind: SystemImageKind = .playStore,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.feature = feature
        self.imageKind = imageKind
        self.content = content
    }

    var body: some View {
        let support = feature.support(for: imageKind)
        HStack(alignment: .top, spacing: 8) {
            Text(title + "：").font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white).frame(width: 132, height: 22, alignment: .trailing)
            content()
                .frame(width: 298, alignment: .leading)
                .frame(minHeight: 22, alignment: .leading)
            if support == .reboot {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(height: 22).help("儲存後，關機再啟動即可套用")
                    .accessibilityLabel("下次開機套用")
            }
        }
        .frame(width: 500, alignment: .leading)
        .font(.system(size: 13))
        .accessibilityElement(children: .contain)
        .accessibilityHint(support.rawValue)
    }
}

struct SettingBox<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(.horizontal, 14)
            .frame(width: 298, height: height, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.10)))
    }
}

struct SettingNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Color(rgb: 0xa0a2a2))
            .lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
    }
}

struct RadioChoice<Value: Hashable>: View {
    let label: String
    let value: Value
    @Binding var selection: Value
    var symbol: String?
    var detail: String?
    @Environment(\.isEnabled) private var enabled

    init(_ label: String, _ value: Value, selection: Binding<Value>, symbol: String? = nil, detail: String? = nil) {
        self.label = label
        self.value = value
        self._selection = selection
        self.symbol = symbol
        self.detail = detail
    }

    var body: some View {
        Button { selection = value } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(selection == value ? Color(rgb: 0x117de4) : Color(rgb: 0x595b5b))
                    .overlay(Circle().strokeBorder(.white.opacity(0.10), lineWidth: 0.6))
                    .overlay { if selection == value { Circle().fill(.white).frame(width: 6, height: 6) } }
                    .frame(width: 14, height: 14)
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Color.secondaryLabel)
                }
                Text(label)
                if let detail { Text(detail).foregroundStyle(Color.secondaryLabel) }
            }
            .font(.system(size: 13, weight: .medium)).fixedSize()
            .frame(minHeight: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.6)
        .accessibilityLabel([label, detail].compactMap { $0 }.joined(separator: " "))
        .accessibilityValue(selection == value ? "已選取" : "未選取")
        .accessibilityAddTraits(selection == value ? .isSelected : [])
    }
}

struct SettingToggle: View {
    let title: String
    let feature: SettingsFeature
    @Binding var value: Bool
    var label: String = "開啟"
    var note: String?
    var imageKind: SystemImageKind = .playStore

    var body: some View {
        let support = feature.support(for: imageKind)
        SettingRow(title, feature, imageKind: imageKind) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(label, isOn: $value).toggleStyle(.checkbox).frame(height: 22)
                    .disabled(support == .locked).accessibilityLabel(title)
                if let note { SettingNote(note) }
            }
        }
    }
}
