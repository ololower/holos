import SwiftUI

/// Вибір вигляду під час диктування картинками, як «Вигляд» у Системних параметрах.
/// Мініатюри малює той самий код, що й справжній віджет, тож вони завжди йому відповідають
struct OverlayStylePicker: View {
    @Binding var showsText: Bool
    /// Вибрана модель встигає розпізнавати під час запису
    let textAvailable: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            option("Індикатор", text: false)
            option("Індикатор і текст", text: true)
                .disabled(!textAvailable)
                .opacity(textAvailable ? 1 : 0.45)
        }
        .padding(.vertical, 6)
    }

    private func option(_ title: String, text: Bool) -> some View {
        let selected = (showsText && textAvailable) == text
        return Button { showsText = text } label: {
            VStack(spacing: 6) {
                OverlayThumbnail(text: text)
                    .clipShape(.rect(cornerRadius: 10))
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 13)
                            .strokeBorder(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear), lineWidth: 3)
                    }
                Text(title)
                    .fontWeight(selected ? .semibold : .regular)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Низ екрана з віджетом посеред запису
private struct OverlayThumbnail: View {
    let text: Bool

    private static let time: TimeInterval = 10
    private static let scale = 0.42

    private static func model(text: Bool) -> OverlayModel {
        let model = OverlayModel()
        model.beginRecording(liveMode: text)
        model.set(.recording, at: 0)
        if text { model.setLiveText("Слова з’являються тут, поки ви говорите, і їх видно ще до вставки", final: true, at: 0) }
        model.push(rms: 0.12, at: time)
        return model
    }

    private static let indicator = model(text: false)
    private static let live = model(text: true)

    var body: some View {
        LinearGradient(colors: [Color(red: 0.36, green: 0.62, blue: 0.93), Color(red: 0.55, green: 0.5, blue: 0.86), Color(red: 0.93, green: 0.66, blue: 0.68)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(height: 92)
            .overlay(alignment: .bottom) {
                Group {
                    if text {
                        LiveTextCard(model: Self.live, time: Self.time)
                    } else {
                        OverlayPill(model: Self.indicator, time: Self.time)
                    }
                }
                .fixedSize()
                .scaleEffect(Self.scale, anchor: .bottom)
                .frame(width: 0, height: 0, alignment: .bottom)
                .padding(.bottom, 14)
            }
            .accessibilityHidden(true)
    }
}
