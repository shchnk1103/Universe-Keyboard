//
//  AppSwitch.swift
//  Universe Keyboard
//
//  Shared main-App switch chrome. Hosts system UISwitch; does not draw a
//  custom track or thumb. Dark-on uses a black thumb so it stays visible on
//  the white on-track created by `.tint(.primary)`.
//

import KeyboardCore
import SwiftUI
import UIKit

/// Contrast pair for every main-App switch (`PD-APP-SWITCH-CONTRAST-001`).
enum AppSwitchChrome: Sendable {
    /// 开关轨道：原生为 label（浅色黑 / 深色白）；节日开启时浅松针绿 / 深星芒金。
    @MainActor static func onTintColor(isDark: Bool) -> UIColor {
        guard AppSeasonalState.shared.isActive else { return .label }
        let rgb = isDark ? SeasonalTheme.starGold : SeasonalTheme.pine
        return UIColor(red: rgb.redUnit, green: rgb.greenUnit, blue: rgb.blueUnit, alpha: 1)
    }

    /// Thumb stays white except dark-on, where it is black against the white track.
    nonisolated static func thumbTintColor(isOn: Bool, isDark: Bool) -> UIColor {
        if isDark && isOn {
            return .black
        }
        return .white
    }
}

/// System `UISwitch` with the locked on-tint / thumb-tint pair.
struct AppSwitch: UIViewRepresentable {
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator {
        Coordinator(isOn: $isOn)
    }

    func makeUIView(context: Context) -> UISwitch {
        let control = UISwitch()
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.addTarget(
            context.coordinator,
            action: #selector(Coordinator.valueChanged(_:)),
            for: .valueChanged
        )
        return control
    }

    func updateUIView(_ uiView: UISwitch, context: Context) {
        context.coordinator.isOn = $isOn
        if uiView.isOn != isOn {
            uiView.setOn(isOn, animated: false)
        }
        uiView.isEnabled = isEnabled
        applyChrome(uiView, isDark: context.environment.colorScheme == .dark)
    }

    private func applyChrome(_ uiView: UISwitch, isDark: Bool) {
        uiView.onTintColor = AppSwitchChrome.onTintColor(isDark: isDark)
        uiView.thumbTintColor = AppSwitchChrome.thumbTintColor(
            isOn: uiView.isOn,
            isDark: isDark
        )
    }

    final class Coordinator: NSObject {
        var isOn: Binding<Bool>

        init(isOn: Binding<Bool>) {
            self.isOn = isOn
        }

        @objc func valueChanged(_ sender: UISwitch) {
            isOn.wrappedValue = sender.isOn
            sender.onTintColor = AppSwitchChrome.onTintColor(
                isDark: sender.traitCollection.userInterfaceStyle == .dark)
            sender.thumbTintColor = AppSwitchChrome.thumbTintColor(
                isOn: sender.isOn,
                isDark: sender.traitCollection.userInterfaceStyle == .dark
            )
        }
    }
}

/// Form-safe style: layout only. Chrome is `UISwitch`, not a drawn Capsule.
struct AppSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 8)
            AppSwitch(isOn: configuration.$isOn)
        }
    }
}

extension ToggleStyle where Self == AppSwitchToggleStyle {
    static var appSwitch: AppSwitchToggleStyle {
        AppSwitchToggleStyle()
    }
}
