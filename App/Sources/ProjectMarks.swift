import SwiftUI

// What a project looks like wherever the app names one. Its page is `ProjectPage.swift`, and
// what is in it is `MissionKit/ProjectPlaces.swift`.

/// A project's mark: its initial on a quiet tile. It is grey, because colour in this app
/// says that something needs a person.
struct ProjectMark: View {
    let name: String
    let size: CGFloat

    private var initial: String { name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "\u{2022}" }

    var body: some View {
        Text(verbatim: initial)
            .font(.system(size: size * 0.52, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(Theme.tintStrong, in: .rect(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

/// How many things wait on the owner, in the one colour that means so.
struct NeedsBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(Theme.caption.weight(.semibold)).monospacedDigit()
            .foregroundStyle(Theme.attention)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Theme.attentionFill, in: .capsule)
            .accessibilityLabel("\(count) need you")
    }
}

extension Date {
    init(milliseconds: Int) { self.init(timeIntervalSince1970: Double(milliseconds) / 1000) }
}
