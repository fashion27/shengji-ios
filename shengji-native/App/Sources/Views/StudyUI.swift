import SJCore
import SwiftUI
import UIKit

@MainActor
enum StudyVoice {
    static func say(_ text: String) {
        guard UIAccessibility.isVoiceOverRunning, !text.isEmpty,
              UIApplication.shared.applicationState == .active else { return }
        let value = NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true])
        UIAccessibility.post(notification: .announcement, argument: value)
    }
}

/// 手机工作台与课堂共用的视图令牌。正文使用系统动态字体。
enum StudyUI {
    static let bg = Color.black
    static let group = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
    static let raised = Color(red: 44 / 255, green: 44 / 255, blue: 46 / 255)
    static let line = Color.white.opacity(0.08)
    static let text = Color(red: 245 / 255, green: 245 / 255, blue: 247 / 255)
    static let text2 = Color(red: 142 / 255, green: 142 / 255, blue: 147 / 255)
    static let accent = Color(red: 143 / 255, green: 211 / 255, blue: 1)
    static let rec = Color(red: 1, green: 69 / 255, blue: 58 / 255)
    static let amber = Color(red: 1, green: 179 / 255, blue: 64 / 255)

    static let title = Font.largeTitle.bold()
    static let headline = Font.title2.weight(.semibold)
    static let body = Font.body
    static let secondary = Font.subheadline
    static let small = Font.footnote
    static let panel = RoundedRectangle(cornerRadius: 16, style: .continuous)
    static let button = RoundedRectangle(cornerRadius: 14, style: .continuous)

    static func clock(_ seconds: Int) -> String {
        let n = max(0, seconds)
        return n >= 3600
            ? String(format: "%d:%02d:%02d", n / 3600, (n / 60) % 60, n % 60)
            : String(format: "%02d:%02d", n / 60, n % 60)
    }

    static func duration(_ session: ClassSession) -> String {
        clock(sessionElapsedSeconds(session, now: session.startedAt))
    }

    static func date(_ session: ClassSession) -> String {
        session.startedAt.formatted(.dateTime.month().day().hour().minute())
    }

    static func name(_ session: ClassSession) -> String {
        session.title.isEmpty ? "未命名课程" : session.title
    }
}

extension Color {
    static let sjAccent = StudyUI.accent
}

extension View {
    func studyList() -> some View {
        self.listStyle(.insetGrouped)
            .listSectionSpacing(24)
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(StudyUI.bg)
            .environment(\.defaultMinListRowHeight, 44)
            .font(StudyUI.body)
    }

    func studyPanel() -> some View {
        self.presentationDetents([.medium, .large])
            .presentationCornerRadius(24)
            .presentationDragIndicator(.visible)
            .presentationBackground(StudyUI.raised)
            .preferredColorScheme(.dark)
            .tint(StudyUI.accent)
    }

    func studyIcon() -> some View {
        font(.system(size: 20, weight: .regular))
            .foregroundStyle(StudyUI.accent)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct StudyPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(StudyUI.bg)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(StudyUI.accent, in: StudyUI.button)
            .contentShape(StudyUI.button)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.46)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: configuration.isPressed)
    }
}

struct StudyStatusPill: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(StudyUI.secondary.weight(.medium))
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .foregroundStyle(StudyUI.accent)
            .background(StudyUI.raised, in: Capsule())
            .contentShape(Capsule())
    }
}

struct StudyEmpty: View {
    let text: String
    var body: some View {
        Text(text)
            .font(StudyUI.secondary)
            .foregroundStyle(StudyUI.text2)
            .frame(maxWidth: .infinity, minHeight: 44)
    }
}

struct StudySettingsButton: View {
    @ObservedObject var controller: ClassController
    var body: some View {
        Button { controller.modal = .settings } label: {
            Image(systemName: "gearshape").studyIcon()
        }
        .accessibilityLabel("设置")
    }
}

struct UploadConfirmation: View {
    let mode: StudyMode
    let quantity: String
    var automatic = false
    let submit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(automatic ? "设置自动上传" : "上传本节到云端")
                    .font(.title2.weight(.semibold))
                Text(quantity)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                Label(mode.detail, systemImage: "icloud.and.arrow.up")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                if automatic {
                    Text("开启后，每节课下课时都会自动上传。可在设置里改回「仅存本机」关闭。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if mode.paid {
                    Label(automatic ? "每节课都会按用量计费" : "本次按用量计费", systemImage: "exclamationmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.bordered)
                .tint(.primary)

                Button {
                    dismiss()
                    submit()
                } label: {
                    Text(automatic ? (mode.paid ? "开启自动上传（收费）" : "开启自动上传") : "确认上传")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
