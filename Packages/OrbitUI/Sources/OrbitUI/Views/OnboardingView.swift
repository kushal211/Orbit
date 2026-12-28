import SwiftUI
import OrbitCore

/// The first-run guide to Full Disk Access. It notices by itself when access is on.
public struct OnboardingView: View {
    let model: OrbitAppModel
    @Environment(\.palette) private var p
    @Environment(\.isStill) private var isStill
    public init(model: OrbitAppModel) { self.model = model }

    public var body: some View {
        let on = model.hasFullDiskAccess
        HStack(spacing: 48) {
            VStack(alignment: .leading, spacing: 0) {
                Text(on ? "Orbit can see your whole disk" : "Let Orbit see your whole disk").font(.system(size: 31, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(on ? "Full Disk Access is on. Scans now include every folder you own." : "macOS hides some folders, such as Mail, Safari and app containers, until you allow it. Without access Orbit still works, but skips them.")
                    .font(.system(size: 14.5)).lineSpacing(3).foregroundStyle(p.dim.color).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
                if !on {
                    VStack(alignment: .leading, spacing: 13) {
                        step(1, "Open System Settings with the button below.")
                        step(2, "Find Orbit in the list and turn its switch on.")
                        step(3, "macOS may ask to reopen Orbit. Then you are done.")
                    }
                    .padding(.top, 24)
                }
                HStack(spacing: 10) {
                    if on { Button("Start using Orbit") { model.finishOnboarding() }.buttonStyle(PrimaryButtonStyle()) } else {
                        Button("Open System Settings") { model.openAccessSettings() }.buttonStyle(PrimaryButtonStyle())
                        Button("Continue without it") { model.finishOnboarding() }.buttonStyle(GhostButtonStyle())
                    }
                }
                .padding(.top, 28)
                if !on {
                    Button("Orbit is not in the list? Show it in Finder and drag it there.") { model.reveal(Bundle.main.bundleURL) }.buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(p.dim.color).underline().padding(.top, 16)
                }
            }
            .frame(width: 400)
            OrbitRing(mode: on ? .complete(OrbitColor.good) : .idle) {
                if on { HubMessage(symbol: "checkmark", title: "Access is on") } else { switchCard }
            }
            .frame(width: 310, height: 310)
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(OrbitMotion.screen, value: on)
        .task { while !Task.isCancelled, !isStill { model.refreshAccess(); try? await Task.sleep(for: .seconds(1)) } }
    }

    private func step(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)").font(OrbitFont.number(13)).foregroundStyle(OrbitColor.onButton.color).frame(width: 23, height: 23).background(Circle().fill(OrbitColor.button.color))
            Text(t).font(.system(size: 14)).foregroundStyle(p.ink.color).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
    /// A small drawing of the switch to look for.
    private var switchCard: some View {
        VStack(spacing: 13) {
            HStack(spacing: 9) {
                OrbitMiniRing(segments: (0..<4).map { RingSegment(id: "\($0)", value: [4, 3, 2, 1.5][$0], color: OrbitColor.segment($0), label: "") }, thickness: 4.5).frame(width: 24, height: 24)
                Text("Orbit").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.ink.color)
                Spacer(minLength: 0)
                Capsule(style: .circular).fill(RGB(0x3E8BFF).color).frame(width: 34, height: 20).overlay(alignment: .trailing) { Circle().fill(.white).padding(2) }
            }
            .padding(.horizontal, 12).frame(width: 168, height: 46).panel(p, radius: 13)
            Text("Full Disk Access").font(.system(size: 12.5)).foregroundStyle(p.dim.color)
        }
        .accessibilityHidden(true)
    }
}
