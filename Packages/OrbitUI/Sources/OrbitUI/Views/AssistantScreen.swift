import SwiftUI
import OrbitCore

struct AssistantScreen: View {
    let app: OrbitAppModel
    @State private var draft = ""
    @FocusState private var typing: Bool
    @Environment(\.palette) private var p
    @Environment(\.isStill) private var isStill
    private var bot: any AssistantViewModel { app.assistant }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: SectionID.assistant.title, subtitle: SectionID.assistant.subtitle) {
                if !bot.messages.isEmpty { Button("New chat") { bot.clear() }.buttonStyle(GhostButtonStyle()) }
            }
            Group {
            if case .unavailable(let why) = bot.availability {
                VStack(spacing: 12) {
                    OrbitRing(mode: .idle) { HubMessage(symbol: "bubble.left.and.exclamationmark.bubble.right", title: "Not available") }.frame(width: 260, height: 260)
                    Text(why).font(OrbitFont.body).foregroundStyle(p.dim.color).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if bot.messages.isEmpty { welcome } else { chat }
                composer
            }
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .onAppear { if !isStill { typing = true } }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("What would you like to know?").font(.system(size: 21, weight: .bold, design: .rounded)).foregroundStyle(p.ink.color)
            VStack(spacing: 2) {
                ForEach(bot.suggestions, id: \.self) { s in
                    Button { bot.send(s) } label: {
                        HStack { Text(s).font(.system(size: 14, weight: .medium)).foregroundStyle(p.ink.color); Spacer(); Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(p.dim.color) }
                            .padding(.horizontal, 16).frame(height: 46).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    if s != bot.suggestions.last { Rectangle().fill(p.line).frame(height: 1).padding(.leading, 16) }
                }
            }
            .panel(p)
            Text("Answers come from this Mac and stay on it. They can be wrong, so check the list before you remove anything.").font(.system(size: 12.5)).foregroundStyle(p.dim.color)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var chat: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(bot.messages) { m in bubble(m) }
                if bot.isResponding, bot.messages.last?.role == .user { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking").font(.system(size: 13)).foregroundStyle(p.dim.color) } }
            }
            .padding(.vertical, 6)
        }
        .defaultScrollAnchor(.bottom).scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private func bubble(_ m: AssistantMessage) -> some View {
        if m.role == .user {
            Text(m.text).font(.system(size: 14)).foregroundStyle(OrbitColor.onButton.color).textSelection(.enabled).padding(.horizontal, 15).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(LinearGradient(colors: [OrbitColor.button.mixed(.white, 0.2).color, OrbitColor.button.color], startPoint: .top, endPoint: .bottom)))
                .padding(.leading, 90).frame(maxWidth: .infinity, alignment: .trailing).accessibilityLabel("You: \(m.text)")
        } else {
            VStack(alignment: .leading, spacing: 11) {
                Text(m.text).font(.system(size: 14)).lineSpacing(3).foregroundStyle(p.ink.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if !m.links.isEmpty { HStack(spacing: 8) { ForEach(m.links) { l in Button { app.open(l.section, groupID: l.groupID) } label: { Label(l.title, systemImage: l.section.symbol) }.buttonStyle(GhostButtonStyle(compact: true)) } } }
            }
            .padding(16).panel(p).padding(.trailing, 70).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $draft, prompt: Text("Ask about this Mac").foregroundStyle(p.dim.color), axis: .vertical).textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...5).focused($typing).onSubmit(send).padding(.vertical, 7).accessibilityLabel("Message")
            Button(action: bot.isResponding ? { bot.stop() } : send) {
                Image(systemName: bot.isResponding ? "stop.fill" : "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(OrbitColor.onButton.color).frame(width: 30, height: 30).background(Circle().fill(OrbitColor.button.color))
            }
            .buttonStyle(PressStyle()).disabled(!bot.isResponding && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).opacity(!bot.isResponding && draft.isEmpty ? 0.45 : 1)
            .accessibilityLabel(bot.isResponding ? "Stop answering" : "Send")
        }
        .padding(.leading, 17).padding(.trailing, 6).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 21, style: .continuous).fill(p.isDark ? Color.black.opacity(0.2) : .white))
        .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(typing ? OrbitColor.segments[3].color.opacity(0.8) : p.line, lineWidth: typing ? 1.5 : 1))
    }
    private func send() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !bot.isResponding else { return }
        draft = ""; bot.send(t)
    }
}
