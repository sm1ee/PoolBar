import AppKit
import Carbon
import Combine
import Foundation
import SwiftUI
import UserNotifications

// MARK: - Visual Style (matching CLIProxyAPI-Statusbar & codex-lb-statusbar)

private enum VisualStyle {
    static let menuWidth: CGFloat = 388
    static let horizontalInset: CGFloat = 12
    static let contentWidth: CGFloat = menuWidth - horizontalInset * 2
    static let cardPadding: CGFloat = 12
    static let cardRadius: CGFloat = 10
    static let accountCardHeight: CGFloat = 138
    static let usageCardHeight: CGFloat = 132
    static let compactCardHeight: CGFloat = 58
    static let compactExtraRowHeight: CGFloat = 26
    static let compactCardGap: CGFloat = 6
    static let compactCardRadius: CGFloat = 8
    /// The account list scrolls past four comfortable cards; compact cards fill the same height.
    static let accountListBudget: CGFloat = accountCardHeight * 4 + 8 * 3
    static let usagePanelHeight: CGFloat = 156
    static let compactUsagePanelHeight: CGFloat = 26

    static let green = NSColor(srgbRed: 0.16, green: 0.78, blue: 0.36, alpha: 1)
    static let amber = NSColor(srgbRed: 0.98, green: 0.62, blue: 0.12, alpha: 1)
    static let red = NSColor(srgbRed: 0.94, green: 0.30, blue: 0.28, alpha: 1)
    static let blue = NSColor(srgbRed: 0.14, green: 0.56, blue: 1.0, alpha: 1)

    static let textPrimary = NSColor.labelColor
    static let textSecondary = NSColor.secondaryLabelColor
    static let textMuted = NSColor.tertiaryLabelColor

    static var cardBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: 0.06)
                : NSColor(white: 0, alpha: 0.04)
        }
    }

    static var border: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: 0.12)
                : NSColor(white: 0, alpha: 0.10)
        }
    }

    static var trackBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: 0.12)
                : NSColor(white: 0, alpha: 0.10)
        }
    }

    static var labelWash: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: 0.10)
                : NSColor(white: 0, alpha: 0.07)
        }
    }
}

private extension NSColor {
    var resolvedCG: CGColor {
        var out = cgColor
        NSAppearance.currentDrawing().performAsCurrentDrawingAppearance {
            out = self.cgColor
        }
        return out
    }
}

private extension NSView {
    static func spacer() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }
}

private func quotaColor(_ remaining: Double) -> NSColor {
    if remaining >= 70 { return VisualStyle.green }
    if remaining >= 30 { return VisualStyle.amber }
    return VisualStyle.red
}

private func menuBarInk() -> NSColor {
    NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
}

private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = VisualStyle.textPrimary) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.translatesAutoresizingMaskIntoConstraints = false
    return field
}

private func compactNumber(_ value: Int) -> String {
    let d = Double(value)
    if d >= 1_000_000_000 { return String(format: "%.1fB", d / 1_000_000_000) }
    if d >= 1_000_000 { return String(format: "%.1fM", d / 1_000_000) }
    if d >= 10_000 { return String(format: "%.1fK", d / 1_000) }
    return value.formatted()
}

private let usdCurrencyFormatter2: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = "USD"
    f.maximumFractionDigits = 2
    return f
}()

private let usdCurrencyFormatter4: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.currencyCode = "USD"
    f.maximumFractionDigits = 4
    return f
}()

private func currencyText(_ value: Double) -> String {
    let f = abs(value) >= 1 ? usdCurrencyFormatter2 : usdCurrencyFormatter4
    return f.string(from: NSNumber(value: value)) ?? String(format: "$%.2f", value)
}

// MARK: - Official Provider SVG Icons

private func providerTint(_ kind: ProviderKind) -> NSColor {
    switch kind {
    case .claude: return NSColor(srgbRed: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0, alpha: 1)
    case .gemini: return NSColor(srgbRed: 0x31 / 255.0, green: 0x86 / 255.0, blue: 0xFF / 255.0, alpha: 1)
    case .qwen: return NSColor(srgbRed: 0x61 / 255.0, green: 0x5C / 255.0, blue: 0xED / 255.0, alpha: 1)
    case .kimi: return NSColor(srgbRed: 0x17 / 255.0, green: 0x83 / 255.0, blue: 0xFF / 255.0, alpha: 1)
    case .devin: return NSColor(srgbRed: 0x19 / 255.0, green: 0xC6 / 255.0, blue: 0xB8 / 255.0, alpha: 1)
    case .zcode: return NSColor(srgbRed: 0x3B / 255.0, green: 0x6C / 255.0, blue: 0xFF / 255.0, alpha: 1)
    case .openrouter: return NSColor(srgbRed: 0x64 / 255.0, green: 0x66 / 255.0, blue: 0xF1 / 255.0, alpha: 1)
    case .deepseek: return NSColor(srgbRed: 0x4D / 255.0, green: 0x6B / 255.0, blue: 0xFE / 255.0, alpha: 1)
    case .codex, .copilot, .grok, .antigravity, .opencode, .other: return NSColor.labelColor
    }
}

private func providerHasBrandColor(_ kind: ProviderKind) -> Bool {
    switch kind {
    case .claude, .gemini, .qwen, .kimi, .devin, .zcode, .openrouter, .deepseek: return true
    case .codex, .copilot, .grok, .antigravity, .opencode, .other: return false
    }
}

private func menuBarProviderColor(_ kind: ProviderKind, mode: MeterColors) -> NSColor {
    guard mode == .full, providerHasBrandColor(kind) else { return menuBarInk() }
    return providerTint(kind)
}

private enum OfficialProviderSVG {
    static func paths(for kind: ProviderKind) -> [String]? {
        switch kind {
        case .claude:
            return ["M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 01-.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z"]
        case .codex:
            return ["M9.205 8.658v-2.26c0-.19.072-.333.238-.428l4.543-2.616c.619-.357 1.356-.523 2.117-.523 2.854 0 4.662 2.212 4.662 4.566 0 .167 0 .357-.024.547l-4.71-2.759a.797.797 0 00-.856 0l-5.97 3.473zm10.609 8.8V12.06c0-.333-.143-.57-.429-.737l-5.97-3.473 1.95-1.118a.433.433 0 01.476 0l4.543 2.617c1.309.76 2.189 2.378 2.189 3.948 0 1.808-1.07 3.473-2.76 4.163zM7.802 12.703l-1.95-1.142c-.167-.095-.239-.238-.239-.428V5.899c0-2.545 1.95-4.472 4.591-4.472 1 0 1.927.333 2.712.928L8.23 5.067c-.285.166-.428.404-.428.737v6.898zM12 15.128l-2.795-1.57v-3.33L12 8.658l2.795 1.57v3.33L12 15.128zm1.796 7.23c-1 0-1.927-.332-2.712-.927l4.686-2.712c.285-.166.428-.404.428-.737v-6.898l1.974 1.142c.167.095.238.238.238.428v5.233c0 2.545-1.974 4.472-4.614 4.472zm-5.637-5.303l-4.544-2.617c-1.308-.761-2.188-2.378-2.188-3.948A4.482 4.482 0 014.21 6.327v5.423c0 .333.143.571.428.738l5.947 3.449-1.95 1.118a.432.432 0 01-.476 0zm-.262 3.9c-2.688 0-4.662-2.021-4.662-4.519 0-.19.024-.38.047-.57l4.686 2.71c.286.167.571.167.856 0l5.97-3.448v2.26c0 .19-.07.333-.237.428l-4.543 2.616c-.619.357-1.356.523-2.117.523zm5.899 2.83a5.947 5.947 0 005.827-4.756C22.287 18.339 24 15.84 24 13.296c0-1.665-.713-3.282-1.998-4.448.119-.5.19-.999.19-1.498 0-3.401-2.759-5.947-5.946-5.947-.642 0-1.26.095-1.88.31A5.962 5.962 0 0010.205 0a5.947 5.947 0 00-5.827 4.757C1.713 5.447 0 7.945 0 10.49c0 1.666.713 3.283 1.998 4.448-.119.5-.19 1-.19 1.499 0 3.401 2.759 5.946 5.946 5.946.642 0 1.26-.095 1.88-.309a5.96 5.96 0 004.162 1.713z"]
        case .copilot:
            return ["M19.245 5.364c1.322 1.36 1.877 3.216 2.11 5.817.622 0 1.2.135 1.592.654l.73.964c.21.278.323.61.323.955v2.62c0 .339-.173.669-.453.868C20.239 19.602 16.157 21.5 12 21.5c-4.6 0-9.205-2.583-11.547-4.258-.28-.2-.452-.53-.453-.868v-2.62c0-.345.113-.679.321-.956l.73-.963c.392-.517.974-.654 1.593-.654l.029-.297c.25-2.446.81-4.213 2.082-5.52 2.461-2.54 5.71-2.851 7.146-2.864h.198c1.436.013 4.685.323 7.146 2.864zm-7.244 4.328c-.284 0-.613.016-.962.05-.123.447-.305.85-.57 1.108-1.05 1.023-2.316 1.18-2.994 1.18-.638 0-1.306-.13-1.851-.464-.516.165-1.012.403-1.044.996a65.882 65.882 0 00-.063 2.884l-.002.48c-.002.563-.005 1.126-.013 1.69.002.326.204.63.51.765 2.482 1.102 4.83 1.657 6.99 1.657 2.156 0 4.504-.555 6.985-1.657a.854.854 0 00.51-.766c.03-1.682.006-3.372-.076-5.053-.031-.596-.528-.83-1.046-.996-.546.333-1.212.464-1.85.464-.677 0-1.942-.157-2.993-1.18-.266-.258-.447-.661-.57-1.108-.32-.032-.64-.049-.96-.05zm-2.525 4.013c.539 0 .976.426.976.95v1.753c0 .525-.437.95-.976.95a.964.964 0 01-.976-.95v-1.752c0-.525.437-.951.976-.951zm5 0c.539 0 .976.426.976.95v1.753c0 .525-.437.95-.976.95a.964.964 0 01-.976-.95v-1.752c0-.525.437-.951.976-.951zM7.635 5.087c-1.05.102-1.935.438-2.385.906-.975 1.037-.765 3.668-.21 4.224.405.394 1.17.657 1.995.657h.09c.649-.013 1.785-.176 2.73-1.11.435-.41.705-1.433.675-2.47-.03-.834-.27-1.52-.63-1.813-.39-.336-1.275-.482-2.265-.394zm6.465.394c-.36.292-.6.98-.63 1.813-.03 1.037.24 2.06.675 2.47.968.957 2.136 1.104 2.776 1.11h.044c.825 0 1.59-.263 1.995-.657.555-.556.765-3.187-.21-4.224-.45-.468-1.335-.804-2.385-.906-.99-.088-1.875.058-2.265.394zM12 7.615c-.24 0-.525.015-.84.044.03.16.045.336.06.526l-.001.159a2.94 2.94 0 01-.014.25c.225-.022.425-.027.612-.028h.366c.187 0 .387.006.612.028-.015-.146-.015-.277-.015-.409.015-.19.03-.365.06-.526a9.29 9.29 0 00-.84-.044z"]
        case .gemini:
            return ["M20.616 10.835a14.147 14.147 0 01-4.45-3.001 14.111 14.111 0 01-3.678-6.452.503.503 0 00-.975 0 14.134 14.134 0 01-3.679 6.452 14.155 14.155 0 01-4.45 3.001c-.65.28-1.318.505-2.002.678a.502.502 0 000 .975c.684.172 1.35.397 2.002.677a14.147 14.147 0 014.45 3.001 14.112 14.112 0 013.679 6.453.502.502 0 00.975 0c.172-.685.397-1.351.677-2.003a14.145 14.145 0 013.001-4.45 14.113 14.113 0 016.453-3.678.503.503 0 000-.975 13.245 13.245 0 01-2.003-.678z"]
        case .antigravity:
            return ["M21.751 22.607c1.34 1.005 3.35.335 1.508-1.508C17.73 15.74 18.904 1 12.037 1 5.17 1 6.342 15.74.815 21.1c-2.01 2.009.167 2.511 1.507 1.506 5.192-3.517 4.857-9.714 9.715-9.714 4.857 0 4.522 6.197 9.714 9.715z"]
        case .grok:
            return ["M9.27 15.29l7.978-5.897c.391-.29.95-.177 1.137.272.98 2.369.542 5.215-1.41 7.169-1.951 1.954-4.667 2.382-7.149 1.406l-2.711 1.257c3.889 2.661 8.611 2.003 11.562-.953 2.341-2.344 3.066-5.539 2.388-8.42l.006.007c-.983-4.232.242-5.924 2.75-9.383.06-.082.12-.164.179-.248l-3.301 3.305v-.01L9.267 15.292M7.623 16.723c-2.792-2.67-2.31-6.801.071-9.184 1.761-1.763 4.647-2.483 7.166-1.425l2.705-1.25a7.808 7.808 0 00-1.829-1A8.975 8.975 0 005.984 5.83c-2.533 2.536-3.33 6.436-1.962 9.764 1.022 2.487-.653 4.246-2.34 6.022-.599.63-1.199 1.259-1.682 1.925l7.62-6.815"]
        case .qwen:
            return ["M19.713 2.825h-5.907c0-.251-.066-.503-.196-.728L12.819.728A1.46 1.46 0 0 0 11.559 0h-1.58c-.52 0-1 .275-1.26.728l-2.42 4.19a1.45 1.45 0 0 0 0 1.453l.791 1.37c.26.448.74.727 1.26.727h11.36c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451l-.79-1.37a1.46 1.46 0 0 0-1.26-.728zM.195 9.905l2.951 5.115a1.46 1.46 0 0 0-.531.531l-.791 1.37a1.45 1.45 0 0 0 0 1.452l.79 1.37c.26.448.74.727 1.26.727h4.84c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451L5.086 7.083a1.46 1.46 0 0 0-1.26-.728h-1.58c-.52 0-1 .276-1.26.728l-.79 1.37a1.45 1.45 0 0 0 0 1.452m15.888 13.367 2.951-5.115c.217.125.469.196.728.196h1.582c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451l-2.42-4.191a1.46 1.46 0 0 0-1.259-.728h-1.582c-.52 0-1 .276-1.259.728l-5.678 9.838a1.45 1.45 0 0 0 0 1.452l.79 1.37c.26.448.74.727 1.26.727h1.582c.52 0 1-.275 1.26-.728z"]
        case .kimi:
            return [
                "M21.846 0a1.923 1.923 0 110 3.846H20.15a.226.226 0 01-.227-.226V1.923C19.923.861 20.784 0 21.846 0z",
                "M11.065 11.199l7.257-7.2c.137-.136.06-.41-.116-.41H14.3a.164.164 0 00-.117.051l-7.82 7.756c-.122.12-.302.013-.302-.179V3.82c0-.127-.083-.23-.185-.23H3.186c-.103 0-.186.103-.186.23V19.77c0 .128.083.23.186.23h2.69c.103 0 .186-.102.186-.23v-3.25c0-.069.025-.135.069-.178l2.424-2.406a.158.158 0 01.205-.023l6.484 4.772a7.677 7.677 0 003.453 1.283c.108.012.2-.095.2-.23v-3.06c0-.117-.07-.212-.164-.227a5.028 5.028 0 01-2.027-.807l-5.613-4.064c-.117-.078-.132-.279-.028-.381z",
            ]
        case .opencode:
            return [
                "M16 6H8v12h8V6zm4 16H4V2h16v20z",
            ]
        case .devin:
            return [
                "M2.033 9.867l2.554 1.483a.589.589 0 00.592 0l2.554-1.483.01-.008a.608.608 0 00.11-.084l.013-.015a.631.631 0 00.076-.1c.003-.005.008-.01.01-.016a.558.558 0 00.052-.125l.007-.028a.611.611 0 00.019-.14V7.868c0-.572.307-1.105.8-1.392a1.595 1.595 0 011.598 0l1.277.742a.54.54 0 00.129.053l.028.01c.044.01.088.015.133.016h.006l.013-.002a.587.587 0 00.27-.074l.011-.004 2.554-1.483a.596.596 0 00.297-.516V2.253a.595.595 0 00-.297-.516L12.293.257a.587.587 0 00-.591 0L9.148 1.737l-.01.01a.609.609 0 00-.109.083l-.014.015a.632.632 0 00-.076.1c-.003.005-.008.01-.01.016a.57.57 0 00-.052.124l-.007.028a.612.612 0 00-.018.14v1.483c0 .572-.307 1.105-.8 1.393a1.597 1.597 0 01-1.599 0l-1.276-.742a.603.603 0 00-.13-.053l-.028-.008a.658.658 0 00-.133-.018h-.02a.57.57 0 00-.269.074c-.003.002-.008.002-.012.005L2.033 5.872a.596.596 0 00-.297.515v2.966c0 .213.113.41.297.515z",
                "M15.943 10.607a1.596 1.596 0 011.599 0l1.276.74c.041.025.085.04.13.055l.028.008c.043.01.088.016.133.018h.005c.005 0 .01-.002.014-.003a.474.474 0 00.122-.016l.021-.005a.616.616 0 00.126-.052c.004-.002.009-.002.013-.005l2.554-1.482a.597.597 0 00.297-.516V6.383a.596.596 0 00-.297-.515l-2.552-1.483a.587.587 0 00-.592 0l-2.553 1.482-.011.008a.61.61 0 00-.108.084l-.014.016a.637.637 0 00-.076.1c-.003.005-.008.01-.01.016a.57.57 0 00-.052.124l-.007.029a.612.612 0 00-.018.14v1.482c0 .572-.307 1.105-.8 1.393a1.597 1.597 0 01-1.599 0l-1.276-.742a.584.584 0 00-.13-.053l-.028-.008a.62.62 0 00-.133-.018h-.02a.587.587 0 00-.269.074l-.012.004L9.15 10a.596.596 0 00-.296.516v2.966c0 .212.112.409.296.515l2.554 1.483s.008.002.012.005c.04.022.082.04.126.052l.02.004a.57.57 0 00.123.017l.014.002h.006c.054 0 .108-.01.16-.025a.587.587 0 00.13-.054l1.277-.741a1.597 1.597 0 012.398 1.392v1.482c0 .049.007.095.019.14l.007.028a.619.619 0 00.051.125c.004.006.008.01.01.016a.6.6 0 00.076.1l.014.015c.033.032.069.06.108.084.004.002.006.006.011.008l2.554 1.483a.59.59 0 00.593 0l2.554-1.483a.597.597 0 00.296-.516v-2.965a.595.595 0 00-.296-.516l-2.554-1.483s-.008-.002-.012-.005a.54.54 0 00-.126-.051c-.007-.003-.013-.003-.02-.005a.635.635 0 00-.125-.017h-.018a.557.557 0 00-.16.026.588.588 0 00-.13.053l-1.276.742a1.595 1.595 0 01-1.598 0 1.615 1.615 0 010-2.785l-.005-.001z",
                "M14.848 18.265l-2.554-1.482-.012-.005a.526.526 0 00-.126-.052c-.007-.002-.014-.002-.02-.005a.64.64 0 00-.124-.017h-.02a.56.56 0 00-.16.026.588.588 0 00-.13.053l-1.276.742a1.594 1.594 0 01-1.598 0c-.493-.286-.8-.82-.8-1.393V14.65a.563.563 0 00-.018-.14l-.008-.028a.604.604 0 00-.051-.124l-.01-.017a.603.603 0 00-.076-.1l-.014-.015a.596.596 0 00-.109-.084c-.003-.002-.005-.006-.01-.008L5.178 12.65a.587.587 0 00-.591 0l-2.554 1.483a.596.596 0 00-.297.516v2.965c0 .213.113.41.297.516l2.554 1.483.012.004a.618.618 0 00.267.074l.016.002h.007a.55.55 0 00.16-.026.584.584 0 00.129-.053l1.277-.742a1.597 1.597 0 012.398 1.393v1.482c0 .05.007.095.019.14l.007.028c.013.044.03.085.051.125l.01.016c.022.036.047.07.076.1l.014.015c.032.032.069.06.109.084l.01.008 2.554 1.483a.587.587 0 00.593 0l2.554-1.483a.596.596 0 00.296-.515v-2.966a.596.596 0 00-.296-.516h-.002z",
            ]
        case .zcode:
            return [
                "M12.105 2L9.927 4.953H.653L2.83 2h9.276zM23.254 19.048L21.078 22h-9.242l2.174-2.952h9.244zM24 2L9.264 22H0L14.736 2H24z",
            ]
        case .openrouter:
            return [
                "M18.654 3.87a5.087 5.087 0 110 10.174L23.7 19.09c.64.641.187 1.737-.72 1.737H8.48a8.479 8.479 0 010-16.958h10.175zM8.479 7.26a5.087 5.087 0 100 10.176 5.087 5.087 0 000-10.175z",
            ]
        case .deepseek:
            return [
                "M23.748 4.482c-.254-.124-.364.113-.512.234-.051.039-.094.09-.137.136-.372.397-.806.657-1.373.626-.829-.046-1.537.214-2.163.848-.133-.782-.575-1.248-1.247-1.548-.352-.156-.708-.311-.955-.65-.172-.241-.219-.51-.305-.774-.055-.16-.11-.323-.293-.35-.2-.031-.278.136-.356.276-.313.572-.434 1.202-.422 1.84.027 1.436.633 2.58 1.838 3.393.137.093.172.187.129.323-.082.28-.18.552-.266.833-.055.179-.137.217-.329.14a5.526 5.526 0 01-1.736-1.18c-.857-.828-1.631-1.742-2.597-2.458a11.365 11.365 0 00-.689-.471c-.985-.957.13-1.743.388-1.836.27-.098.093-.432-.779-.428-.872.004-1.67.295-2.687.684a3.055 3.055 0 01-.465.137 9.597 9.597 0 00-2.883-.102c-1.885.21-3.39 1.102-4.497 2.623C.082 8.606-.231 10.684.152 12.85c.403 2.284 1.569 4.175 3.36 5.653 1.858 1.533 3.997 2.284 6.438 2.14 1.482-.085 3.133-.284 4.994-1.86.47.234.962.327 1.78.397.63.059 1.236-.03 1.705-.128.735-.156.684-.837.419-.961-2.155-1.004-1.682-.595-2.113-.926 1.096-1.296 2.746-2.642 3.392-7.003.05-.347.007-.565 0-.845-.004-.17.035-.237.23-.256a4.173 4.173 0 001.545-.475c1.396-.763 1.96-2.015 2.093-3.517.02-.23-.004-.467-.247-.588zM11.581 18c-2.089-1.642-3.102-2.183-3.52-2.16-.392.024-.321.471-.235.763.09.288.207.486.371.739.114.167.192.416-.113.603-.673.416-1.842-.14-1.897-.167-1.361-.802-2.5-1.86-3.301-3.307-.774-1.393-1.224-2.887-1.298-4.482-.02-.386.093-.522.477-.592a4.696 4.696 0 011.529-.039c2.132.312 3.946 1.265 5.468 2.774.868.86 1.525 1.887 2.202 2.891.72 1.066 1.494 2.082 2.48 2.914.348.292.625.514.891.677-.802.09-2.14.11-3.054-.614zm1-6.44a.306.306 0 01.415-.287.302.302 0 01.2.288.306.306 0 01-.31.307.303.303 0 01-.304-.308zm3.11 1.596c-.2.081-.399.151-.59.16a1.245 1.245 0 01-.798-.254c-.274-.23-.47-.358-.552-.758a1.73 1.73 0 01.016-.588c.07-.327-.008-.537-.239-.727-.187-.156-.426-.199-.688-.199a.559.559 0 01-.254-.078c-.11-.054-.2-.19-.114-.358.028-.054.16-.186.192-.21.356-.202.767-.136 1.146.016.352.144.618.408 1.001.782.391.451.462.576.685.914.176.265.336.537.445.848.067.195-.019.354-.25.452z",
            ]
        case .other:
            return nil
        }
    }

    private static var cache: [ProviderKind: CGPath] = [:]

    @MainActor
    static func cgPath(for kind: ProviderKind) -> CGPath? {
        if let existing = cache[kind] { return existing }
        guard let dList = paths(for: kind) else { return nil }
        let combined = CGMutablePath()
        for d in dList { parseSVGPath(d, into: combined) }
        cache[kind] = combined
        return combined
    }

    private static func parseSVGPath(_ d: String, into path: CGMutablePath) {
        let chars = Array(d.utf8)
        let count = chars.count
        var i = 0
        func skip() {
            while i < count && (chars[i] == 0x20 || chars[i] == 0x09 || chars[i] == 0x0A || chars[i] == 0x0D || chars[i] == 0x2C) { i += 1 }
        }
        func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        func readFlag() -> Bool? {
            skip(); guard i < count else { return nil }
            if chars[i] == 48 { i += 1; return false }
            if chars[i] == 49 { i += 1; return true }
            return nil
        }
        func readNumber() -> CGFloat? {
            skip(); guard i < count else { return nil }
            let start = i
            if chars[i] == 43 || chars[i] == 45 { i += 1 }
            var digits = false
            while i < count && chars[i] >= 48 && chars[i] <= 57 { digits = true; i += 1 }
            if i < count && chars[i] == 46 {
                i += 1
                while i < count && chars[i] >= 48 && chars[i] <= 57 { digits = true; i += 1 }
            }
            guard digits else { i = start; return nil }
            if i < count && (chars[i] == 101 || chars[i] == 69) {
                let expStart = i; i += 1
                if i < count && (chars[i] == 43 || chars[i] == 45) { i += 1 }
                var ed = false
                while i < count && chars[i] >= 48 && chars[i] <= 57 { ed = true; i += 1 }
                if !ed { i = expStart }
            }
            return Double(String(decoding: chars[start..<i], as: UTF8.self)).map { CGFloat($0) }
        }
        func addArc(from p0: CGPoint, rx rawRx: CGFloat, ry rawRy: CGFloat, rotationDeg: CGFloat, largeArc: Bool, sweep: Bool, to p1: CGPoint) {
            if p0 == p1 { return }
            var rx = abs(rawRx), ry = abs(rawRy)
            if rx == 0 || ry == 0 { path.addLine(to: p1); return }
            let phi = rotationDeg * .pi / 180
            let cosPhi = cos(phi), sinPhi = sin(phi)
            let dx2 = (p0.x - p1.x) / 2, dy2 = (p0.y - p1.y) / 2
            let x1p = cosPhi * dx2 + sinPhi * dy2, y1p = -sinPhi * dx2 + cosPhi * dy2
            var rxSq = rx * rx, rySq = ry * ry
            let lambda = (x1p * x1p) / rxSq + (y1p * y1p) / rySq
            if lambda > 1 { let s = sqrt(lambda); rx *= s; ry *= s; rxSq = rx * rx; rySq = ry * ry }
            let num = max(0, rxSq * rySq - rxSq * y1p * y1p - rySq * x1p * x1p)
            let den = rxSq * y1p * y1p + rySq * x1p * x1p
            let coef = (largeArc == sweep ? -1.0 : 1.0) * sqrt(den > 0 ? num / den : 0)
            let cxp = coef * (rx * y1p / ry), cyp = coef * -(ry * x1p / rx)
            let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
            let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2
            func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
                let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
                let ratio = max(-1, min(1, len > 0 ? (ux * vx + uy * vy) / len : 1))
                return ((ux * vy - uy * vx) < 0 ? -1 : 1) * acos(ratio)
            }
            let vx = (x1p - cxp) / rx, vy = (y1p - cyp) / ry
            let theta1 = angle(1, 0, vx, vy)
            var dTheta = angle(vx, vy, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
            if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
            if sweep && dTheta < 0 { dTheta += 2 * .pi }
            let segments = max(1, Int(ceil(abs(dTheta) / (.pi / 2))))
            let delta = dTheta / CGFloat(segments)
            let alpha = (4.0 / 3.0) * tan(delta / 4.0)
            var t = theta1
            for _ in 0..<segments {
                let t2 = t + delta
                let c1 = cos(t), s1 = sin(t), c2 = cos(t2), s2 = sin(t2)
                func mapPt(_ ux: CGFloat, _ uy: CGFloat) -> CGPoint {
                    CGPoint(x: cx + cosPhi * rx * ux - sinPhi * ry * uy, y: cy + sinPhi * rx * ux + cosPhi * ry * uy)
                }
                path.addCurve(to: mapPt(c2, s2), control1: mapPt(c1 - alpha * s1, s1 + alpha * c1), control2: mapPt(c2 + alpha * s2, s2 - alpha * c2))
                t = t2
            }
        }
        var current = CGPoint.zero, subpathStart = CGPoint.zero, lastControl: CGPoint?, cmd: UInt8 = 0
        while i < count {
            skip(); guard i < count else { break }
            if isLetter(chars[i]) { cmd = chars[i]; i += 1 } else if cmd == 0 { break }
            switch cmd {
            case 77, 109:
                guard let x = readNumber(), let y = readNumber() else { return }
                let next = cmd == 109 ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: next); current = next; subpathStart = next; lastControl = nil
                cmd = cmd == 109 ? 108 : 76
            case 76, 108:
                guard let x = readNumber(), let y = readNumber() else { return }
                let next = cmd == 108 ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: next); current = next; lastControl = nil
            case 72, 104:
                guard let x = readNumber() else { return }
                let next = CGPoint(x: cmd == 104 ? current.x + x : x, y: current.y)
                path.addLine(to: next); current = next; lastControl = nil
            case 86, 118:
                guard let y = readNumber() else { return }
                let next = CGPoint(x: current.x, y: cmd == 118 ? current.y + y : y)
                path.addLine(to: next); current = next; lastControl = nil
            case 67, 99:
                guard let x1 = readNumber(), let y1 = readNumber(), let x2 = readNumber(), let y2 = readNumber(), let x = readNumber(), let y = readNumber() else { return }
                let rel = cmd == 99
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let end = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: end, control1: c1, control2: c2); current = end; lastControl = c2
            case 83, 115:
                guard let x2 = readNumber(), let y2 = readNumber(), let x = readNumber(), let y = readNumber() else { return }
                let rel = cmd == 115
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let end = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: end, control1: c1, control2: c2); current = end; lastControl = c2
            case 65, 97:
                guard let rx = readNumber(), let ry = readNumber(), let rot = readNumber(), let la = readFlag(), let sw = readFlag(), let x = readNumber(), let y = readNumber() else { return }
                let end = cmd == 97 ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                addArc(from: current, rx: rx, ry: ry, rotationDeg: rot, largeArc: la, sweep: sw, to: end)
                current = end; lastControl = nil
            case 90, 122:
                path.closeSubpath(); current = subpathStart; lastControl = nil; cmd = 0
            default:
                return
            }
        }
    }
}

@MainActor
func drawProviderIcon(_ kind: ProviderKind, in rect: NSRect, color: NSColor) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.saveGState()
    let side = min(rect.width, rect.height)
    let ox = rect.midX - side / 2, oy = rect.midY - side / 2
    let s = side / 24.0
    if let cgPath = OfficialProviderSVG.cgPath(for: kind) {
        ctx.translateBy(x: ox, y: oy + side)
        ctx.scaleBy(x: s, y: -s)
        color.setFill()
        ctx.addPath(cgPath)
        ctx.fillPath(using: .evenOdd)
    } else {
        ctx.translateBy(x: ox, y: oy)
        ctx.scaleBy(x: s, y: s)
        color.setStroke()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 12, y: 20)); p.line(to: NSPoint(x: 20, y: 12))
        p.line(to: NSPoint(x: 12, y: 4)); p.line(to: NSPoint(x: 4, y: 12)); p.close()
        p.lineWidth = 2; p.stroke()
    }
    ctx.restoreGState()
}

@MainActor
private var cachedProviderIconImages: [String: NSImage] = [:]

@MainActor
func providerIconImage(_ kind: ProviderKind, size: CGFloat = 14) -> NSImage {
    let key = "\(kind.rawIdentifier)_\(Int((size * 2).rounded()))"
    if let cached = cachedProviderIconImages[key] { return cached }
    let color = providerTint(kind)
    let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        drawProviderIcon(kind, in: rect, color: color)
        return true
    }
    img.isTemplate = !providerHasBrandColor(kind)
    cachedProviderIconImages[key] = img
    return img
}

private final class ProviderIconView: NSView {
    private let kind: ProviderKind
    private let tint: NSColor
    init(kind: ProviderKind, size: CGFloat = 18) {
        self.kind = kind; self.tint = providerTint(kind)
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = kind.displayName
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel(kind.displayName)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size)])
    }
    override func draw(_ dirtyRect: NSRect) { drawProviderIcon(kind, in: bounds, color: tint) }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

// MARK: - Reusable Controls (Pills, Tracks, Chips, Reset Buttons)

private final class PlanPillView: NSView {
    init(text: String, tint: NSColor) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = tint.withAlphaComponent(0.16).resolvedCG
        let label = makeLabel(text, size: 10, weight: .semibold, color: tint)
        addSubview(label)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 15),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class HeaderChipButton: NSButton {
    private var area: NSTrackingArea?
    init(title: String?, symbolName: String, active: Bool, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        setButtonType(.momentaryChange)
        self.target = target; self.action = action
        wantsLayer = true; layer?.cornerRadius = 9
        let color = active ? VisualStyle.blue : VisualStyle.textSecondary
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title ?? symbolName)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        contentTintColor = color
        if let title {
            imagePosition = .imageLeading; imageHugsTitle = true
            attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: color])
        } else {
            imagePosition = .imageOnly; self.title = ""
        }
        heightAnchor.constraint(equalToConstant: 18).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width + 7, height: 18) }
    override func resetCursorRects() { super.resetCursorRects(); addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        if let area { addTrackingArea(area) }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = VisualStyle.labelWash.resolvedCG } }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class BadgeView: NSButton {
    enum Tone {
        case active, neutral, warning, danger, preserve
        var text: NSColor {
            switch self {
            case .active: return VisualStyle.green
            case .neutral: return VisualStyle.textSecondary
            case .warning: return VisualStyle.amber
            case .danger: return VisualStyle.red
            case .preserve: return VisualStyle.blue
            }
        }
        var bg: NSColor { text.withAlphaComponent(self == .neutral ? 0.14 : 0.16) }
        var border: NSColor { text.withAlphaComponent(0.32) }
    }

    let accountId: String?
    let currentValue: String?
    private let tone: Tone
    private let badgeHeight: CGFloat
    private let horizontalPadding: CGFloat
    private var area: NSTrackingArea?

    init(text: String, tone: Tone, dot: Bool = false, symbolName: String? = nil, accountId: String? = nil, currentValue: String? = nil, target: AnyObject? = nil, action: Selector? = nil, enabled: Bool = false, busy: Bool = false, compact: Bool = false) {
        self.accountId = accountId; self.currentValue = currentValue; self.tone = tone
        self.badgeHeight = compact ? 18 : 22; self.horizontalPadding = compact ? 12 : 16
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false; setButtonType(.momentaryChange)
        self.target = target; self.action = action; isEnabled = enabled
        wantsLayer = true; layer?.cornerRadius = badgeHeight / 2; layer?.borderWidth = compact ? 0 : 1
        layer?.borderColor = tone.border.resolvedCG; layer?.backgroundColor = tone.bg.resolvedCG
        alphaValue = busy ? 0.55 : 1
        let display = dot ? "● \(text)" : text
        if let symbolName {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: compact ? 8.5 : 9.5, weight: .semibold))
            imagePosition = display.isEmpty ? .imageOnly : .imageLeading; imageHugsTitle = true; contentTintColor = tone.text
        }
        attributedTitle = NSAttributedString(string: display, attributes: [.font: NSFont.systemFont(ofSize: compact ? 10.5 : 11, weight: .semibold), .foregroundColor: tone.text])
        heightAnchor.constraint(equalToConstant: badgeHeight).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width + horizontalPadding, height: badgeHeight) }
    override func resetCursorRects() { super.resetCursorRects(); if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        if let area { addTrackingArea(area) }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = tone.text.withAlphaComponent(0.24).resolvedCG }
    }
    override func mouseExited(with event: NSEvent) {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = tone.bg.resolvedCG }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class ResetCreditButton: NSButton {
    let accountId: String
    let resetOption: QuotaResetOption
    private var area: NSTrackingArea?

    init(option: QuotaResetOption, accountId: String, target: AnyObject?, action: Selector?, enabled: Bool, busy: Bool, compact: Bool = false, named: Bool = true) {
        self.accountId = accountId; self.resetOption = option
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false; setButtonType(.momentaryChange)
        self.target = target; self.action = action; isEnabled = enabled
        alphaValue = busy ? 0.55 : 1
        wantsLayer = true; layer?.cornerRadius = 9
        let color = enabled ? VisualStyle.blue : VisualStyle.textMuted
        image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold))
        imagePosition = .imageLeading; imageHugsTitle = true; contentTintColor = color
        let titleText = busy ? "Resetting..." : (compact && !named ? "\(option.remainingCount)" : option.buttonTitle)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let title = NSMutableAttributedString(string: titleText, attributes: [.font: font, .foregroundColor: color])
        if !busy, let expiresAt = option.expiresAt, let expiry = resetExpiryInfo(expiresAt), !compact || expiry.urgency != .relaxed {
            let tone: NSColor = !enabled ? VisualStyle.textMuted
                : expiry.urgency == .urgent ? VisualStyle.red
                : expiry.urgency == .soon ? NSColor.systemOrange : VisualStyle.textMuted
            if compact && named {
                // Two kinds of credit leave no room for the time. The color shows it, and the tooltip has it.
                title.addAttribute(.foregroundColor, value: tone, range: NSRange(location: 0, length: title.length))
            } else {
                let text = compact ? shortDuration(expiresAt.timeIntervalSinceNow) : expiry.text
                title.append(NSAttributedString(string: " · \(text)", attributes: [.font: font, .foregroundColor: tone]))
            }
        } else if !busy, !compact, option.expiresAt == nil, case .codexLBCredit = option.kind {
            title.append(NSAttributedString(string: " · expiry unknown", attributes: [.font: font, .foregroundColor: VisualStyle.textMuted]))
        }
        attributedTitle = title
        heightAnchor.constraint(equalToConstant: 18).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width + 12, height: 18) }
    override func resetCursorRects() { super.resetCursorRects(); if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        if let area { addTrackingArea(area) }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { guard isEnabled else { return }; layer?.backgroundColor = VisualStyle.blue.withAlphaComponent(0.16).resolvedCG }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class StatusDotView: NSView {
    init(color: NSColor, size: CGFloat = 7) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = size / 2
        layer?.backgroundColor = color.resolvedCG
        setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class QuotaTrack: NSView {
    private let percent: Double?
    private let expected: Double?
    init(percent: Double?, expected: Double?) {
        self.percent = percent; self.expected = expected
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    override func draw(_ dirtyRect: NSRect) {
        VisualStyle.trackBackground.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        if let percent, percent > 0 {
            quotaColor(percent).setFill()
            let fill = NSRect(x: 0, y: 0, width: max(6, bounds.width * CGFloat(min(100, percent)) / 100), height: bounds.height)
            NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
        }
        if let expected {
            VisualStyle.textPrimary.withAlphaComponent(0.6).setFill()
            NSRect(x: min(bounds.width - 1, bounds.width * CGFloat(expected) / 100), y: 0, width: 1, height: bounds.height).fill()
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

// MARK: - Menu Bar Drawing

private struct StatusBarAccountCell {
    let accountId: String
    let value: Double?
    let windows: [Double?]
    let label: String?
    let bottleneckLabel: String?
}

private struct StatusBarProviderGroup {
    let provider: ProviderKind?
    let cells: [StatusBarAccountCell]
}

private enum AccountMeterMetrics {
    static let barWidth: CGFloat = 44
    static let barHeight: CGFloat = 5
    static let iconSize: CGFloat = 13
    static let iconGap: CGFloat = 5
    static let percentGap: CGFloat = 3
    static let intraGroupGap: CGFloat = 8
    static let dividerGap: CGFloat = 6
    static let dividerWidth: CGFloat = 1
    static let percentFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    static let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    static let windowTagFont = NSFont.systemFont(ofSize: 7.5, weight: .semibold)

    static func labelWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: labelFont]).width)
    }

    static func percentColumnWidth(for cell: StatusBarAccountCell) -> CGFloat {
        guard let v = cell.value else { return 0 }
        let pw = ceil((formatQuotaPercent(v) as NSString).size(withAttributes: [.font: percentFont]).width)
        if let tag = cell.bottleneckLabel {
            let tw = ceil((tag as NSString).size(withAttributes: [.font: windowTagFont]).width)
            return max(pw, tw)
        }
        return pw
    }

    static func cellWidth(for cell: StatusBarAccountCell, includeLabel: Bool) -> CGFloat {
        let p = percentColumnWidth(for: cell)
        return barWidth + (p > 0 ? percentGap + p : 0)
    }

    static func groupedLayout(
        groups: [StatusBarProviderGroup],
        overflow: Int,
        includeLabel: Bool
    ) -> (
        width: CGFloat,
        hitRanges: [(range: Range<CGFloat>, accountId: String)],
        providerRanges: [(range: Range<CGFloat>, provider: ProviderKind)]
    ) {
        var x: CGFloat = 0
        var hits: [(Range<CGFloat>, String)] = []
        var providers: [(Range<CGFloat>, ProviderKind)] = []
        for (gi, group) in groups.enumerated() {
            if gi > 0 { x += dividerGap + dividerWidth + dividerGap }
            let groupStart = x
            if group.provider != nil { x += iconSize + iconGap }
            for (ci, cell) in group.cells.enumerated() {
                if ci > 0 { x += intraGroupGap }
                let w = cellWidth(for: cell, includeLabel: includeLabel)
                if !cell.accountId.isEmpty { hits.append((x..<(x + w), cell.accountId)) }
                x += w
            }
            if let provider = group.provider {
                providers.append((max(0, groupStart - 4)..<(x + 4), provider))
            }
        }
        if overflow > 0 {
            let extra = ceil(("+\(overflow)" as NSString).size(withAttributes: [.font: labelFont]).width)
            x += 5 + extra
        }
        return (x, hits, providers)
    }
}

private func adjustBrightness(_ color: NSColor, factor: Double) -> NSColor {
    let f = max(0.3, min(2.0, factor))
    guard abs(f - 1.0) > 0.01 else { return color }
    guard let rgb = color.usingColorSpace(.sRGB) else { return color }
    if f < 1.0 {
        return NSColor(
            srgbRed: rgb.redComponent * f,
            green: rgb.greenComponent * f,
            blue: rgb.blueComponent * f,
            alpha: rgb.alphaComponent
        )
    } else {
        let boost = (f - 1.0) * 0.55
        return NSColor(
            srgbRed: min(1.0, rgb.redComponent + (1.0 - rgb.redComponent) * boost),
            green: min(1.0, rgb.greenComponent + (1.0 - rgb.greenComponent) * boost),
            blue: min(1.0, rgb.blueComponent + (1.0 - rgb.blueComponent) * boost),
            alpha: rgb.alphaComponent
        )
    }
}

@MainActor
private func renderStatusBarImage(
    groups: [StatusBarProviderGroup],
    meterValues: [Double?],
    showMeter: Bool,
    meterStyle: MeterStyle,
    colorMode: MeterColors,
    overflowCount: Int,
    sparklinePoints: [Double],
    showSparkline: Bool,
    chartStyle: UsageChartStyle,
    brightness: Double
) -> NSImage? {
    let perAccount = meterStyle == .compact || meterStyle == .accounts || meterStyle == .named
    let includeLabel = meterStyle == .named
    let height: CGFloat = 22

    let minCombinedVal = meterValues.compactMap { $0 }.min()
    let combinedPctString: String? = (meterStyle == .percent) ? minCombinedVal.map(formatQuotaPercent) : nil
    let combinedPctWidth: CGFloat = combinedPctString.map {
        ceil(($0 as NSString).size(withAttributes: [.font: AccountMeterMetrics.percentFont]).width)
    } ?? 0

    let meterWidth: CGFloat
    if !showMeter {
        meterWidth = 0
    } else if perAccount {
        meterWidth = AccountMeterMetrics.groupedLayout(groups: groups, overflow: overflowCount, includeLabel: includeLabel).width
    } else if !meterValues.isEmpty {
        let bars = max(1, meterValues.count)
        meterWidth = CGFloat(bars) * 28 + CGFloat(max(0, bars - 1)) * 4 + (combinedPctWidth > 0 ? 4 + combinedPctWidth : 0)
    } else {
        meterWidth = 0
    }

    let hasSparkline = showSparkline && sparklinePoints.count >= 2
    let sparkWidth: CGFloat = hasSparkline ? 38 : 0
    let sparkGap: CGFloat = (meterWidth > 0 && hasSparkline) ? 8 : 0
    let totalWidth = meterWidth + sparkGap + sparkWidth
    guard totalWidth > 0 else { return nil }

    let img = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
        let ink = menuBarInk()
        func fillColor(for val: Double) -> NSColor {
            let base: NSColor
            switch colorMode {
            case .mono: base = ink
            case .warnings: base = val < 30 ? VisualStyle.red : (val < 70 ? VisualStyle.amber : ink)
            case .full, .usage: base = quotaColor(val)
            }
            return colorMode == .mono ? base : adjustBrightness(base, factor: brightness)
        }
        func drawBar(_ r: NSRect, _ v: Double?) {
            ink.withAlphaComponent(0.24).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
            guard let v, v > 0 else { return }
            var fill = r
            fill.size.width = max(r.height, r.width * CGFloat(min(100, v)) / 100)
            fillColor(for: v).setFill()
            NSBezierPath(roundedRect: fill, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        }

        if meterWidth > 0 {
            if perAccount {
                var x: CGFloat = 0
                for (gi, group) in groups.enumerated() {
                    if gi > 0 {
                        x += AccountMeterMetrics.dividerGap
                        ink.withAlphaComponent(0.24).setFill()
                        NSRect(x: x, y: 3, width: AccountMeterMetrics.dividerWidth, height: 14).fill()
                        x += AccountMeterMetrics.dividerWidth + AccountMeterMetrics.dividerGap
                    }
                    if let kind = group.provider {
                        let rect = NSRect(x: x, y: (height - AccountMeterMetrics.iconSize) / 2, width: AccountMeterMetrics.iconSize, height: AccountMeterMetrics.iconSize)
                        let iconColor = menuBarProviderColor(kind, mode: colorMode)
                        drawProviderIcon(kind, in: rect, color: colorMode == .mono ? iconColor : adjustBrightness(iconColor, factor: brightness))
                        x += AccountMeterMetrics.iconSize + AccountMeterMetrics.iconGap
                    }
                    for (ci, cell) in group.cells.enumerated() {
                        if ci > 0 { x += AccountMeterMetrics.intraGroupGap }
                        let barY: CGFloat = includeLabel ? 2.5 : (height - AccountMeterMetrics.barHeight) / 2
                        if includeLabel, let lbl = cell.label {
                            (lbl as NSString).draw(at: NSPoint(x: x, y: 10.5), withAttributes: [.font: AccountMeterMetrics.labelFont, .foregroundColor: ink])
                        }
                        let wins = cell.windows.compactMap { $0 }
                        if wins.count > 1 {
                            let half = ((AccountMeterMetrics.barWidth - 2) / 2).rounded(.down)
                            drawBar(NSRect(x: x, y: barY, width: half, height: AccountMeterMetrics.barHeight), wins[0])
                            drawBar(NSRect(x: x + half + 2, y: barY, width: half, height: AccountMeterMetrics.barHeight), wins[1])
                        } else {
                            drawBar(NSRect(x: x, y: barY, width: AccountMeterMetrics.barWidth, height: AccountMeterMetrics.barHeight), cell.value)
                        }
                        let colW = AccountMeterMetrics.percentColumnWidth(for: cell)
                        if let v = cell.value, colW > 0 {
                            let tx = x + AccountMeterMetrics.barWidth + AccountMeterMetrics.percentGap
                            let pct = formatQuotaPercent(v) as NSString
                            let pctSize = pct.size(withAttributes: [.font: AccountMeterMetrics.percentFont])
                            if let tag = cell.bottleneckLabel {
                                let t = tag as NSString
                                let tSize = t.size(withAttributes: [.font: AccountMeterMetrics.windowTagFont])
                                t.draw(at: NSPoint(x: tx + (colW - tSize.width) / 2, y: 12), withAttributes: [
                                    .font: AccountMeterMetrics.windowTagFont, .foregroundColor: ink.withAlphaComponent(0.72)
                                ])
                                pct.draw(at: NSPoint(x: tx + (colW - pctSize.width) / 2, y: 0.5), withAttributes: [
                                    .font: AccountMeterMetrics.percentFont, .foregroundColor: ink
                                ])
                            } else {
                                pct.draw(at: NSPoint(x: tx, y: (height - pctSize.height) / 2), withAttributes: [
                                    .font: AccountMeterMetrics.percentFont, .foregroundColor: ink
                                ])
                            }
                            x = tx + colW
                        } else {
                            x += AccountMeterMetrics.barWidth
                        }
                    }
                }
                if overflowCount > 0 {
                    ("+\(overflowCount)" as NSString).draw(at: NSPoint(x: x + 5, y: 5), withAttributes: [
                        .font: AccountMeterMetrics.labelFont, .foregroundColor: ink.withAlphaComponent(0.7)
                    ])
                }
            } else {
                var x: CGFloat = 0
                for v in meterValues {
                    drawBar(NSRect(x: x, y: (height - 6) / 2, width: 28, height: 6), v)
                    x += 32
                }
                if let combinedPctString {
                    let pct = combinedPctString as NSString
                    let sz = pct.size(withAttributes: [.font: AccountMeterMetrics.percentFont])
                    pct.draw(at: NSPoint(x: x, y: (height - sz.height) / 2), withAttributes: [
                        .font: AccountMeterMetrics.percentFont, .foregroundColor: ink
                    ])
                }
            }
        }

        if hasSparkline {
            let sx = meterWidth + sparkGap
            if meterWidth > 0 {
                ink.withAlphaComponent(0.24).setFill()
                NSRect(x: meterWidth + sparkGap / 2, y: 3, width: 1, height: 14).fill()
            }
            let rect = NSRect(x: sx, y: 3, width: sparkWidth, height: 14)
            let maxV = max(sparklinePoints.max() ?? 0, 1)
            let sparkColor = colorMode == .mono ? ink : adjustBrightness(VisualStyle.blue, factor: brightness)
            if chartStyle == .bar {
                let sampleCount = min(sparklinePoints.count, 12)
                let strideStep = max(1, sparklinePoints.count / sampleCount)
                let sampled = stride(from: 0, to: sparklinePoints.count, by: strideStep).map { sparklinePoints[$0] }
                let step = rect.width / CGFloat(max(1, sampled.count))
                sparkColor.withAlphaComponent(0.85).setFill()
                for (i, v) in sampled.enumerated() {
                    let bh = max(1.5, rect.height * CGFloat(v / maxV))
                    NSBezierPath(roundedRect: NSRect(x: rect.minX + CGFloat(i) * step + 0.5, y: rect.minY, width: max(1.5, step - 1), height: bh), xRadius: 0.75, yRadius: 0.75).fill()
                }
            } else {
                let stepX = rect.width / CGFloat(sparklinePoints.count - 1)
                let pts = sparklinePoints.enumerated().map {
                    NSPoint(x: rect.minX + CGFloat($0.offset) * stepX, y: rect.minY + rect.height * CGFloat($0.element / maxV))
                }
                let line = NSBezierPath()
                line.move(to: pts[0])
                for i in 1..<pts.count {
                    let prev = pts[i - 1], cur = pts[i]
                    let midX = (prev.x + cur.x) / 2
                    line.curve(to: cur, controlPoint1: NSPoint(x: midX, y: prev.y), controlPoint2: NSPoint(x: midX, y: cur.y))
                }
                if chartStyle == .area {
                    let fill = line.copy() as! NSBezierPath
                    fill.line(to: NSPoint(x: pts.last!.x, y: rect.minY))
                    fill.line(to: NSPoint(x: pts.first!.x, y: rect.minY))
                    fill.close()
                    sparkColor.withAlphaComponent(0.24).setFill()
                    fill.fill()
                }
                sparkColor.setStroke()
                line.lineWidth = 1.4
                line.stroke()
            }
        }
        return true
    }
    img.isTemplate = (colorMode == .mono)
    return img
}

// MARK: - Instant Hover Tooltip for Truncated Account Text inside NSMenu

@MainActor
private final class CardHoverTooltip {
    static let shared = CardHoverTooltip()
    private var panel: NSPanel?
    private weak var ownerView: NSView?

    func show(primary: String, secondary: String?, anchorView: NSView) {
        ownerView = anchorView
        guard let window = anchorView.window else { return }

        let content = NSView()
        content.wantsLayer = true
        content.layer?.cornerRadius = 7
        content.layer?.borderWidth = 1
        let appearance = anchorView.effectiveAppearance
        let isDark = (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        content.layer?.backgroundColor = (isDark
            ? NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.16, alpha: 0.97)
            : NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.98)).cgColor
        content.layer?.borderColor = (isDark
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.14)).cgColor

        let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame
        let maxBubbleWidth: CGFloat = min(460, max(220, (screenFrame?.width ?? 600) - 16))
        var rows: [NSView] = [makeLabel(primary, size: 12, weight: .semibold, color: isDark ? .white : .black)]
        if let secondary, !secondary.isEmpty, secondary != primary {
            rows.append(makeLabel(secondary, size: 10.5, color: isDark ? NSColor(white: 1, alpha: 0.72) : NSColor(white: 0, alpha: 0.62)))
        }
        for case let lbl as NSTextField in rows {
            lbl.lineBreakMode = .byTruncatingTail
            lbl.maximumNumberOfLines = 1
            lbl.widthAnchor.constraint(lessThanOrEqualToConstant: maxBubbleWidth - 18).isActive = true
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -9),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
        ])
        content.layoutSubtreeIfNeeded()
        let fit = stack.fittingSize
        let size = NSSize(width: min(maxBubbleWidth, ceil(fit.width) + 18), height: ceil(fit.height) + 12)

        let rectInWin = anchorView.convert(anchorView.bounds, to: nil)
        let screenRect = window.convertToScreen(rectInWin)
        var origin = NSPoint(x: screenRect.minX - 4, y: screenRect.maxY + 6)
        if let vf = screenFrame {
            origin.x = max(vf.minX + 6, min(origin.x, vf.maxX - size.width - 6))
            if origin.y + size.height > vf.maxY - 6 {
                origin.y = screenRect.minY - size.height - 6
            }
            origin.y = max(vf.minY + 6, origin.y)
        }

        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            p = NSPanel(
                contentRect: NSRect(origin: origin, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            panel = p
        }
        p.appearance = appearance
        p.contentView = content
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        p.orderFront(nil)
    }

    func hide(for view: NSView? = nil) {
        if let view, ownerView !== view { return }
        ownerView = nil
        panel?.orderOut(nil)
    }
}

private final class HoverIdentityView: NSView {
    private let fullTitle: String
    private let fullSubtitle: String?
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField?
    private var area: NSTrackingArea?

    init(
        content: NSView,
        titleLabel: NSTextField,
        subtitleLabel: NSTextField?,
        fullTitle: String,
        fullSubtitle: String?
    ) {
        self.titleLabel = titleLabel
        self.subtitleLabel = subtitleLabel
        self.fullTitle = fullTitle
        self.fullSubtitle = fullSubtitle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        if let area { addTrackingArea(area) }
        super.updateTrackingAreas()
    }

    private func isTruncated(_ label: NSTextField) -> Bool {
        guard !label.stringValue.isEmpty else { return false }
        let fullW = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)).width
            ?? label.attributedStringValue.size().width
        return fullW > label.bounds.width + 0.5
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            CardHoverTooltip.shared.hide(for: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        if isTruncated(titleLabel) || subtitleLabel.map(isTruncated) == true {
            CardHoverTooltip.shared.show(primary: fullTitle, secondary: fullSubtitle, anchorView: self)
        }
    }

    override func mouseExited(with event: NSEvent) {
        CardHoverTooltip.shared.hide(for: self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

// MARK: - Popover Account Card & Usage Panel

private final class PoolAccountCardView: NSView {
    static let baseHeight: CGFloat = VisualStyle.accountCardHeight
    static let extraRowHeight: CGFloat = 36
    let cardHeight: CGFloat
    private let accountId: String
    private let contextMenuProvider: (String) -> Void

    override func rightMouseDown(with event: NSEvent) { contextMenuProvider(accountId) }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { contextMenuProvider(accountId) }
        else { super.mouseDown(with: event) }
    }
    func openContextMenu() { contextMenuProvider(accountId) }

    init(
        account: PoolAccount,
        accountUsage: AccountUsage?,
        accountQuota: AccountQuota?,
        quotaStale: Bool,
        usagePeriod: UsagePeriod,
        preferences: PoolPreferences,
        sourceOffline: Bool,
        isRefreshing: Bool,
        mutation: AccountMutationKind?,
        actionTarget: AnyObject,
        routingAction: Selector,
        statusAction: Selector,
        resetAction: Selector,
        contextMenuProvider: @escaping (String) -> Void
    ) {
        let filteredWindows = (accountQuota?.windows ?? []).filter { w in
            (w.label != "5h" || preferences.showFiveHours)
                && (w.label != "Weekly" || preferences.showWeekly)
                && (w.label != "Fable / Mythos" || preferences.showFable)
        }
        let compact = preferences.cardDensity == .compact
        let fullRowWindows = cardRowWindows(filteredWindows)
        let resetOptions = account.disabled ? [] : (accountQuota?.resetOptions ?? [])
        self.cardHeight = compact
            ? VisualStyle.compactCardHeight + (fullRowWindows.isEmpty ? 0 : VisualStyle.compactExtraRowHeight)
            : Self.baseHeight + CGFloat(fullRowWindows.count) * Self.extraRowHeight
        self.accountId = account.id
        self.contextMenuProvider = contextMenuProvider
        super.init(frame: NSRect(x: 0, y: 0, width: VisualStyle.contentWidth, height: cardHeight))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = VisualStyle.cardBackground.resolvedCG
        layer?.borderColor = VisualStyle.border.resolvedCG
        layer?.borderWidth = compact ? 0 : 1
        layer?.cornerRadius = compact ? VisualStyle.compactCardRadius : VisualStyle.cardRadius
        if sourceOffline { alphaValue = 0.7 }

        let controlsBusy = mutation != nil
        let icon = ProviderIconView(kind: account.providerKind, size: compact ? 14 : 18)
        let title = makeLabel(account.displayName, size: compact ? 12.5 : 13, weight: .semibold)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if !compact { title.toolTip = account.displayName }
        let planName = accountQuota?.plan ?? account.plan
        let planPill = planName.map { PlanPillView(text: $0, tint: providerTint(account.providerKind)) }
        let subtitle = makeLabel(account.detailSubtitle, size: 11, color: VisualStyle.textMuted)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.toolTip = account.detailSubtitle
        let verifiedShield: NSImageView? = account.securityWorkAuthorized ? {
            let shield = NSImageView()
            shield.image = NSImage(systemSymbolName: "checkmark.shield", accessibilityDescription: "Verified")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: compact ? 11 : 12, weight: .semibold))
            shield.contentTintColor = VisualStyle.green
            shield.translatesAutoresizingMaskIntoConstraints = false
            return shield
        }() : nil

        let identityStack: NSStackView
        if compact {
            // The subtitle moves to the card tooltip and the hover bubble. Plan and verification stay
            // beside the name so the right side only shows state.
            let badges: [NSView?] = [planPill, verifiedShield]
            identityStack = NSStackView(views: [title] + badges.compactMap { $0 })
            identityStack.orientation = .horizontal; identityStack.alignment = .centerY; identityStack.spacing = 6
        } else {
            let subtitleRow: NSView
            if let planPill {
                let row = NSStackView(views: [planPill, subtitle])
                row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 6
                row.translatesAutoresizingMaskIntoConstraints = false
                subtitleRow = row
            } else {
                subtitleRow = subtitle
            }
            identityStack = NSStackView(views: [title, subtitleRow])
            identityStack.orientation = .vertical; identityStack.alignment = .leading; identityStack.spacing = 3
        }
        identityStack.translatesAutoresizingMaskIntoConstraints = false
        let identity = HoverIdentityView(
            content: identityStack,
            titleLabel: title,
            subtitleLabel: compact ? nil : subtitle,
            fullTitle: account.displayName,
            fullSubtitle: account.detailSubtitle
        )

        identity.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let topSpacer = NSView.spacer()
        var topViews: [NSView] = [icon, identity, topSpacer]

        let requestInfo = accountUsage.map { "\(compactNumber($0.requests)) req · \(compactNumber($0.tokens)) tokens" }
        let sourceLabel: String = {
            let sourceText = account.sourceKind == .direct ? "Direct" : account.sourceName
            if let method = account.authMethod, !method.isEmpty {
                return "\(method) · \(sourceText)"
            }
            return sourceText
        }()
        let rightLabelText = quotaStale ? "Stale quota" : sourceLabel

        func resetButtons(compact: Bool) -> [NSView] {
            let canReset = !sourceOffline && !controlsBusy && !isRefreshing
            return resetOptions.map { option in
                let btn = ResetCreditButton(
                    option: option, accountId: account.id,
                    target: canReset ? actionTarget : nil,
                    action: canReset ? resetAction : nil,
                    enabled: canReset, busy: mutation == .resetCredit, compact: compact, named: resetOptions.count > 1
                )
                var tips = (compact ? [option.buttonTitle] : []) + [option.shortTitle, option.detailText]
                if let exp = option.expiresAt {
                    tips.append("Expires \(DateFormatter.localizedString(from: exp, dateStyle: .medium, timeStyle: .short))")
                } else if case .codexLBCredit = option.kind {
                    tips.append(codexLBUnknownExpiryHint)
                }
                if let requestInfo { tips.append(requestInfo) }
                btn.toolTip = tips.joined(separator: " · ")
                return btn
            }
        }

        if compact {
            topViews += resetButtons(compact: true)
            if quotaStale {
                let stale = NSImageView()
                stale.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Stale quota")?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
                stale.contentTintColor = VisualStyle.amber
                stale.toolTip = "Stale quota · The last refresh failed, so these values are cached."
                stale.translatesAutoresizingMaskIntoConstraints = false
                topViews.append(stale)
            }
        }

        if !compact, let verifiedShield { topViews.append(verifiedShield) }

        // Compact cards hide the default routing; the context menu still changes it.
        if let rp = account.routingPresentation, !compact || rp.tone != .neutral || mutation == .routing {
            let tone: BadgeView.Tone = rp.tone == .burnFirst ? .warning : (rp.tone == .preserve ? .preserve : .neutral)
            let canCycle = !sourceOffline && !controlsBusy && account.capabilities.canCycleRouting
            let routingBtn = BadgeView(
                text: compact ? "" : (mutation == .routing ? "Updating..." : rp.label),
                tone: tone,
                symbolName: mutation == .routing ? "arrow.triangle.2.circlepath" : rp.symbolName,
                accountId: account.id,
                target: canCycle ? actionTarget : nil,
                action: canCycle ? routingAction : nil,
                enabled: canCycle,
                busy: mutation == .routing,
                compact: compact
            )
            if compact {
                let label = mutation == .routing ? "Updating routing…" : "Routing: \(rp.label)"
                routingBtn.toolTip = canCycle ? "\(label) · Click to change" : label
                routingBtn.setAccessibilityLabel(label)
            }
            topViews.append(routingBtn)
        }

        let (statusText, statusTone, statusDot, statusSym, statusKind): (String, BadgeView.Tone, Bool, String?, String?) = {
            if mutation == .status || mutation == .cooldown || mutation == .refresh {
                return ("Updating...", .neutral, false, "arrow.triangle.2.circlepath", nil)
            }
            if mutation == .reauth { return ("Signing in...", .warning, false, "arrow.triangle.2.circlepath", nil) }
            switch account.state {
            case .paused: return ("Paused", .neutral, false, nil, account.capabilities.canPauseResume ? "resume" : nil)
            case .reauthRequired: return ("Re-auth", .danger, false, "person.badge.key", account.capabilities.canReauth ? "reauth" : nil)
            case .cooling: return ("Cooling", .warning, false, "clock.arrow.circlepath", account.capabilities.canResetCooldown ? "cooldown" : nil)
            case .quotaExceeded: return ("Quota exceeded", .danger, false, nil, account.capabilities.canPauseResume ? "pause" : nil)
            case .available: return ("Active", .active, true, nil, account.capabilities.canPauseResume ? "pause" : nil)
            // A server-side block (e.g. a stale quota cooldown) can be cleared from here.
            case .unavailable: return ("Unavailable", .danger, false, account.capabilities.canResetCooldown ? "clock.arrow.circlepath" : nil, account.capabilities.canResetCooldown ? "cooldown" : nil)
            case .unknown: return ("Unknown", .warning, false, nil, nil)
            }
        }()
        if compact && statusDot {
            // A healthy account needs no label; pausing moves to the context menu.
            let dot = StatusDotView(color: VisualStyle.green)
            dot.toolTip = "Active"
            dot.setAccessibilityElement(true); dot.setAccessibilityRole(.image); dot.setAccessibilityLabel("Active")
            topViews.append(dot)
        } else {
            // A direct account is paused and signed in to from here, so its source does not have to be online.
            let statusEnabled = (!sourceOffline || account.sourceKind == .direct) && !controlsBusy && statusKind != nil
            let statusBtn = BadgeView(
                text: statusText, tone: statusTone, dot: statusDot, symbolName: statusSym,
                accountId: account.id, currentValue: statusKind,
                target: statusEnabled ? actionTarget : nil,
                action: statusEnabled ? statusAction : nil,
                enabled: statusEnabled,
                busy: mutation == .status || mutation == .reauth,
                compact: compact
            )
            topViews.append(statusBtn)
        }

        let topRow = NSStackView(views: topViews)
        topRow.orientation = .horizontal; topRow.alignment = .centerY; topRow.spacing = compact ? 5 : 6
        topRow.setCustomSpacing(compact ? 6 : 8, after: icon)
        topRow.setCustomSpacing(0, after: topSpacer)
        topRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topRow)

        let blocked = blockedQuotaWindows(accountQuota?.windows ?? [])
        // A window that cannot be used before it resets fades out, so its color no longer reads as headroom.
        func dimIfBlocked(_ view: NSView, label: String) {
            guard let blocked, blocked.labels.contains(label) else { return }
            view.alphaValue = 0.35
            let freesUp = blocked.cap.reset.map { " · frees up in \(shortDuration($0.timeIntervalSinceNow))" } ?? ""
            view.toolTip = [view.toolTip, "\(blocked.cap.label) limit used up\(freesUp)"].compactMap { $0 }.joined(separator: "\n")
        }

        // One header line ("5h · 4h 27m ... 90%") over a thin bar. The value sits at the right edge so it
        // lines up from card to card; the full reset and pace text is in the tooltip.
        func compactColumn(_ name: String, value text: String, percent: Double?, reset: Date?, pace: (expected: Double, text: String)?, note: String?) -> NSView {
            let nameLabel = makeLabel(name == "Fable / Mythos" ? "Fable" : name, size: 10.5, weight: .medium, color: VisualStyle.textSecondary)
            nameLabel.setContentHuggingPriority(.required, for: .horizontal)
            let detailLabel = makeLabel("", size: 10, color: VisualStyle.textMuted)
            if let detail = compactQuotaDetail(reset: reset, note: note, paceText: pace?.text) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingTail
                func part(_ text: String, _ color: NSColor) -> NSAttributedString {
                    NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: color, .paragraphStyle: paragraph])
                }
                let line = NSMutableAttributedString()
                if !detail.text.isEmpty { line.append(part("· \(detail.text)", VisualStyle.textMuted)) }
                if let out = detail.runsOut { line.append(part(line.length > 0 ? " · \(out)" : "· \(out)", VisualStyle.amber)) }
                detailLabel.attributedStringValue = line
            }
            detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let val = makeLabel(text, size: 11, weight: .semibold, color: percent.map(quotaColor) ?? VisualStyle.textPrimary)
            val.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            val.setContentHuggingPriority(.required, for: .horizontal)
            val.setContentCompressionResistancePriority(.required, for: .horizontal)
            let header = NSStackView(views: [nameLabel, detailLabel, val])
            header.orientation = .horizontal; header.alignment = .firstBaseline; header.distribution = .fill; header.spacing = 4
            header.translatesAutoresizingMaskIntoConstraints = false
            let track = QuotaTrack(percent: percent, expected: pace?.expected)
            let col = NSStackView(views: [header, track])
            col.orientation = .vertical; col.alignment = .leading; col.spacing = 3
            col.translatesAutoresizingMaskIntoConstraints = false
            let resetText = reset.map { $0 > Date() ? "Resets in \(shortDuration($0.timeIntervalSinceNow))" : "Reset due" }
            let tip = [name == "Fable / Mythos" ? name : nil, resetText, pace?.text].compactMap { $0 }.joined(separator: " · ")
            if !tip.isEmpty { col.toolTip = tip }
            dimIfBlocked(col, label: name)
            NSLayoutConstraint.activate([
                header.widthAnchor.constraint(equalTo: col.widthAnchor),
                track.widthAnchor.constraint(equalTo: col.widthAnchor),
                track.heightAnchor.constraint(equalToConstant: 4),
            ])
            return col
        }

        func column(_ name: String, value text: String, percent: Double?, reset: Date?, pace: (expected: Double, text: String)?, note: String? = nil) -> NSView {
            if compact { return compactColumn(name, value: text, percent: percent, reset: reset, pace: pace, note: note) }
            let val = makeLabel(text, size: 12, weight: .semibold, color: percent.map(quotaColor) ?? VisualStyle.textPrimary)
            val.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            let header = NSStackView(views: [makeLabel(name, size: 12, weight: .medium, color: VisualStyle.textSecondary), NSView.spacer(), val])
            header.orientation = .horizontal; header.translatesAutoresizingMaskIntoConstraints = false
            let track = QuotaTrack(percent: percent, expected: pace?.expected)
            let resetLabel = reset.map { $0 > Date() ? "Resets in \(shortDuration($0.timeIntervalSinceNow))" : "Reset due" }
            let outSoon: String? = {
                guard let paceText = pace?.text, paceText.hasPrefix("Runs out in ") else { return nil }
                return "Out in " + paceText.dropFirst("Runs out in ".count)
            }()
            let detailText = [resetLabel ?? note, outSoon].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let detail = makeLabel(detailText, size: 10, color: outSoon != nil ? VisualStyle.amber : VisualStyle.textMuted)
            let col = NSStackView(views: [header, track, detail])
            col.orientation = .vertical; col.alignment = .leading; col.spacing = 2
            col.translatesAutoresizingMaskIntoConstraints = false
            if let paceText = pace?.text { col.toolTip = paceText }
            dimIfBlocked(col, label: name)
            NSLayoutConstraint.activate([
                header.widthAnchor.constraint(equalTo: col.widthAnchor),
                track.widthAnchor.constraint(equalTo: col.widthAnchor),
                track.heightAnchor.constraint(equalToConstant: 6),
            ])
            return col
        }

        var columns = filteredWindows.prefix(2).map { w in
            column(w.label, value: w.remaining.map { "\(Int($0.rounded()))%" } ?? "—", percent: w.remaining, reset: w.reset, pace: w.pace())
        }
        if columns.count < 2 {
            let count = accountUsage?.requests ?? account.runtimeRequests
            if let count {
                columns.append(column("Requests", value: compactNumber(count), percent: nil, reset: nil, pace: nil, note: usagePeriod.rawValue))
            } else if columns.isEmpty {
                columns.append(column("Quota", value: "—", percent: nil, reset: nil, pace: nil, note: account.disabled ? "Paused" : "Unavailable"))
            }
        }
        if compact && columns.count == 1 { columns.append(NSView()) }
        let quotaStack = NSStackView(views: columns)
        quotaStack.orientation = .horizontal; quotaStack.alignment = .top
        quotaStack.distribution = .fillEqually; quotaStack.spacing = compact ? 14 : 16
        quotaStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(quotaStack)

        var fullRows: [NSView] = []
        if compact, !fullRowWindows.isEmpty {
            let cells = fullRowWindows.map { w in
                compactColumn(w.label, value: w.remaining.map { "\(Int($0.rounded()))%" } ?? "—", percent: w.remaining, reset: w.reset, pace: w.pace(), note: nil)
            }
            let row = NSStackView(views: cells + (cells.count == 1 ? [NSView()] : []))
            row.orientation = .horizontal; row.alignment = .top; row.distribution = .fillEqually; row.spacing = 14
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            fullRows.append(row)
        }
        for rowWindow in fullRowWindows where !compact {
            let pct = rowWindow.remaining.map { "\(Int($0.rounded()))%" } ?? "—"
            let val = makeLabel(pct, size: 11.5, weight: .semibold, color: rowWindow.remaining.map(quotaColor) ?? VisualStyle.textPrimary)
            val.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            let resetText = rowWindow.reset.map { $0 > Date() ? "Resets in \(shortDuration($0.timeIntervalSinceNow))" : "Reset due" } ?? ""
            let header = NSStackView(views: [
                makeLabel(rowWindow.label, size: 11.5, weight: .medium, color: VisualStyle.textSecondary),
                makeLabel(resetText, size: 10, color: VisualStyle.textMuted),
                NSView.spacer(),
                val,
            ])
            header.orientation = .horizontal; header.alignment = .centerY; header.spacing = 6
            header.translatesAutoresizingMaskIntoConstraints = false
            let track = QuotaTrack(percent: rowWindow.remaining, expected: rowWindow.pace()?.expected)
            let stack = NSStackView(views: [header, track])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                header.widthAnchor.constraint(equalTo: stack.widthAnchor),
                track.widthAnchor.constraint(equalTo: stack.widthAnchor),
                track.heightAnchor.constraint(equalToConstant: 6),
            ])
            dimIfBlocked(stack, label: rowWindow.label)
            addSubview(stack)
            fullRows.append(stack)
        }

        if compact {
            let padX: CGFloat = 10
            var constraints: [NSLayoutConstraint] = [
                widthAnchor.constraint(equalToConstant: VisualStyle.contentWidth),
                heightAnchor.constraint(equalToConstant: cardHeight),
                topRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padX),
                topRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padX),
                topRow.topAnchor.constraint(equalTo: topAnchor, constant: 7),
                topRow.heightAnchor.constraint(equalToConstant: 18),
                quotaStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padX),
                quotaStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padX),
                quotaStack.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 5),
            ]
            for (index, row) in fullRows.enumerated() {
                constraints += [
                    row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padX),
                    row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padX),
                    index == 0
                        ? row.topAnchor.constraint(equalTo: quotaStack.bottomAnchor, constant: 5)
                        : row.topAnchor.constraint(equalTo: fullRows[index - 1].topAnchor, constant: VisualStyle.compactExtraRowHeight),
                ]
            }
            NSLayoutConstraint.activate(constraints)
            // The subtitle, source and usage that compact cards leave out.
            let details = [account.displayName, account.detailSubtitle, sourceLabel, requestInfo, accountQuota?.balance]
                .compactMap { $0 }.filter { !$0.isEmpty }
            toolTip = details.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: "\n")
            return
        }

        let divider = NSView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.wantsLayer = true; divider.layer?.backgroundColor = VisualStyle.border.resolvedCG
        addSubview(divider)

        var footerViews: [NSView] = resetButtons(compact: false)
        let footerLeadingOffset: CGFloat = resetOptions.isEmpty ? 0 : -5
        // Next to one kind of reset credit there is room for the balance. What does not fit is in the tooltip on the right.
        let info = [requestInfo, accountQuota?.balance]
        let leftText = info.dropFirst(resetOptions.count).compactMap { $0 }.joined(separator: " · ")
        if !leftText.isEmpty {
            let leftLbl = makeLabel(leftText, size: 11, color: VisualStyle.textMuted)
            leftLbl.setContentCompressionResistancePriority(resetOptions.isEmpty ? .defaultLow : .defaultHigh, for: .horizontal)
            leftLbl.toolTip = leftText
            footerViews.append(leftLbl)
        }
        footerViews.append(NSView.spacer())
        let rightLbl = makeLabel(rightLabelText, size: 11, color: VisualStyle.textMuted)
        rightLbl.setContentCompressionResistancePriority(resetOptions.isEmpty ? .defaultHigh : .defaultLow, for: .horizontal)
        rightLbl.toolTip = ([rightLabelText] + info.prefix(resetOptions.count)).compactMap { $0 }.joined(separator: " · ")
        footerViews.append(rightLbl)

        let footer = NSStackView(views: footerViews)
        footer.orientation = .horizontal; footer.alignment = .centerY; footer.spacing = 4
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footer)

        let pad = VisualStyle.cardPadding
        var constraints: [NSLayoutConstraint] = [
            widthAnchor.constraint(equalToConstant: VisualStyle.contentWidth),
            heightAnchor.constraint(equalToConstant: cardHeight),
            topRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            topRow.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            quotaStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            quotaStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            quotaStack.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + footerLeadingOffset),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            footer.heightAnchor.constraint(equalToConstant: 18),
        ]
        for (index, row) in fullRows.enumerated() {
            constraints.append(contentsOf: [
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
                index == 0
                    ? row.topAnchor.constraint(equalTo: quotaStack.bottomAnchor, constant: 8)
                    : row.topAnchor.constraint(equalTo: fullRows[index - 1].topAnchor, constant: Self.extraRowHeight),
            ])
        }
        NSLayoutConstraint.activate(constraints)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class UsageGraphView: NSView {
    private let points: [Double]
    private let style: UsageChartStyle
    init(points: [Double], style: UsageChartStyle) {
        self.points = points; self.style = style
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    override func draw(_ dirtyRect: NSRect) {
        let maxV = max(points.max() ?? 0, 1)
        let padY: CGFloat = 6
        let h = max(1, bounds.height - padY * 2)
        guard points.count >= 2 else { return }
        if style == .bar {
            let step = bounds.width / CGFloat(points.count)
            VisualStyle.blue.withAlphaComponent(0.75).setFill()
            for (i, v) in points.enumerated() {
                let bh = max(2, h * CGFloat(v / maxV))
                NSBezierPath(roundedRect: NSRect(x: CGFloat(i) * step + 1, y: padY, width: max(2, step - 2), height: bh), xRadius: 2, yRadius: 2).fill()
            }
            return
        }
        let stepX = bounds.width / CGFloat(points.count - 1)
        let pts = points.enumerated().map { NSPoint(x: CGFloat($0.offset) * stepX, y: padY + h * CGFloat($0.element / maxV)) }
        let line = NSBezierPath()
        line.move(to: pts[0])
        for i in 1..<pts.count {
            let prev = pts[i - 1], cur = pts[i]
            let midX = (prev.x + cur.x) / 2
            line.curve(to: cur, controlPoint1: NSPoint(x: midX, y: prev.y), controlPoint2: NSPoint(x: midX, y: cur.y))
        }
        if style == .area {
            let fill = line.copy() as! NSBezierPath
            fill.line(to: NSPoint(x: pts.last!.x, y: 0))
            fill.line(to: NSPoint(x: pts.first!.x, y: 0))
            fill.close()
            NSGradient(starting: VisualStyle.blue.withAlphaComponent(0.28), ending: VisualStyle.blue.withAlphaComponent(0.02))?.draw(in: fill, angle: -90)
        }
        VisualStyle.blue.setStroke()
        line.lineWidth = 2; line.stroke()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class IncidentRowButton: NSButton {
    let pageURL: URL
    init(incident: ProviderIncident, target: AnyObject, action: Selector) {
        self.pageURL = incident.pageURL
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        setButtonType(.momentaryChange)
        self.target = target
        self.action = action
        wantsLayer = true
        let tint: NSColor = (incident.severity == .major || incident.severity == .critical) ? VisualStyle.red : VisualStyle.amber
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        layer?.borderColor = tint.withAlphaComponent(0.38).resolvedCG
        layer?.backgroundColor = tint.withAlphaComponent(0.14).resolvedCG
        image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Incident")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold))
        imagePosition = .imageLeading
        imageHugsTitle = true
        contentTintColor = tint
        alignment = .left
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        para.alignment = .left
        attributedTitle = NSAttributedString(
            string: " \(incident.provider.displayName): \(incident.description)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: tint,
                .paragraphStyle: para,
            ]
        )
        toolTip = "Open \(incident.pageURL.absoluteString)"
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    override func resetCursorRects() { super.resetCursorRects(); addCursorRect(bounds, cursor: .pointingHand) }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class ProviderIncidentsPanelView: NSView {
    init(incidents: [ProviderIncident], target: AnyObject, action: Selector) {
        let rowH: CGFloat = 26
        let gap: CGFloat = 6
        let totalH = CGFloat(incidents.count) * rowH + CGFloat(max(0, incidents.count - 1)) * gap + 8
        super.init(frame: NSRect(x: 0, y: 0, width: VisualStyle.menuWidth, height: totalH))
        translatesAutoresizingMaskIntoConstraints = false
        let rows = incidents.map { IncidentRowButton(incident: $0, target: target, action: action) }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = gap
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let pad = VisualStyle.horizontalInset
        var constraints: [NSLayoutConstraint] = [
            widthAnchor.constraint(equalToConstant: VisualStyle.menuWidth),
            heightAnchor.constraint(equalToConstant: totalH),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        ]
        for r in rows {
            constraints.append(r.widthAnchor.constraint(equalTo: stack.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class PoolUsagePanelView: NSView {
    init(
        overview: UsageOverview,
        period: UsagePeriod,
        style: UsageChartStyle,
        fetchedAt: Date,
        isLocalCLI: Bool = false,
        periodTarget: AnyObject? = nil,
        periodAction: Selector? = nil,
        compact: Bool = false
    ) {
        // Without a timeline, the card is only the metrics.
        let height = compact ? VisualStyle.compactUsagePanelHeight : (overview.timeline.isEmpty ? 100 : VisualStyle.usagePanelHeight)
        super.init(frame: NSRect(x: 0, y: 0, width: VisualStyle.menuWidth, height: height))
        translatesAutoresizingMaskIntoConstraints = false

        let titleView = makeLabel(isLocalCLI ? "Usage · Local CLI" : "Usage", size: 13, weight: .semibold)
        let periodView: NSView
        if let periodTarget, let periodAction {
            let chip = HeaderChipButton(title: compact ? period.shortLabel : period.rawValue, symbolName: "calendar", active: false, target: periodTarget, action: periodAction)
            chip.toolTip = compact ? "\(period.rawValue) · Click to switch between 24h, 7d, and 30d" : "Click to switch between 24h, 7d, and 30d"
            periodView = chip
        } else {
            periodView = makeLabel(compact ? period.shortLabel : period.rawValue, size: 11, color: VisualStyle.textMuted)
        }

        let errorRate = overview.reportsOutcomes ? String(format: "%.1f%%", overview.errorRate) : nil
        if compact {
            // One line instead of the metric grid and chart.
            let summary = makeLabel([
                overview.estimatedCost.map(currencyText),
                "\(compactNumber(overview.totalTokens)) tok",
                "\(compactNumber(overview.totalRequests)) req",
                errorRate.map { "\($0) err" },
            ].compactMap { $0 }.joined(separator: " · "), size: 11, color: VisualStyle.textSecondary)
            summary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            summary.toolTip = [
                "Est. cost \(overview.estimatedCost.map(currencyText) ?? "—")",
                "Tokens \(compactNumber(overview.totalTokens))",
                "Requests \(compactNumber(overview.totalRequests))",
                "Error rate \(errorRate ?? "—")",
            ].joined(separator: " · ")
            let row = NSStackView(views: [titleView, NSView.spacer(), summary, periodView])
            row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: VisualStyle.menuWidth),
                heightAnchor.constraint(equalToConstant: VisualStyle.compactUsagePanelHeight),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: VisualStyle.horizontalInset),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -VisualStyle.horizontalInset),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            return
        }

        let header = NSStackView(views: [titleView, NSView.spacer(), periodView])
        header.orientation = .horizontal; header.alignment = .centerY; header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)

        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = VisualStyle.cardBackground.resolvedCG
        card.layer?.borderColor = VisualStyle.border.resolvedCG
        card.layer?.borderWidth = 1; card.layer?.cornerRadius = VisualStyle.cardRadius
        addSubview(card)

        func metric(_ title: String, _ value: String) -> NSView {
            let s = NSStackView(views: [
                makeLabel(title, size: 10.5, color: VisualStyle.textMuted),
                makeLabel(value, size: 13, weight: .semibold),
            ])
            s.orientation = .vertical; s.alignment = .leading; s.spacing = 2
            return s
        }
        let metrics = NSStackView(views: [
            metric("Est. cost", overview.estimatedCost.map(currencyText) ?? "—"),
            metric("Tokens", compactNumber(overview.totalTokens)),
            metric("Requests", compactNumber(overview.totalRequests)),
            metric("Error rate", errorRate ?? "—"),
        ])
        metrics.orientation = .horizontal; metrics.distribution = .fillEqually
        metrics.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(metrics)

        let graph = UsageGraphView(points: overview.tokenSeries(period: period, now: fetchedAt), style: style)
        card.addSubview(graph)

        let axis = NSStackView(views: [
            makeLabel("\(period.shortLabel) ago", size: 10, color: VisualStyle.textMuted),
            NSView.spacer(),
            makeLabel("Now", size: 10, color: VisualStyle.textMuted),
        ])
        axis.orientation = .horizontal; axis.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(axis)
        if overview.timeline.isEmpty {
            graph.isHidden = true
            axis.isHidden = true
        }

        let pad = VisualStyle.horizontalInset
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: VisualStyle.menuWidth),
            heightAnchor.constraint(equalToConstant: height),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            card.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            metrics.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            metrics.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            metrics.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            graph.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            graph.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            graph.topAnchor.constraint(equalTo: metrics.bottomAnchor, constant: 8),
            graph.bottomAnchor.constraint(equalTo: axis.topAnchor, constant: -4),
            axis.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            axis.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            axis.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class PoolAccountsPanelView: NSView {
    init(
        cards: [PoolAccountCardView],
        active: Int,
        total: Int,
        fetchedAt: Date,
        offline: Bool,
        isRefreshing: Bool,
        sort: AccountSort,
        attentionOnly: Bool,
        hiddenByFilterCount: Int = 0,
        providerFilterTitle: String?,
        providerFilterActive: Bool,
        sourceFilterTitle: String?,
        sourceFilterActive: Bool,
        target: AnyObject,
        refresh: Selector,
        sortAction: Selector,
        filterAction: Selector,
        densityAction: Selector,
        providerFilterAction: Selector?,
        sourceFilterAction: Selector?,
        gatewaySummary: String? = nil,
        autoDetectAction: Selector? = nil,
        quickClaudeAction: Selector? = nil,
        quickCodexAction: Selector? = nil,
        openSettingsAction: Selector? = nil,
        maxVisibleHeight: CGFloat? = nil,
        density: CardDensity = .comfortable,
        compactListBudget: CGFloat = VisualStyle.accountListBudget
    ) {
        let compact = density == .compact
        let gap: CGFloat = compact ? VisualStyle.compactCardGap : 8
        let showFilterNotice = attentionOnly && hiddenByFilterCount > 0
        let filterNoticeHeight: CGFloat = showFilterNotice ? 28 : 0
        let chrome: CGFloat = 38 + filterNoticeHeight
        let showOnboarding = cards.isEmpty && total == 0 && gatewaySummary == nil && autoDetectAction != nil
        let emptyHeight: CGFloat = showOnboarding ? 124 : 64
        let listHeight = cards.isEmpty ? emptyHeight : cards.reduce(CGFloat(0)) { $0 + $1.cardHeight } + CGFloat(max(0, cards.count - 1)) * gap
        let screenCap = maxVisibleHeight.map { max(240, $0) } ?? .greatestFiniteMagnitude
        // Comfortable cards keep the four-card window; compact cards fill a fixed height with whole cards.
        let fittedHeight = compact
            ? visibleCardListHeight(cards.map(\.cardHeight), gap: gap, maxCards: .max, budget: min(compactListBudget, screenCap))
            : visibleCardListHeight(cards.map(\.cardHeight), gap: gap, maxCards: 4, budget: .greatestFiniteMagnitude)
        let visibleHeight = cards.isEmpty ? emptyHeight : min(listHeight, fittedHeight, screenCap)
        super.init(frame: NSRect(x: 0, y: 0, width: VisualStyle.menuWidth, height: chrome + visibleHeight))
        translatesAutoresizingMaskIntoConstraints = false

        let refreshControl: NSView
        if isRefreshing {
            let ind = NSProgressIndicator(); ind.style = .spinning; ind.controlSize = .small
            ind.translatesAutoresizingMaskIntoConstraints = false; ind.startAnimation(nil)
            NSLayoutConstraint.activate([ind.widthAnchor.constraint(equalToConstant: 14), ind.heightAnchor.constraint(equalToConstant: 14)])
            refreshControl = ind
        } else {
            let btn = NSButton()
            btn.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium))
            btn.imagePosition = .imageOnly; btn.isBordered = false; btn.setButtonType(.momentaryChange)
            btn.contentTintColor = VisualStyle.textMuted
            btn.target = target; btn.action = refresh; btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([btn.widthAnchor.constraint(equalToConstant: 20), btn.heightAnchor.constraint(equalToConstant: 20)])
            refreshControl = btn
        }

        let timeText = isRefreshing ? "Refreshing…" : (offline ? "Offline" : DateFormatter.localizedString(from: fetchedAt, dateStyle: .none, timeStyle: .short))
        let meta = makeLabel("\(active)/\(total) · \(timeText)", size: 11, color: offline ? VisualStyle.amber : VisualStyle.textMuted)
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var headerViews: [NSView] = [makeLabel("Accounts", size: 13, weight: .semibold), refreshControl, NSView.spacer(), meta]
        if let srcTitle = sourceFilterTitle, let srcAction = sourceFilterAction {
            let button = HeaderChipButton(title: nil, symbolName: "server.rack", active: sourceFilterActive, target: target, action: srcAction)
            button.toolTip = "\(srcTitle) · Click to filter accounts by source type"
            button.setAccessibilityLabel(button.toolTip)
            headerViews.append(button)
        }
        if let provTitle = providerFilterTitle, let provAction = providerFilterAction {
            headerViews.append(HeaderChipButton(title: provTitle, symbolName: "square.grid.2x2", active: providerFilterActive, target: target, action: provAction))
        }
        headerViews.append(HeaderChipButton(title: sort.shortLabel, symbolName: "arrow.up.arrow.down", active: sort != .lowest, target: target, action: sortAction))
        let attentionButton = HeaderChipButton(title: nil, symbolName: "line.3.horizontal.decrease.circle", active: attentionOnly, target: target, action: filterAction)
        attentionButton.toolTip = attentionOnly ? "Show all accounts" : "Show only accounts that need attention"
        attentionButton.setAccessibilityLabel(attentionButton.toolTip)
        headerViews.append(attentionButton)
        let densityButton = HeaderChipButton(title: nil, symbolName: compact ? "rectangle.grid.1x2" : "list.bullet", active: false, target: target, action: densityAction)
        densityButton.toolTip = compact ? "Switch to comfortable cards" : "Switch to compact cards"
        densityButton.setAccessibilityLabel(densityButton.toolTip)
        headerViews.append(densityButton)

        let header = NSStackView(views: headerViews)
        header.orientation = .horizontal; header.alignment = .centerY; header.spacing = 3
        header.translatesAutoresizingMaskIntoConstraints = false
        // A crowded header keeps the refresh time readable; the account count stays in the tooltip.
        meta.toolTip = meta.stringValue
        if header.fittingSize.width > VisualStyle.contentWidth { meta.stringValue = timeText }
        addSubview(header)

        let pad = VisualStyle.horizontalInset
        var contentTopAnchor: NSLayoutYAxisAnchor = header.bottomAnchor
        var contentTopSpacing: CGFloat = 8
        if showFilterNotice {
            let notice = NSButton()
            notice.translatesAutoresizingMaskIntoConstraints = false
            notice.isBordered = false
            notice.wantsLayer = true
            notice.layer?.backgroundColor = VisualStyle.blue.withAlphaComponent(0.14).resolvedCG
            notice.layer?.borderColor = VisualStyle.blue.withAlphaComponent(0.35).resolvedCG
            notice.layer?.borderWidth = 1
            notice.layer?.cornerRadius = 6
            let noun = hiddenByFilterCount == 1 ? "account" : "accounts"
            let title = NSAttributedString(
                string: "Attention filter on · \(hiddenByFilterCount) healthy \(noun) hidden · Show all",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                    .foregroundColor: VisualStyle.blue,
                ]
            )
            notice.attributedTitle = title
            notice.target = target
            notice.action = filterAction
            addSubview(notice)
            NSLayoutConstraint.activate([
                notice.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                notice.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
                notice.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
                notice.heightAnchor.constraint(equalToConstant: 22),
            ])
            contentTopAnchor = notice.bottomAnchor
            contentTopSpacing = 6
        }
        if cards.isEmpty {
            if showOnboarding, let autoDetectAction, let quickClaudeAction, let quickCodexAction, let openSettingsAction {
                let card = NSView()
                card.translatesAutoresizingMaskIntoConstraints = false
                card.wantsLayer = true
                card.layer?.backgroundColor = VisualStyle.cardBackground.resolvedCG
                card.layer?.borderColor = VisualStyle.border.resolvedCG
                card.layer?.borderWidth = 1
                card.layer?.cornerRadius = VisualStyle.cardRadius
                addSubview(card)

                let titleLbl = makeLabel("Get started in one click", size: 12.5, weight: .semibold)
                let subLbl = makeLabel("Auto-detect local CLI logins & running servers, or sign in directly:", size: 11, color: VisualStyle.textSecondary)
                subLbl.lineBreakMode = .byWordWrapping; subLbl.maximumNumberOfLines = 2

                let autoBtn = BadgeView(
                    text: "Auto-Detect Local Tools", tone: .preserve, symbolName: "sparkles",
                    target: target, action: autoDetectAction, enabled: true
                )
                let claudeBtn = BadgeView(
                    text: "+ Claude", tone: .neutral,
                    target: target, action: quickClaudeAction, enabled: true
                )
                let codexBtn = BadgeView(
                    text: "+ Codex", tone: .neutral,
                    target: target, action: quickCodexAction, enabled: true
                )
                let srvBtn = BadgeView(
                    text: "+ Server", tone: .neutral,
                    target: target, action: openSettingsAction, enabled: true
                )
                let btnRow = NSStackView(views: [claudeBtn, codexBtn, srvBtn, NSView.spacer()])
                btnRow.orientation = .horizontal; btnRow.alignment = .centerY; btnRow.spacing = 6
                btnRow.translatesAutoresizingMaskIntoConstraints = false

                let stack = NSStackView(views: [titleLbl, subLbl, autoBtn, btnRow])
                stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
                stack.translatesAutoresizingMaskIntoConstraints = false
                card.addSubview(stack)

                NSLayoutConstraint.activate([
                    card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                    card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
                    card.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
                    card.heightAnchor.constraint(equalToConstant: emptyHeight - 4),
                    stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                    stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                    stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
                    btnRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
                ])
            } else {
                let empty = makeLabel(
                    total > 0 ? "No accounts match the active filter." : (gatewaySummary ?? "Open Settings… to sign in directly or connect a server."),
                    size: 11.5, color: VisualStyle.textSecondary
                )
                empty.lineBreakMode = .byWordWrapping; empty.maximumNumberOfLines = 2
                addSubview(empty)
                NSLayoutConstraint.activate([
                    empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + 4),
                    empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(pad + 4)),
                    empty.topAnchor.constraint(equalTo: contentTopAnchor, constant: 10),
                ])
            }
        } else {
            let doc = NSStackView(views: cards)
            doc.orientation = .vertical; doc.alignment = .leading; doc.spacing = gap
            doc.translatesAutoresizingMaskIntoConstraints = false
            if listHeight > visibleHeight {
                let container = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: VisualStyle.contentWidth, height: listHeight))
                container.addSubview(doc)
                NSLayoutConstraint.activate([
                    doc.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    doc.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    doc.topAnchor.constraint(equalTo: container.topAnchor),
                    doc.widthAnchor.constraint(equalToConstant: VisualStyle.contentWidth),
                ])
                container.layoutSubtreeIfNeeded()

                let scroll = NSScrollView()
                scroll.translatesAutoresizingMaskIntoConstraints = false
                scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
                scroll.documentView = container
                scroll.contentView.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: scroll.contentView,
                    queue: .main
                ) { _ in
                    MainActor.assumeIsolated {
                        CardHoverTooltip.shared.hide()
                    }
                }
                addSubview(scroll)
                NSLayoutConstraint.activate([
                    scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                    scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
                    scroll.topAnchor.constraint(equalTo: contentTopAnchor, constant: contentTopSpacing),
                    scroll.heightAnchor.constraint(equalToConstant: visibleHeight),
                ])
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
            } else {
                addSubview(doc)
                NSLayoutConstraint.activate([
                    doc.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                    doc.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
                    doc.topAnchor.constraint(equalTo: contentTopAnchor, constant: contentTopSpacing),
                ])
            }
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: VisualStyle.menuWidth),
            heightAnchor.constraint(equalToConstant: chrome + visibleHeight),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 8),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class StackedPanelView: NSView {
    init(panels: [NSView]) {
        let totalHeight = panels.reduce(CGFloat(0)) { $0 + $1.frame.height } + CGFloat(max(0, panels.count - 1)) * 6
        super.init(frame: NSRect(x: 0, y: 0, width: VisualStyle.menuWidth, height: totalHeight))
        let stack = NSStackView(views: panels)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private final class MenuContentContainerView: NSView {
    private var currentContent: NSView
    private var resizeTimer: Timer?

    init(content: NSView) {
        self.currentContent = content
        super.init(frame: content.frame)
        clipsToBounds = true
        attach(content)
    }

    func replaceContent(with newContent: NSView) {
        let savedScrollY = Self.findScrollView(in: currentContent)?.contentView.bounds.origin.y
        let oldContent = currentContent
        // An update can land mid-animation: drop the content that was still fading out.
        resizeTimer?.invalidate()
        for view in subviews where view !== oldContent { view.removeFromSuperview() }
        currentContent = newContent
        attach(newContent)
        if newContent.frame.height != frame.height, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            animateResize(from: oldContent, to: newContent)
        } else {
            oldContent.removeFromSuperview()
            frame.size = newContent.frame.size
        }
        if let savedScrollY, let nextScroll = Self.findScrollView(in: newContent),
           let docHeight = nextScroll.documentView?.frame.height {
            let maxY = max(0, docHeight - nextScroll.contentView.bounds.height)
            nextScroll.contentView.scroll(to: NSPoint(x: 0, y: min(maxY, max(0, savedScrollY))))
            nextScroll.reflectScrolledClipView(nextScroll.contentView)
        }
    }

    /// The menu window jumps straight to the final size under AppKit's own animator, so step the height by hand.
    private func animateResize(from oldContent: NSView, to newContent: NSView) {
        let startHeight = frame.height, endHeight = newContent.frame.height
        let startAlpha = oldContent.alphaValue, startTime = CACurrentMediaTime()
        newContent.alphaValue = 0
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let t = min(1, (CACurrentMediaTime() - startTime) / 0.22)
                let eased = t * t * (3 - 2 * t), fade = min(1, t * 2)
                let height = t == 1 ? endHeight : (startHeight + (endHeight - startHeight) * eased).rounded()
                self.setFrameSize(NSSize(width: self.frame.width, height: height))
                // Otherwise the menu places its rows one frame late and the header shakes.
                self.window?.layoutIfNeeded()
                // Cross-fade in the first half only; both stay mostly opaque midway so the header they share does not blink.
                oldContent.alphaValue = startAlpha * (1 - fade * fade)
                newContent.alphaValue = 1 - (1 - fade) * (1 - fade)
                if t == 1 { oldContent.removeFromSuperview(); timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        resizeTimer = timer
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView { return sv }
        for sub in view.subviews {
            if let found = findScrollView(in: sub) { return found }
        }
        return nil
    }

    private func attach(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            // Its own height, not the container's, so the layout holds still while the container resizes.
            view.heightAnchor.constraint(equalToConstant: view.frame.height),
        ])
        layoutSubtreeIfNeeded()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

private struct GatewayUsageView: View {
    @ObservedObject var store: PoolBarStore
    @State private var selection = ""

    var body: some View {
        let reports = store.gatewayReports
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Gateway Usage").font(.title2.bold())
                Spacer()
                Picker("Period", selection: $store.preferences.periodRaw) {
                    ForEach(UsagePeriod.allCases) { period in Text(period.shortLabel).tag(period.rawValue) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 170)
                Button { Task { await store.refresh(forceQuotas: true) } } label: {
                    Image(systemName: "arrow.clockwise")
                }.disabled(store.refreshing).help("Refresh")
            }
            if store.runtimeUsagePeriod != store.preferences.period {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report = reports.first(where: { $0.id == selection }) ?? reports.first {
                Picker("Source", selection: Binding(get: { report.id }, set: { selection = $0 })) {
                    ForEach(reports) { item in Text("\(item.name) · \(item.kind.displayName)").tag(item.id) }
                }
                Text(report.scope).font(.callout).foregroundStyle(.secondary)
                usageLine("Total", report.total).fontWeight(.semibold)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(GatewayUsageReport.Dimension.allCases, id: \.self) { group in
                            let rows = report.rows.filter { $0.dimension == group }
                            if !rows.isEmpty {
                                Text("By \(group.rawValue)").font(.headline).padding(.top, 6)
                                let maxTokens = rows.map(\.metrics.tokens).max() ?? 0
                                LazyVStack(alignment: .leading, spacing: 9) {
                                    ForEach(rows.indices, id: \.self) { index in
                                        let row = rows[index]
                                        usageLine(row.label, row.metrics)
                                            .background(alignment: .leading) {
                                                GeometryReader { geometry in
                                                    RoundedRectangle(cornerRadius: 4)
                                                        .fill(Color.accentColor.opacity(0.12))
                                                        .frame(width: geometry.size.width * CGFloat(row.metrics.tokens) / CGFloat(max(1, maxTokens)))
                                                }
                                            }
                                    }
                                }
                            }
                        }
                    }.padding(.trailing, 8)
                }.id(report.id + report.period)
                Text("Bars show tokens within each group. Each group describes the same traffic.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("No usage report for this period. Check the source permissions in Settings.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20).frame(minWidth: 600, minHeight: 380)
    }

    private func usageLine(_ name: String, _ metrics: GatewayUsageReport.Metrics) -> some View {
        HStack(spacing: 12) {
            Text(name).lineLimit(1).truncationMode(.middle).help(name)
            Spacer(minLength: 2)
            if let requests = metrics.requests { Text("\(requests.formatted()) req") }
            if let failures = metrics.failures { Text(failures == 1 ? "1 error" : "\(failures.formatted()) errors") }
            Text("\(metrics.tokens.formatted()) tokens")
            if let cost = metrics.costUSD { Text(String(format: "$%.4f", cost)) }
        }.monospacedDigit().padding(5).textSelection(.enabled)
    }
}

// MARK: - App Delegate & Menu Controller

@MainActor
final class PoolBarAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private let store = PoolBarStore()
    private let updater = AppUpdater()
    private var statusItem: NSStatusItem!
    private var menu = NSMenu()
    private var settingsWindow: NSWindow?
    private var gatewayWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []
    private var refreshTimer: Timer?
    private var trackingMenu = false
    private var rightClickMonitor: Any?
    private var statusBarAccountHitRanges: [(range: Range<CGFloat>, accountId: String)] = []
    private var statusBarProviderHitRanges: [(range: Range<CGFloat>, provider: ProviderKind)] = []
    private var statusBarMeterWidth: CGFloat = 0
    private var selectedProviderFilter: ProviderKind?
    private var prioritizedProvider: ProviderKind?
    private var selectedSourceFilter: PoolSourceKind?
    private var globalHotKey: GlobalHotKey?
    private var hotKeyRegistrationFailed = false
    private var deliveredAlertKeys: Set<String> = []
    private static let deliveredExpiryDefaultsKey = "poolbar.deliveredResetExpiryAlerts.v1"
    private lazy var deliveredExpiryKeys: Set<String> = {
        let stored = UserDefaults.standard.dictionary(forKey: Self.deliveredExpiryDefaultsKey) as? [String: Double] ?? [:]
        return Set(stored.keys)
    }()

    /// Keeps only records whose credit has not expired yet (the key embeds the expiry timestamp).
    private func persistDeliveredExpiryKeys(now: Date) {
        var kept: [String: Double] = [:]
        for key in deliveredExpiryKeys {
            let parts = key.split(separator: "|")
            guard parts.count >= 5, let expiry = Double(parts[parts.count - 2]), expiry > now.timeIntervalSince1970 else { continue }
            kept[key] = expiry
        }
        deliveredExpiryKeys = Set(kept.keys)
        UserDefaults.standard.set(kept, forKey: Self.deliveredExpiryDefaultsKey)
    }
    private static let shownLowQuotaDefaultsKey = "poolbar.shownLowQuotaAlerts.v1"
    private lazy var shownLowQuotaAlerts = UserDefaults.standard.dictionary(forKey: Self.shownLowQuotaDefaultsKey) as? [String: Double] ?? [:]
    private var notificationAuthRequested = false
    private var notificationsAllowed = false
    private var promptedTotpSourceIDs: Set<String> = []

    /// A menu bar app shows no main menu, but text fields still look up ⌘X/⌘C/⌘V/⌘A/⌘Z in it.
    /// Without one, copy and paste do nothing in the sign-in dialogs and in Settings.
    static func makeEditingMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z").keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        // The first item is the application menu slot; the editing items go in their own menu.
        main.addItem(NSMenuItem(title: "PoolBar", action: nil, keyEquivalent: ""))
        main.items[0].submenu = NSMenu(title: "PoolBar")
        for menu in [edit, window] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeEditingMainMenu()
        // Keep an already-installed agent skill in step with this build's CLI. This only refreshes
        // existing copies; it never installs the skill anywhere new.
        if AgentSkillInstaller.autoUpdateEnabled {
            Task.detached(priority: .utility) {
                _ = try? AgentSkillInstaller.updateInstalled()
            }
        }
        // Incidents restored from the runtime cache were already announced by the previous run;
        // only incidents that appear or change after launch should notify again.
        for (provider, incident) in store.providerIncidents {
            deliveredAlertKeys.insert(incidentAlertKey(provider: provider, incident: incident))
        }
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        triggerLocalNetworkPermissionPrompt(servers: store.serverSources.map(\.baseURL))
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        store.objectWillChange
            .debounce(for: .milliseconds(40), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.applyTheme()
                self.syncGlobalHotKey()
                self.updateStatusItem()
                self.evaluateAlerts()
                self.handlePendingTotpIfNeeded()
                if self.trackingMenu { self.updateVisibleMenuInPlace() }
            }
            .store(in: &cancellables)

        applyTheme()
        syncGlobalHotKey()
        updateStatusItem()
        rebuildMenu()

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.store.refreshIfIdle() }
        }
        // Keep the numbers and alerts current while a dialog waits for an answer.
        RunLoop.main.add(refreshTimer!, forMode: .modalPanel)
        Task {
            await store.refresh(forceQuotas: true)
            updater.checkForUpdates(interactive: false)
        }
    }

    /// Opening the app again is the way in when macOS hides the menu bar item, for example behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    /// Without this, macOS shows no alert while Settings or the panel has the focus.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        globalHotKey = nil
        CardHoverTooltip.shared.hide()
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === gatewayWindow { gatewayWindow = nil }
        if let win = notification.object as? NSWindow, win === settingsWindow {
            settingsWindow = nil
        }
    }

    private func syncGlobalHotKey() {
        if store.preferences.shortcut {
            if globalHotKey == nil && !hotKeyRegistrationFailed {
                let hk = GlobalHotKey { [weak self] in
                    self?.openStatusMenu()
                }
                globalHotKey = hk
                if hk == nil { hotKeyRegistrationFailed = true }
            }
        } else {
            globalHotKey = nil
            hotKeyRegistrationFailed = false
        }
    }

    private func preferredAppearance() -> NSAppearance? {
        switch store.preferences.theme {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    private func presentMainMenu(anchorX: CGFloat? = nil) {
        guard let button = statusItem.button else { return }
        rebuildMenu()
        menu.appearance = preferredAppearance()
        menu.minimumWidth = VisualStyle.menuWidth
        let popupX = anchorX.map { max(0, $0 - 6) } ?? 0
        // Use popUp instead of attaching to statusItem.menu so macOS does not stretch
        // the popup menu to match a wide multi-account status bar button, and so clicking
        // a specific provider segment opens directly under that segment.
        menu.popUp(positioning: nil, at: NSPoint(x: popupX, y: button.bounds.height + 4), in: button)
    }

    private func openStatusMenu() {
        if trackingMenu {
            menu.cancelTracking()
            return
        }
        prioritizedProvider = nil
        NSApp.activate(ignoringOtherApps: true)
        presentMainMenu(anchorX: nil)
    }

    private func evaluateAlerts() {
        guard store.preferences.alerts, Bundle.main.bundleIdentifier != nil else { return }
        // macOS drops notifications until the user allows them, so nothing counts as delivered before that.
        guard notificationsAllowed else {
            guard !notificationAuthRequested else { return }
            notificationAuthRequested = true
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.notificationAuthRequested = false
                    self.notificationsAllowed = granted
                    if granted { self.evaluateAlerts() }
                }
            }
            return
        }
        let now = Date()
        let shownBefore = shownLowQuotaAlerts
        for acct in store.visibleAccounts where isCountedForQuota(acct) {
            guard let quota = store.quotas[acct.id] else { continue }
            if let alert = lowQuotaAlertToDeliver(accountID: acct.id, windows: quota.windows, shown: &shownLowQuotaAlerts, now: now) {
                let isCritical = alert.remaining < 10
                let resets = alert.window.reset.map { " Resets in \(shortDuration($0.timeIntervalSince(now)))." } ?? ""
                postNotification(
                    id: alert.key,
                    title: "\(isCritical ? "Quota Critical" : "Low Quota") · \(acct.displayName)",
                    body: "\(acct.providerKind.displayName) \(alert.window.label) quota is \(isCritical ? "down to" : "at") \(Int(alert.remaining.rounded()))%.\(resets)"
                )
            }

            // Unused reset credits are lost on expiry: announce at 48h, 12h and 3h before. The record
            // is kept on disk so a restart does not repeat a notification that was already shown.
            for opt in quota.resetOptions where opt.remainingCount > 0 {
                guard let exp = opt.expiresAt else { continue }
                let leftSec = exp.timeIntervalSince(now)
                let prefix = "expiry|\(acct.id)|\(opt.id)|\(Int(exp.timeIntervalSince1970))"
                guard let alert = resetExpiryAlertToDeliver(left: leftSec, delivered: deliveredExpiryKeys, keyPrefix: prefix) else { continue }
                deliveredExpiryKeys.formUnion(alert.covered)
                persistDeliveredExpiryKeys(now: now)
                postNotification(
                    id: alert.key,
                    title: "Reset Credit Expiring · \(acct.displayName)",
                    body: "\(opt.buttonTitle) expires in \(shortDuration(leftSec)). Use it before it is lost."
                )
            }
        }

        if shownLowQuotaAlerts != shownBefore {
            shownLowQuotaAlerts = shownLowQuotaAlerts.filter { $0.value > now.timeIntervalSince1970 }
            UserDefaults.standard.set(shownLowQuotaAlerts, forKey: Self.shownLowQuotaDefaultsKey)
        }

        // Upstream provider incident notifications. Once a provider is back to normal, the same text is news again.
        deliveredAlertKeys = deliveredAlertKeys.filter { key in
            !key.hasPrefix("incident|") || store.providerIncidents.keys.contains { key.hasPrefix("incident|\($0.rawIdentifier)|") }
        }
        for (provider, incident) in store.providerIncidents {
            let key = incidentAlertKey(provider: provider, incident: incident)
            if !deliveredAlertKeys.contains(key) {
                deliveredAlertKeys.insert(key)
                postNotification(
                    id: key,
                    title: "\(provider.displayName) Service Incident",
                    body: incident.description
                )
            }
        }
    }

    private func incidentAlertKey(provider: ProviderKind, incident: ProviderIncident) -> String {
        "incident|\(provider.rawIdentifier)|\(incident.severity.rawValue)|\(incident.description)"
    }

    private func postNotification(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private func handlePendingTotpIfNeeded() {
        guard let server = store.pendingTotpSource else {
            promptedTotpSourceIDs.removeAll()
            return
        }
        guard !trackingMenu else { return }
        guard !promptedTotpSourceIDs.contains(server.id) else { return }
        promptedTotpSourceIDs.insert(server.id)
        afterMenuCloses { [weak self] in self?.promptForTotp(server) }
    }

    private func promptForTotp(_ server: PoolServerSourceConfig) {
        guard let code = prompt(
            "2FA Verification · \(server.name)",
            detail: "Enter the 6-digit TOTP code for \(server.baseURL).",
            value: "",
            save: "Verify"
        ) else { return }
        let trimmed = code.filter { !$0.isWhitespace }
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                try await store.verifyCodexLBTotp(sourceID: server.id, code: trimmed)
                promptedTotpSourceIDs.remove(server.id)
            } catch {
                promptedTotpSourceIDs.remove(server.id)
                showMessage("2FA verification failed", error.localizedDescription)
            }
        }
    }

    private func applyTheme() {
        // Keep NSApp.appearance nil so NSStatusBarButton always adapts to the real macOS menu bar appearance.
        NSApp.appearance = nil
        let target = preferredAppearance()
        menu.appearance = target
        settingsWindow?.appearance = target
        gatewayWindow?.appearance = target
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRight = event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) == true)
        if let event, let button = statusItem.button {
            let point = button.convert(event.locationInWindow, from: nil)
            if isRight {
                if let accountId = statusBarAccountId(at: point, in: button),
                   let account = store.accounts.first(where: { $0.id == accountId }) {
                    let cm = accountMenu(account)
                    cm.appearance = preferredAppearance()
                    cm.popUp(positioning: nil, at: NSPoint(x: point.x, y: button.bounds.height + 4), in: button)
                    return
                }
            } else if let hit = statusBarProviderHit(at: point, in: button) {
                prioritizedProvider = hit.provider
                if let pf = selectedProviderFilter, pf != hit.provider {
                    selectedProviderFilter = nil
                }
                if let sf = selectedSourceFilter,
                   !store.visibleAccounts.contains(where: { $0.providerKind == hit.provider && $0.sourceKind == sf }) {
                    selectedSourceFilter = nil
                }
                presentMainMenu(anchorX: hit.anchorX)
                return
            }
        }
        prioritizedProvider = nil
        presentMainMenu(anchorX: nil)
    }

    func menuWillOpen(_ menu: NSMenu) {
        trackingMenu = true
        installRightClickMonitor()
    }

    func menuDidClose(_ menu: NSMenu) {
        trackingMenu = false
        prioritizedProvider = nil
        CardHoverTooltip.shared.hide()
        if let m = rightClickMonitor { NSEvent.removeMonitor(m); rightClickMonitor = nil }
        handlePendingTotpIfNeeded()
    }

    private func installRightClickMonitor() {
        if let m = rightClickMonitor { NSEvent.removeMonitor(m) }
        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            guard let self, self.trackingMenu, let contentView = event.window?.contentView else { return event }
            let pt = contentView.convert(event.locationInWindow, from: nil)
            var hit = contentView.hitTest(pt)
            while let v = hit {
                if let card = v as? PoolAccountCardView {
                    card.openContextMenu()
                    return nil
                }
                hit = v.superview
            }
            return event
        }
    }

    /// Runs `work` from the run loop. A dialog that opens inside a task holds back every refresh and alert until it closes.
    private func afterMenuCloses(_ work: @escaping @MainActor () -> Void) {
        let delay = trackingMenu ? 0.08 : 0
        if trackingMenu { menu.cancelTracking() }
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated(work) }
    }

    /// For a task that needs the answer of a dialog.
    private func answer<T: Sendable>(_ dialog: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { done in afterMenuCloses { done.resume(returning: dialog()) } }
    }

    private func remaining(_ account: PoolAccount) -> Double? {
        // Plan quota only: a spent Extra usage cap does not stop the account.
        store.quotas[account.id]?.windows.filter { $0.label != "Extra usage" }.compactMap(\.remaining).min()
    }

    private func sorted(_ list: [PoolAccount]) -> [PoolAccount] {
        let sort = store.preferences.sort
        if sort == .source { return list }
        return list.sorted { a, b in
            switch sort {
            case .lowest, .highest:
                if remaining(a) != remaining(b) {
                    guard let ra = remaining(a) else { return false }
                    guard let rb = remaining(b) else { return true }
                    return sort == .lowest ? ra < rb : ra > rb
                }
            case .reset:
                let now = Date()
                let da = store.quotas[a.id]?.windows.compactMap(\.reset).filter { $0 > now }.min() ?? .distantFuture
                let db = store.quotas[b.id]?.windows.compactMap(\.reset).filter { $0 > now }.min() ?? .distantFuture
                if da != db { return da < db }
            case .name, .source: break
            }
            return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
        }
    }

    private func statusBarAccountId(at point: NSPoint, in button: NSButton) -> String? {
        guard store.preferences.showMeter,
              (store.preferences.meter == .accounts || store.preferences.meter == .named),
              let cell = button.cell else { return nil }
        let rect = cell.imageRect(forBounds: button.bounds)
        guard rect.contains(point) else { return nil }
        let x = point.x - rect.minX
        guard x < statusBarMeterWidth else { return nil }
        return statusBarAccountHitRanges.first { $0.range.contains(x) }?.accountId
    }

    private func statusBarProviderHit(at point: NSPoint, in button: NSButton) -> (provider: ProviderKind, anchorX: CGFloat)? {
        guard store.preferences.showMeter,
              (store.preferences.meter == .compact || store.preferences.meter == .accounts || store.preferences.meter == .named),
              let cell = button.cell else { return nil }
        let rect = cell.imageRect(forBounds: button.bounds)
        guard rect.contains(point) else { return nil }
        let x = point.x - rect.minX
        guard x < statusBarMeterWidth + 4 else { return nil }
        guard let matched = statusBarProviderHitRanges.first(where: { $0.range.contains(x) }) else { return nil }
        return (matched.provider, rect.minX + matched.range.lowerBound)
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let prefs = store.preferences
        let accounts = sorted(store.visibleAccounts)
        let counted = accounts.filter { isCountedForQuota($0) && !store.isHiddenFromMenuBar($0) }
        let perAccount = prefs.meter == .accounts || prefs.meter == .named

        var groups: [StatusBarProviderGroup] = []
        var meterValues: [Double?] = []
        var overflow = 0

        if prefs.showMeter && !counted.isEmpty {
            if prefs.meter == .compact {
                groups = groupAccountsByProvider(counted).map { group in
                    let mins = group.accounts.compactMap { acct -> Double? in
                        let wins = store.quotas[acct.id]?.windows ?? []
                        return selectMenuBarWindows(
                            from: wins,
                            showFiveHours: prefs.showFiveHours,
                            showWeekly: prefs.showWeekly,
                            showFable: prefs.showFable
                        ).map(\.remaining).min()
                    }
                    let aggregate = mins.isEmpty ? nil : mins.min()
                    let cell = StatusBarAccountCell(
                        accountId: group.accounts.first?.id ?? "",
                        value: aggregate,
                        windows: [aggregate],
                        label: nil,
                        bottleneckLabel: nil
                    )
                    return StatusBarProviderGroup(provider: group.provider, cells: [cell])
                }
                let layout = AccountMeterMetrics.groupedLayout(groups: groups, overflow: 0, includeLabel: false)
                statusBarAccountHitRanges = []
                statusBarProviderHitRanges = layout.providerRanges
                statusBarMeterWidth = layout.width
            } else if perAccount {
                let visible = Array(counted.prefix(10))
                overflow = max(0, counted.count - visible.count)
                groups = groupAccountsByProvider(visible).map { group in
                    let cells = group.accounts.map { acct -> StatusBarAccountCell in
                        let wins = store.quotas[acct.id]?.windows ?? []
                        let labeled = selectMenuBarWindows(
                            from: wins,
                            showFiveHours: prefs.showFiveHours,
                            showWeekly: prefs.showWeekly,
                            showFable: prefs.showFable
                        )
                        let tightest = labeled.min { $0.remaining < $1.remaining }
                        let tag = labeled.count > 1 ? tightest?.tag : nil
                        let raw = menuBarDisplayLabel(for: acct)
                        let label = accountMeterLabel(raw, maxWidth: AccountMeterMetrics.barWidth, width: AccountMeterMetrics.labelWidth)
                        return StatusBarAccountCell(
                            accountId: acct.id,
                            value: tightest?.remaining,
                            windows: labeled.map { Optional($0.remaining) },
                            label: label,
                            bottleneckLabel: tag
                        )
                    }
                    return StatusBarProviderGroup(provider: group.provider, cells: cells)
                }
                let layout = AccountMeterMetrics.groupedLayout(groups: groups, overflow: overflow, includeLabel: prefs.meter == .named)
                statusBarAccountHitRanges = layout.hitRanges
                statusBarProviderHitRanges = layout.providerRanges
                statusBarMeterWidth = layout.width
            } else {
                statusBarAccountHitRanges = []
                statusBarProviderHitRanges = []
                statusBarMeterWidth = 0
                let labels = [(prefs.showFiveHours, "5h"), (prefs.showWeekly, "Weekly"), (prefs.showFable, "Fable / Mythos")].filter(\.0).map(\.1)
                var combined = labels.prefix(2).map { label -> Double? in
                    let vals = counted.compactMap { store.quotas[$0.id]?.windows.first(where: { $0.label == label })?.remaining }
                    return vals.isEmpty ? nil : vals.reduce(0, +) / Double(vals.count)
                }
                if combined.allSatisfy({ $0 == nil }) {
                    let fallbackVals = counted.compactMap { acct -> Double? in
                        let wins = store.quotas[acct.id]?.windows ?? []
                        return selectMenuBarWindows(
                            from: wins,
                            showFiveHours: prefs.showFiveHours,
                            showWeekly: prefs.showWeekly,
                            showFable: prefs.showFable
                        ).map(\.remaining).min()
                    }
                    if !fallbackVals.isEmpty {
                        combined = [fallbackVals.reduce(0, +) / Double(fallbackVals.count)]
                    }
                }
                meterValues = combined
            }
        } else {
            statusBarAccountHitRanges = []
            statusBarProviderHitRanges = []
            statusBarMeterWidth = 0
        }

        let sparkPoints = prefs.showSparkline
            ? (store.overview?.tokenSeries(period: store.runtimeUsagePeriod, now: store.usageFetchedAt) ?? [])
            : []

        if let img = renderStatusBarImage(
            groups: groups,
            meterValues: meterValues,
            showMeter: prefs.showMeter && !counted.isEmpty,
            meterStyle: prefs.meter,
            colorMode: prefs.colors,
            overflowCount: overflow,
            sparklinePoints: sparkPoints,
            showSparkline: prefs.showSparkline,
            chartStyle: prefs.chart,
            brightness: prefs.brightness
        ) {
            button.title = ""
            button.image = img
            button.imagePosition = .imageOnly
        } else {
            button.title = " PoolBar"
            button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "PoolBar")
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
        }
        button.alphaValue = store.allSourcesOffline ? 0.55 : 1.0
        let tooltip = buildStatusBarTooltip(accounts: counted, prefs: prefs)
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip.components(separatedBy: "\n")[0])
    }

    private var gatewaySummary: String? {
        let sources = store.serverSources.filter { $0.enabled && $0.kind.isReadOnlyGateway }
        guard !sources.isEmpty else { return nil }
        return sources.map { source in
            guard let health = store.sourceHealth[source.id] else { return source.name }
            return health.ok ? health.summary : "\(source.name) · \(health.error ?? "Offline")"
        }.joined(separator: "\n")
    }

    /// What to show without any account: the gateways, or why a server that is set up gave none.
    private var noAccountsNote: String? {
        gatewaySummary ?? store.serverSources.compactMap { store.sourceHealth[$0.id] }.first { !$0.ok }
            .map { "\($0.name) · \($0.error ?? "Offline")" }
    }

    private func buildStatusBarTooltip(accounts: [PoolAccount], prefs: PoolPreferences) -> String {
        guard !accounts.isEmpty else {
            let hint = store.visibleAccounts.isEmpty ? "Click to auto-detect local tools or connect servers" : "No active account to show"
            return noAccountsNote ?? "PoolBar — \(hint)"
        }
        let minimums = accounts.compactMap { remaining($0) }
        let average: Double = minimums.isEmpty ? 0 : minimums.reduce(0, +) / Double(minimums.count)
        let avgText = minimums.isEmpty ? "" : " · Avg \(Int(average.rounded()))%"
        var lines = ["PoolBar\(avgText) · \(accounts.count) active account(s)"]
        for inc in store.providerIncidents.values.sorted(by: { $0.provider.displayName < $1.provider.displayName }) {
            lines.append("⚠ \(inc.provider.displayName): \(inc.description)")
        }
        for acct in accounts.prefix(10) {
            let q = store.quotas[acct.id]
            let plan = q?.plan ?? acct.plan
            let tag = plan.map { "[\(acct.providerKind.displayName) \($0)]" } ?? "[\(acct.providerKind.displayName)]"
            let name = acct.note ?? accountEmailPrefix(acct.displayName) ?? acct.displayName
            let wins = (q?.windows ?? []).compactMap { w -> String? in
                guard let r = w.remaining else { return nil }
                return "\(menuBarWindowTag(for: w.label)) \(Int(r.rounded()))%"
            }
            let winSummary = wins.isEmpty ? "—" : wins.joined(separator: " · ")
            lines.append("\(tag) \(name)  \(winSummary)")
        }
        if accounts.count > 10 {
            lines.append("…and \(accounts.count - 10) more")
        }
        if prefs.meter == .accounts || prefs.meter == .named {
            lines.append("Right-click any bar for quick actions.")
        }
        return lines.joined(separator: "\n")
    }

    /// Layer colors are fixed while the views are built, so build under the appearance the menu will use.
    private func buildStackedPanels() -> StackedPanelView {
        var panels: StackedPanelView!
        (preferredAppearance() ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance { panels = makeStackedPanels() }
        return panels
    }

    private func makeStackedPanels() -> StackedPanelView {
        let prefs = store.preferences
        let all = store.visibleAccounts

        let distinctProviders = Array(NSOrderedSet(array: all.map(\.providerKind))) as? [ProviderKind] ?? []
        let distinctSources = Array(NSOrderedSet(array: all.map(\.sourceKind))) as? [PoolSourceKind] ?? []
        if let pf = selectedProviderFilter, !distinctProviders.contains(pf) { selectedProviderFilter = nil }
        if let sf = selectedSourceFilter, !distinctSources.contains(sf) { selectedSourceFilter = nil }

        var filtered = all
        if let pf = selectedProviderFilter { filtered = filtered.filter { $0.providerKind == pf } }
        if let sf = selectedSourceFilter { filtered = filtered.filter { $0.sourceKind == sf } }
        let preAttentionCount = filtered.count
        if prefs.attentionOnly {
            filtered = filtered.filter { store.needsAttention($0) }
        }
        let hiddenByFilterCount = prefs.attentionOnly ? max(0, preAttentionCount - filtered.count) : 0

        let orderedAccounts: [PoolAccount] = {
            if let pinned = prioritizedProvider, selectedProviderFilter == nil {
                let first = sorted(filtered.filter { $0.providerKind == pinned })
                let rest = sorted(filtered.filter { $0.providerKind != pinned })
                return first + rest
            }
            return sorted(filtered)
        }()

        let cards = orderedAccounts.map { acct in
            let health = store.sourceHealth[acct.sourceID]
            return PoolAccountCardView(
                account: acct,
                accountUsage: store.accountUsage[acct.id],
                accountQuota: store.quotas[acct.id],
                quotaStale: store.quotaErrors.contains(acct.id) && store.quotas[acct.id] != nil,
                usagePeriod: store.runtimeUsagePeriod,
                preferences: prefs,
                sourceOffline: health?.ok == false,
                isRefreshing: store.refreshing,
                mutation: store.mutatingAccounts[acct.id],
                actionTarget: self,
                routingAction: #selector(cycleRoutingAction(_:)),
                statusAction: #selector(statusPillAction(_:)),
                resetAction: #selector(triggerResetFromButton(_:)),
                contextMenuProvider: { [weak self] id in self?.showAccountMenu(id) }
            )
        }

        let activeIncidents = store.providerIncidents.values.sorted { $0.provider.displayName < $1.provider.displayName }
        let screenVisibleH = (statusItem.button?.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let incidentsH: CGFloat = activeIncidents.isEmpty ? 0 : (CGFloat(activeIncidents.count) * 32 + 12)
        let compactCards = prefs.cardDensity == .compact
        let showsUsage = prefs.showUsage && store.overview != nil
        let usageH: CGFloat = showsUsage ? (compactCards ? VisualStyle.compactUsagePanelHeight + 6 : 168) : 0
        let menuOverhead: CGFloat = 175 + incidentsH + usageH + (gatewaySummary == nil ? 0 : 24)
            + (hiddenByFilterCount > 0 ? 28 : 0) + (store.pendingTotpSource == nil ? 0 : 24)
        let dynamicMaxAccountsH = max(240, screenVisibleH - menuOverhead)

        let accountsPanel = PoolAccountsPanelView(
            cards: cards,
            active: all.filter { $0.isActive(sourceHealth: store.sourceHealth) }.count,
            total: all.count,
            fetchedAt: store.fetchedAt,
            offline: store.allSourcesOffline,
            isRefreshing: store.refreshing,
            sort: prefs.sort,
            attentionOnly: prefs.attentionOnly,
            hiddenByFilterCount: hiddenByFilterCount,
            providerFilterTitle: distinctProviders.count > 1 ? (selectedProviderFilter?.displayName ?? (prioritizedProvider.map { "↑ \($0.displayName)" } ?? "All")) : nil,
            providerFilterActive: selectedProviderFilter != nil || prioritizedProvider != nil,
            sourceFilterTitle: distinctSources.count > 1 ? (selectedSourceFilter?.displayName ?? "All sources") : nil,
            sourceFilterActive: selectedSourceFilter != nil,
            target: self,
            refresh: #selector(refreshNow),
            sortAction: #selector(cycleSort),
            filterAction: #selector(toggleAttentionOnly),
            densityAction: #selector(toggleCardDensity),
            providerFilterAction: distinctProviders.count > 1 ? #selector(cycleProviderFilter) : nil,
            sourceFilterAction: distinctSources.count > 1 ? #selector(cycleSourceFilter) : nil,
            gatewaySummary: noAccountsNote,
            autoDetectAction: #selector(runAutoDetectAllAction),
            quickClaudeAction: #selector(quickAddClaudeAction),
            quickCodexAction: #selector(quickAddCodexAction),
            openSettingsAction: #selector(openSettings),
            maxVisibleHeight: dynamicMaxAccountsH,
            density: prefs.cardDensity,
            // The one-line usage summary hands the chart's height to the account list.
            compactListBudget: VisualStyle.accountListBudget
                + (showsUsage ? VisualStyle.usagePanelHeight - VisualStyle.compactUsagePanelHeight : 0)
        )

        var panels: [NSView] = []
        if !activeIncidents.isEmpty {
            panels.append(ProviderIncidentsPanelView(incidents: activeIncidents, target: self, action: #selector(openIncidentAction(_:))))
        }
        panels.append(accountsPanel)
        if prefs.showUsage, let ov = store.overview {
            panels.append(PoolUsagePanelView(
                overview: ov,
                period: store.runtimeUsagePeriod,
                style: prefs.chart,
                fetchedAt: store.usageFetchedAt,
                isLocalCLI: store.overviewIsLocalCLI,
                periodTarget: self,
                periodAction: #selector(cycleUsagePeriodAction),
                compact: compactCards
            ))
        }
        return StackedPanelView(panels: panels)
    }

    private func updateVisibleMenuInPlace() {
        CardHoverTooltip.shared.hide()
        if let container = menu.items.first?.view as? MenuContentContainerView {
            container.replaceContent(with: buildStackedPanels())
            menu.update()
        } else {
            rebuildMenu()
        }
    }

    private func rebuildMenu() {
        CardHoverTooltip.shared.hide()
        menu.removeAllItems()

        let mainItem = NSMenuItem()
        mainItem.view = MenuContentContainerView(content: buildStackedPanels())
        menu.addItem(mainItem)
        menu.addItem(.separator())
        if let totpServer = store.pendingTotpSource {
            menu.addItem(menuAction("Enter 2FA Code for \(totpServer.name)…", "lock.shield", #selector(promptPendingTotpAction(_:)), payload: totpServer))
        }
        if store.serverSources.contains(where: { $0.enabled && $0.kind.isReadOnlyGateway }) {
            menu.addItem(menuAction("Gateway Usage…", "chart.bar", #selector(openGatewayUsage)))
        }
        menu.addItem(menuAction("Settings…", "gearshape", #selector(openSettings), key: ","))
        menu.addItem(menuAction("Check for Updates…", "arrow.triangle.2.circlepath", #selector(checkUpdates)))
        menu.addItem(.separator())
        menu.addItem(menuAction("Quit", "power", #selector(quitApp), key: "q"))

        let foot = NSMenuItem()
        let footView = NSView(frame: NSRect(x: 0, y: 0, width: VisualStyle.menuWidth, height: 18))
        let lbl = makeLabel("PoolBar v\(updater.currentVersion)", size: 10, color: VisualStyle.textMuted)
        lbl.alignment = .right
        lbl.toolTip = "PoolBar v\(updater.currentVersion) · \(store.footerSummaryText)"
        footView.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.leadingAnchor.constraint(greaterThanOrEqualTo: footView.leadingAnchor, constant: 14),
            lbl.trailingAnchor.constraint(equalTo: footView.trailingAnchor, constant: -14),
            lbl.centerYAnchor.constraint(equalTo: footView.centerYAnchor),
        ])
        foot.view = footView
        menu.addItem(foot)
    }

    private func menuAction(_ title: String, _ symbol: String, _ selector: Selector, key: String = "", payload: Any? = nil, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: enabled ? selector : nil, keyEquivalent: key)
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.representedObject = payload
        item.isEnabled = enabled
        return item
    }

    private func accountMenu(_ account: PoolAccount) -> NSMenu {
        let m = NSMenu()
        let header = NSMenuItem(title: "\(account.displayName) (\(account.sourceName))", action: nil, keyEquivalent: "")
        header.isEnabled = false
        m.addItem(header)
        m.addItem(menuAction("Account Details", "list.bullet.rectangle", #selector(showAccountDetails(_:)), payload: account))
        if let url = account.capabilities.dashboardURL {
            m.addItem(menuAction("Open Dashboard", "safari", #selector(openURLAction(_:)), payload: url))
        }
        m.addItem(menuAction("Copy Account", "doc.on.doc", #selector(copyText(_:)), payload: account.displayName))
        let hiddenByProvider = store.preferences.hiddenMenuBarProviders.contains(account.providerKind.rawIdentifier)
        let hiddenIndividually = store.preferences.hiddenMenuBarAccountIDs.contains(account.id)
        if hiddenByProvider && !hiddenIndividually {
            m.addItem(menuAction(
                "Show \(account.providerKind.displayName) in Menu Bar",
                "eye",
                #selector(toggleMenuBarProviderVisibilityAction(_:)),
                payload: account.providerKind
            ))
        } else {
            m.addItem(menuAction(
                hiddenIndividually ? "Show in Menu Bar" : "Hide from Menu Bar",
                hiddenIndividually ? "eye" : "eye.slash",
                #selector(toggleMenuBarVisibilityAction(_:)),
                payload: account
            ))
        }

        let busy = store.mutatingAccounts[account.id] != nil
        let resetOptions = account.disabled ? [] : (store.quotas[account.id]?.resetOptions ?? [])
        if !resetOptions.isEmpty {
            m.addItem(.separator())
            for opt in resetOptions {
                m.addItem(menuAction("\(opt.shortTitle) (\(opt.remainingCount))…", "arrow.counterclockwise",
                                     #selector(triggerResetFromMenu(_:)), payload: (account, opt), enabled: !busy))
            }
        }
        m.addItem(.separator())
        if account.capabilities.canPauseResume {
            m.addItem(menuAction(account.disabled ? "Resume" : "Pause", account.disabled ? "play" : "pause",
                                 #selector(togglePauseAction(_:)), payload: account, enabled: !busy))
        }
        if account.capabilities.canRefreshToken {
            m.addItem(menuAction("Refresh Token", "arrow.clockwise", #selector(refreshTokenAction(_:)), payload: account, enabled: !busy && !account.disabled))
        }
        if account.capabilities.canResetCooldown {
            m.addItem(menuAction(account.inCooldown ? "Clear Cooldown" : "Reset Cooldown", "clock.arrow.circlepath",
                                 #selector(resetCooldownAction(_:)), payload: account, enabled: !busy))
        }
        if account.capabilities.canToggleWarmup {
            let on = account.limitWarmupEnabled ?? false
            m.addItem(menuAction(on ? "Disable Limit Warm-up" : "Enable Limit Warm-up", "flame",
                                 #selector(toggleWarmupAction(_:)), payload: account, enabled: !busy))
        }
        if account.capabilities.canEditNote {
            m.addItem(menuAction(account.sourceKind == .codexLB ? "Edit Alias…" : "Edit Note…", "pencil",
                                 #selector(editNoteAction(_:)), payload: account, enabled: !busy))
        }
        if account.capabilities.canCycleRouting, account.sourceKind == .codexLB {
            let current = (account.routingPolicy ?? "normal").lowercased().replacingOccurrences(of: "-", with: "_")
            let routing = NSMenu()
            for choice in codexLBRoutingPolicies {
                let item = NSMenuItem(title: choice.title, action: busy ? nil : #selector(setRoutingPolicyAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = (account, choice.policy)
                item.state = choice.policy == current ? .on : .off
                item.isEnabled = !busy
                routing.addItem(item)
            }
            let routingItem = NSMenuItem(title: "Routing", action: nil, keyEquivalent: "")
            routingItem.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
            routingItem.submenu = routing
            m.addItem(routingItem)
        }
        if account.capabilities.canEditPriority {
            m.addItem(menuAction("Set Routing Priority…", "arrow.up.arrow.down", #selector(editPriorityAction(_:)), payload: account, enabled: !busy))
        }
        if account.capabilities.canReauth {
            m.addItem(menuAction("Sign In Again…", "person.badge.key", #selector(reauthAccountAction(_:)), payload: account, enabled: !busy))
        }
        if account.capabilities.canRemove {
            m.addItem(.separator())
            m.addItem(menuAction("Remove Direct Account", "trash", #selector(removeDirectAction(_:)), payload: account, enabled: !busy))
        }
        return m
    }

    private func showAccountMenu(_ accountId: String) {
        let clickPoint = NSEvent.mouseLocation
        afterMenuCloses { [weak self] in
            guard let self, let acct = self.store.accounts.first(where: { $0.id == accountId }) else { return }
            let cm = self.accountMenu(acct)
            cm.appearance = self.preferredAppearance()
            cm.popUp(positioning: nil, at: clickPoint, in: nil)
        }
    }

    @objc private func toggleMenuBarProviderVisibilityAction(_ sender: NSMenuItem) {
        guard let provider = sender.representedObject as? ProviderKind else { return }
        store.toggleMenuBarProviderVisibility(provider)
    }

    // MARK: - Actions

    @objc private func openGatewayUsage() {
        if gatewayWindow == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 540),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            win.title = "PoolBar · Gateway Usage"
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.contentView = NSHostingView(rootView: GatewayUsageView(store: store))
            win.center()
            gatewayWindow = win
        }
        gatewayWindow?.appearance = preferredAppearance()
        NSApp.activate(ignoringOtherApps: true)
        gatewayWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func refreshNow() { Task { await store.refresh(forceQuotas: true) } }
    @objc private func checkUpdates() { updater.checkForUpdates(interactive: true) }
    @objc private func quitApp() { NSApp.terminate(nil) }
    @objc private func cycleSort() {
        store.preferences.sortRaw = store.preferences.sort.next.rawValue
    }
    @objc private func toggleAttentionOnly() {
        store.preferences.attentionOnly.toggle()
    }
    @objc private func toggleCardDensity() {
        store.preferences.cardDensityRaw = (store.preferences.cardDensity == .compact ? CardDensity.comfortable : .compact).rawValue
    }
    @objc private func cycleUsagePeriodAction() { store.cycleUsagePeriod() }

    @objc private func openIncidentAction(_ sender: IncidentRowButton) {
        NSWorkspace.shared.open(sender.pageURL)
    }

    @objc private func quickAddClaudeAction() {
        afterMenuCloses { [weak self] in self?.startDirectLogin(provider: .claude) }
    }

    @objc private func quickAddCodexAction() {
        afterMenuCloses { [weak self] in self?.startDirectLogin(provider: .codex) }
    }

    @objc private func copyStatusSummaryAction() {
        let incidents = store.providerIncidents.values
            .sorted { $0.provider.displayName < $1.provider.displayName }
            .map { "\($0.provider.displayName): \($0.description)" }
        let report = formatStatusSummaryReport(
            accounts: sorted(store.visibleAccounts),
            quotas: store.quotas,
            sourceHealth: store.sourceHealth,
            incidentLines: incidents
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    @objc private func runAutoDetectAllAction() {
        afterMenuCloses { [weak self] in self?.runAutoDetectAll() }
    }

    private func runAutoDetectAll() {
        Task {
            let summary = await store.autoDetectEverything()
            if summary.totalAdded == 0 {
                showMessage(
                    "Auto-Detect Complete",
                    "No new local CLI logins or running local servers were found.\nUse + Claude / + Codex / + Server to sign in directly."
                )
            } else {
                var lines: [String] = []
                if summary.cliImported > 0 {
                    lines.append("• Imported \(summary.cliImported) local CLI account(s)")
                }
                for srv in summary.liveLocalServersAdded {
                    lines.append("• Connected local \(srv.kind.displayName): \(srv.baseURL)")
                }
                for srv in summary.legacyServersAdded {
                    lines.append("• Imported \(srv.name): \(srv.baseURL) (from \(srv.sourceApp))")
                }
                if !summary.legacyServersAdded.isEmpty || summary.liveLocalServersAdded.contains(where: \.authRequired) {
                    lines.append("\nIf a server requires a password, click Edit in Settings → Sources.")
                }
                showMessage("Auto-Detect Complete", lines.joined(separator: "\n"))
            }
        }
    }

    @objc private func cycleProviderFilter() {
        prioritizedProvider = nil
        let providers = Array(NSOrderedSet(array: store.visibleAccounts.map(\.providerKind))) as? [ProviderKind] ?? []
        guard providers.count > 1 else { selectedProviderFilter = nil; return }
        if let cur = selectedProviderFilter, let idx = providers.firstIndex(of: cur) {
            selectedProviderFilter = idx + 1 < providers.count ? providers[idx + 1] : nil
        } else {
            selectedProviderFilter = providers.first
        }
        if trackingMenu { updateVisibleMenuInPlace() }
    }

    @objc private func cycleSourceFilter() {
        let sources = Array(NSOrderedSet(array: store.visibleAccounts.map(\.sourceKind))) as? [PoolSourceKind] ?? []
        guard sources.count > 1 else { selectedSourceFilter = nil; return }
        if let cur = selectedSourceFilter, let idx = sources.firstIndex(of: cur) {
            selectedSourceFilter = idx + 1 < sources.count ? sources[idx + 1] : nil
        } else {
            selectedSourceFilter = sources.first
        }
        if trackingMenu { updateVisibleMenuInPlace() }
    }

    @objc private func promptPendingTotpAction(_ sender: NSMenuItem) {
        guard let server = sender.representedObject as? PoolServerSourceConfig else { return }
        afterMenuCloses { [weak self] in self?.promptForTotp(server) }
    }

    @objc private func toggleMenuBarVisibilityAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        store.toggleMenuBarVisibility(accountID: acct.id)
    }

    @objc private func cycleRoutingAction(_ sender: BadgeView) {
        guard let id = sender.accountId, let acct = store.accounts.first(where: { $0.id == id }) else { return }
        Task {
            do { try await store.cycleRouting(acct) }
            catch { showMessage("Routing update failed", error.localizedDescription) }
        }
    }

    @objc private func setRoutingPolicyAction(_ sender: NSMenuItem) {
        guard let (acct, policy) = sender.representedObject as? (PoolAccount, String) else { return }
        Task {
            do { try await store.setRoutingPolicy(acct, policy: policy) }
            catch { showMessage("Routing update failed", error.localizedDescription) }
        }
    }

    @objc private func statusPillAction(_ sender: BadgeView) {
        guard let id = sender.accountId, let acct = store.accounts.first(where: { $0.id == id }), let kind = sender.currentValue else { return }
        switch kind {
        case "pause", "resume":
            Task {
                do { try await store.togglePause(acct) }
                catch { showMessage("Account update failed", error.localizedDescription) }
            }
        case "cooldown":
            Task {
                do { try await store.resetCooldown(acct) }
                catch { showMessage("Cooldown reset failed", error.localizedDescription) }
            }
        case "reauth":
            afterMenuCloses { [weak self] in self?.startReauth(for: acct) }
        default: break
        }
    }

    @objc private func togglePauseAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        Task {
            do { try await store.togglePause(acct) }
            catch { showMessage("Account update failed", error.localizedDescription) }
        }
    }

    @objc private func refreshTokenAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        Task {
            do { try await store.refreshToken(acct) }
            catch { showMessage("Token refresh failed", error.localizedDescription) }
        }
    }

    @objc private func resetCooldownAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        Task {
            do { try await store.resetCooldown(acct) }
            catch { showMessage("Cooldown reset failed", error.localizedDescription) }
        }
    }

    @objc private func toggleWarmupAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        Task {
            do { try await store.toggleWarmup(acct) }
            catch { showMessage("Warm-up toggle failed", error.localizedDescription) }
        }
    }

    @objc private func editNoteAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        afterMenuCloses { [weak self] in
            guard let self, let val = self.prompt(acct.sourceKind == .codexLB ? "Account Alias" : "Account Note", detail: acct.displayName, value: acct.note ?? "") else { return }
            Task {
                do { try await self.store.editNote(acct, value: val) }
                catch { self.showMessage("Update failed", error.localizedDescription) }
            }
        }
    }

    @objc private func editPriorityAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        afterMenuCloses { [weak self] in
            guard let self, let val = self.prompt("Routing Priority", detail: "Higher numbers route first.", value: String(acct.priority ?? 0)) else { return }
            guard let p = Int(val.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                self.showMessage("Invalid priority", "Enter a whole number."); return
            }
            Task {
                do { try await self.store.setPriority(acct, priority: p) }
                catch { self.showMessage("Priority update failed", error.localizedDescription) }
            }
        }
    }

    @objc private func reauthAccountAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        afterMenuCloses { [weak self] in self?.startReauth(for: acct) }
    }

    private func startReauth(for account: PoolAccount) {
        if account.sourceKind == .direct {
            startDirectLogin(provider: account.providerKind, keyName: account.displayName)
            return
        }
        Task {
            do {
                let session = try await store.startServerOAuth(for: account)
                if let code = session.userCode, !code.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
                NSWorkspace.shared.open(session.authURL)
                let hint: String
                if let code = session.userCode, !code.isEmpty {
                    hint = "Device code \(code) was copied to your clipboard.\nComplete sign-in in your browser, then click Finish (or paste the redirect callback URL if needed)."
                } else {
                    hint = "Complete sign-in in your browser.\nClick Finish to poll status automatically, or paste the redirected callback URL below."
                }
                guard let callback = await answer({ self.prompt("Sign In Again · \(account.displayName)", detail: hint, value: "", save: "Finish") }) else { return }
                try await store.finishServerOAuth(session, callback: callback)
                showMessage("Re-authentication complete", "\(account.displayName) on \(account.sourceName) is signed in.")
            } catch {
                showMessage("Re-authentication failed", error.localizedDescription)
            }
        }
    }

    @objc private func removeDirectAction(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        afterMenuCloses { [weak self] in
            guard let self else { return }
            if self.confirmAction(title: "Remove \(acct.displayName)?", detail: "Removes the OAuth tokens saved in PoolBar.", confirmTitle: "Remove") {
                self.store.removeDirectAccount(id: acct.rawAccountID)
            }
        }
    }

    @objc private func showAccountDetails(_ sender: NSMenuItem) {
        guard let acct = sender.representedObject as? PoolAccount else { return }
        let q = store.quotas[acct.id]
        var lines = [
            "Source: \(acct.sourceName) (\(acct.sourceKind.displayName))",
            "Provider: \(acct.providerKind.displayName)" + ((q?.plan ?? acct.plan).map { " · \($0)" } ?? ""),
        ]
        if let u = store.accountUsage[acct.id] {
            lines.append("Usage: \(compactNumber(u.requests)) req · \(compactNumber(u.tokens)) tokens · \(compactNumber(u.failures)) errors")
        }
        if let balance = q?.balance { lines.append(balance) }
        for w in q?.windows ?? [] {
            let p = w.remaining.map { "\(Int($0.rounded()))% remaining" } ?? "Unavailable"
            let r = w.reset.map { " · resets \(DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short))" } ?? ""
            lines.append("\(w.label): \(p)\(r)")
        }
        if let exp = q?.creditExpiry {
            lines.append("Reset credit expires: \(DateFormatter.localizedString(from: exp, dateStyle: .medium, timeStyle: .short))")
        }
        showMessage(acct.displayName, lines.joined(separator: "\n"))
    }

    @objc private func openURLAction(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }

    @objc private func copyText(_ sender: NSMenuItem) {
        guard let str = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(str, forType: .string)
    }

    // MARK: - Quota Reset Flow

    @objc private func triggerResetFromButton(_ sender: ResetCreditButton) {
        guard let acct = store.accounts.first(where: { $0.id == sender.accountId }) else { return }
        let opt = sender.resetOption
        afterMenuCloses { [weak self] in self?.confirmAndConsumeReset(account: acct, option: opt) }
    }

    @objc private func triggerResetFromMenu(_ sender: NSMenuItem) {
        guard let (acct, opt) = sender.representedObject as? (PoolAccount, QuotaResetOption) else { return }
        afterMenuCloses { [weak self] in self?.confirmAndConsumeReset(account: acct, option: opt) }
    }

    private func confirmAndConsumeReset(account: PoolAccount, option: QuotaResetOption) {
        var lines = [option.detailText, "Remaining: \(option.remainingCount) credit\(option.remainingCount == 1 ? "" : "s")"]
        if let exp = option.expiresAt {
            lines.append("Expires: \(DateFormatter.localizedString(from: exp, dateStyle: .medium, timeStyle: .short))")
        }
        lines.append("\nSpending a reset credit cannot be undone.")
        guard confirmAction(title: "\(option.shortTitle) for \(account.displayName)?", detail: lines.joined(separator: "\n"), confirmTitle: option.shortTitle) else { return }
        let requestID = UUID().uuidString
        Task { await redeemReset(account: account, option: option, requestID: requestID) }
    }

    private func redeemReset(account: PoolAccount, option: QuotaResetOption, requestID: String) async {
        do {
            let msg = try await store.consumeQuotaReset(account, option: option, requestID: requestID)
            showMessage("\(option.shortTitle) complete", "\(account.displayName)\n\(msg)")
        } catch let error as ResetCreditNotUsed {
            // After Retry, the first request did it.
            showMessage("\(option.shortTitle) \(error.alreadyUsed ? "complete" : "not applied")", "\(account.displayName)\n\(error.localizedDescription)")
        } catch {
            let detail = "\(error.localizedDescription)\n\nRetry safely with the same request ID?"
            if await answer({ self.confirmAction(title: "\(option.shortTitle) failed", detail: detail, confirmTitle: "Retry") }) {
                await redeemReset(account: account, option: option, requestID: requestID)
            }
        }
    }

    // MARK: - Direct OAuth Login Flows

    private func startDirectLogin(provider: ProviderKind, keyName: String? = nil) {
        if provider == .copilot || provider == .kimi || provider == .grok {
            startDeviceLogin(provider: provider)
            return
        }
        if provider == .antigravity {
            startAntigravityConnect()
            return
        }
        if provider == .opencode || provider == .devin || provider == .zcode || provider == .openrouter || provider == .deepseek {
            startTokenLogin(provider: provider, name: keyName)
            return
        }
        do {
            let pending = try store.directService.beginBrowserOAuth(provider: provider)
            NSWorkspace.shared.open(pending.authURL)
            if pending.server != nil {
                Task {
                    do {
                        let (record, tokens) = try await store.directService.completeBrowserOAuth(pending)
                        store.upsertDirectAccount(record, tokens: tokens)
                        showMessage("Connected \(provider.displayName)", "Signed in as \(record.email).")
                    } catch is CancellationError {
                        // The user started this sign-in again.
                    } catch {
                        showMessage("\(provider.displayName) sign-in failed", error.localizedDescription)
                    }
                }
            } else if let manual = prompt("Paste OAuth Callback URL", detail: "Complete sign-in in your browser, then paste the redirected localhost URL here.") {
                Task {
                    do {
                        let (record, tokens) = try await store.directService.completeBrowserOAuth(pending, manualCallbackURL: manual)
                        store.upsertDirectAccount(record, tokens: tokens)
                        showMessage("Connected \(provider.displayName)", "Signed in as \(record.email).")
                    } catch {
                        showMessage("\(provider.displayName) sign-in failed", error.localizedDescription)
                    }
                }
            }
        } catch {
            showMessage("Sign-in error", error.localizedDescription)
        }
    }

    private func startDeviceLogin(provider: ProviderKind) {
        Task {
            do {
                let promptInfo = try await store.directService.startDeviceFlow(provider: provider)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(promptInfo.userCode, forType: .string)
                NSWorkspace.shared.open(promptInfo.verificationURL)
                showMessage(
                    "\(provider.displayName) Sign-In",
                    "Code \(promptInfo.userCode) was copied to your clipboard.\nPaste it in the browser tab that just opened — PoolBar will finish automatically."
                )
                let (record, tokens) = try await store.directService.pollDeviceFlow(promptInfo)
                store.upsertDirectAccount(record, tokens: tokens)
                showMessage("Connected \(provider.displayName)", "Signed in as \(record.email).")
            } catch {
                showMessage("\(provider.displayName) sign-in failed", error.localizedDescription)
            }
        }
    }

    private func startAntigravityConnect() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Connect Antigravity"
        let cpaServer = store.serverSources.first { $0.kind == .easyCLIProxyAPI && $0.enabled }
        if let cpaServer {
            alert.informativeText = """
            Antigravity CLI (agy) does not export a plaintext token file for third-party apps.

            Sign in to Antigravity in your connected EasyCLIProxyAPI dashboard (\(cpaServer.baseURL)) — PoolBar will automatically display its quota.
            """
            alert.addButton(withTitle: "Open EasyCLIProxyAPI")
            alert.addButton(withTitle: "Import Gemini CLI")
            alert.addButton(withTitle: "Cancel")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn, let url = URL(string: cpaServer.baseURL) {
                NSWorkspace.shared.open(url)
            } else if response == .alertSecondButtonReturn {
                let count = store.importLocalCLIAccounts()
                showMessage(
                    "Local CLI Import",
                    count > 0
                        ? "Imported \(count) local account(s) from CLI & OMP."
                        : "No ~/.gemini/oauth_creds.json or other local CLI credentials were found."
                )
            }
        } else {
            alert.informativeText = """
            Antigravity CLI (agy) does not export a plaintext OAuth token file for third-party apps.

            Recommended options:
            • Add an EasyCLIProxyAPI server in Load Balancers & Proxies and sign in to Antigravity there.
            • Or sign in via Gemini CLI (~/.gemini/oauth_creds.json) and click Import CLI.
            """
            alert.addButton(withTitle: "Import CLI")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                let count = store.importLocalCLIAccounts()
                showMessage(
                    "Local CLI Import",
                    count > 0
                        ? "Imported \(count) local account(s) from CLI & OMP."
                        : "No local CLI credentials were found."
                )
            }
        }
    }

    private func startTokenLogin(provider: ProviderKind, name: String?) {
        let hint: String
        switch provider {
        case .zcode:
            hint = "Enter your Z.ai / BigModel GLM Coding Plan API key (saved locally, 0600).\nTip: Auto-Detect also reads ~/.agents/.glm.env and GLM_API_KEY / ZAI_API_KEY."
        case .devin:
            hint = "Enter your Devin / Cognition API key (saved locally, 0600).\nTip: Auto-Detect & Import CLI automatically sync Devin quotas from OMP (~/.omp/agent/agent.db) and Devin CLI."
        case .opencode:
            hint = "Enter your OpenCode Go API key (saved locally, 0600).\nTip: Auto-Detect & Import CLI automatically import OpenCode Go keys from ~/.local/share/opencode/auth.json and OMP (~/.omp/agent/agent.db)."
        case .openrouter:
            hint = "Enter your OpenRouter API key (saved locally, 0600).\nTip: Auto-Detect also imports OpenRouter from OpenCode and OMP."
        case .deepseek:
            hint = "Enter your DeepSeek API key (saved locally, 0600).\nTip: Auto-Detect also imports DeepSeek from OMP."
        default:
            hint = "Enter an API key or OAuth token for \(provider.displayName)."
        }
        guard let token = prompt("Connect \(provider.displayName)", detail: hint, value: "", save: "Connect") else { return }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // An unnamed key is named after its own hash. A new key needs the old name to replace a rejected one.
        let (record, tokens) = store.directService.makeTokenAccount(provider: provider, token: trimmed, label: name)
        store.upsertDirectAccount(record, tokens: tokens)
        showMessage("Connected \(provider.displayName)", "Saved \(record.email) and refreshing quota.")
    }

    // MARK: - Settings & Dialog Helpers

    @objc private func openSettings() {
        afterMenuCloses { [weak self] in self?.showSettings() }
    }

    private func showSettings() {
        if settingsWindow == nil {
            let view = PoolBarSettingsView(
                store: store,
                onStartDirectLogin: { [weak self] provider in self?.startDirectLogin(provider: provider) },
                onAutoDetectAll: { [weak self] in self?.runAutoDetectAll() },
                onImportLocalCLI: { [weak self] in
                    guard let self else { return }
                    let count = self.store.importLocalCLIAccounts()
                    self.showMessage(
                        "Local CLI Import",
                        count > 0
                            ? "Imported \(count) local account(s) from CLI, OMP, Hermes & Pi."
                            : "No local Codex, Claude, Copilot, Gemini, OMP, Hermes, Pi, OpenCode, Devin, Z.ai, Kimi, or Qwen credentials were found."
                    )
                },
                onImportLegacyServers: { [weak self] in
                    guard let self else { return }
                    let imported = self.store.importLegacyServerConfigs()
                    if imported.isEmpty {
                        self.showMessage(
                            "Import Existing Config",
                            "No new servers found in CLIProxyAPI-Statusbar or codex-lb-statusbar preferences."
                        )
                    } else {
                        let list = imported.map { "• \($0.name): \($0.baseURL) (from \($0.sourceApp))" }.joined(separator: "\n")
                        self.showMessage(
                            "Imported \(imported.count) Server(s)",
                            "\(list)\n\nClick Edit on each server to enter its dashboard password if authentication is enabled."
                        )
                    }
                },
                onPromptTotp: { [weak self] server in self?.promptForTotp(server) },
                onCheckUpdates: { [weak self] in self?.updater.checkForUpdates(interactive: true) }
            )
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 580),
                               styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            win.title = "PoolBar Settings"
            win.delegate = self
            win.appearance = preferredAppearance()
            win.isReleasedWhenClosed = false
            win.center()
            win.contentView = NSHostingView(rootView: view)
            settingsWindow = win
        }
        settingsWindow?.appearance = preferredAppearance()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func prompt(_ title: String, detail: String, value: String = "", save: String = "Save") -> String? {
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: save); alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func confirmAction(title: String, detail: String, confirmTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = detail
        alert.addButton(withTitle: confirmTitle); alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showMessage(_ title: String, _ detail: String) {
        afterMenuCloses {
            let alert = NSAlert()
            alert.messageText = title; alert.informativeText = detail
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}

@main
struct PoolBarMain {
    static func main() async {
        if PoolBarCLI.shouldHandle(arguments: CommandLine.arguments) {
            let code = await PoolBarCLI.run(arguments: CommandLine.arguments)
            exit(code)
        }
        let app = NSApplication.shared
        let delegate = PoolBarAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
