import SwiftUI

/// First-run window: explains what Tact does, proves the trackpad can be
/// read, and walks through granting Accessibility. The checkmarks update live.
struct OnboardingView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                TactMark(size: 64)
                Text("Welcome to Tact").font(.title.weight(.semibold))
                Text("Turn the edges of your trackpad into controls.")
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 36).padding(.bottom, 20)

            EdgeLegend().padding(.horizontal, 40).padding(.bottom, 20)

            VStack(spacing: 12) {
                TrackpadStep(model: model)
                AccessibilityStep(model: model)
            }
            .padding(.horizontal, 32)

            Spacer(minLength: 16)

            HStack {
                Text("You can reopen this from the menu bar panel.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.permissions.isAccessibilityGranted {
                    Button("Done") { model.closeOnboarding() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Later") { model.closeOnboarding() }
                }
            }
            .padding(20)
        }
        .frame(width: 560, height: 600)
    }
}

private struct EdgeLegend: View {
    var body: some View {
        HStack(spacing: 16) {
            item("speaker.wave.2.fill", "Right edge", "Volume")
            item("sun.max.fill", "Left edge", "Brightness")
            item("light.max", "Top edge", "Keyboard light")
            item("square.stack.3d.up.fill", "Bottom edge", "Switch apps")
        }
    }

    private func item(_ icon: String, _ edge: String, _ what: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor).frame(height: 22)
            Text(what).font(.caption.weight(.medium))
            Text(edge).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Step 1: proves MultitouchSupport works. No permission is needed for this.
private struct TrackpadStep: View {
    let model: AppModel

    var body: some View {
        let detected = model.hasReceivedTouches
        StepCard(
                number: 1,
                title: "Trackpad",
                detail: model.isTouchAvailable
                    ? (detected ? "Touches detected. Tact can read your trackpad."
                                : "Rest a finger on your trackpad to test.")
                    : "Tact can't read the trackpad: \(model.touchUnavailableReason ?? "unknown error").",
                state: !model.isTouchAvailable ? .failed : (detected ? .done : .waiting)
            ) { EmptyView() }
    }
}

/// Step 2: Accessibility, which the event tap and frozen cursor need.
private struct AccessibilityStep: View {
    let model: AppModel

    var body: some View {
        let granted = model.permissions.isAccessibilityGranted
        StepCard(
            number: 2,
            title: "Accessibility",
            detail: granted
                ? "Granted. Thanks!"
                : "Lets Tact briefly pause scrolling and pointer movement while your finger is on an edge, so the page doesn't move under you. Tact never reads what you type or what's on screen.",
            state: granted ? .done : .waiting
        ) {
            if !granted {
                VStack(alignment: .leading, spacing: 6) {
                    Button("Open System Settings…") { model.permissions.requestAccessibility() }
                        .buttonStyle(.borderedProminent)
                    Text("Turn on the switch next to **Tact**. This window updates by itself.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
        }
    }
}

private struct StepCard<Extra: View>: View {
    enum State { case waiting, done, failed }
    let number: Int
    let title: String
    let detail: String
    let state: State
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(badgeColor.opacity(0.15)).frame(width: 30, height: 30)
                switch state {
                case .done: Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(.green)
                case .failed: Image(systemName: "xmark").font(.body.weight(.bold)).foregroundStyle(.red)
                case .waiting: Text("\(number)").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                extra()
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.5)))
        .animation(.easeInOut(duration: 0.2), value: state)
    }

    private var badgeColor: Color {
        switch state { case .done: .green; case .failed: .red; case .waiting: .accentColor }
    }
}
