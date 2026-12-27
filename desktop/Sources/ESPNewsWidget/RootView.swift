//
//  RootView.swift — the glass shell, the header, and the story that opens.
//
//  The shell is frosted glass over the wallpaper. On it sit the header and
//  either the news (NewsView) or the learning tab. An opened story replaces
//  both until it is closed.
//

import AppKit
import SwiftUI

/// The two things the panel can be showing. There is no tab *bar*: on a 300 pt
/// panel a band of chrome for a control used twice a day is a poor trade, and
/// the header is already sitting there with a wordmark in it. So the wordmark
/// became the switcher.
enum Tab: String, CaseIterable {
    case news
    case learn

    var title: String {
        switch self {
        case .news:  return "News"
        case .learn: return "Learn"
        }
    }
}

struct RootView: View {

    @ObservedObject var store: DigestStore
    @ObservedObject var learn: LearnStore
    @ObservedObject var controller: PanelController
    @StateObject private var audio = AudioPlayer()
    @StateObject private var pager = TrackpadPager()
    @StateObject private var feedback = FeedbackStore()

    @State private var tab: Tab = .news

    /// Monotonic story position — see NewsView. Not an index into `articles`.
    @State private var position = 0
    /// Which story is open over the news, if any.
    @State private var openIndex: Int?

    /// Where the lead story is, so an opened story can grow out of it. Zero
    /// until the news has laid out — see CardFrameKey.
    @State private var cardRect: CGRect = .zero
    /// Whether the open story has finished growing to fill the panel.
    @State private var expanded = false
    /// Whether the pointer is over the widget.
    @State private var hovering = false

    /// The widget is in use: the pointer is on it, a story is open, or it
    /// floats above other windows. The glass is darker while this is true.
    private var active: Bool {
        hovering || openIndex != nil || controller.placement != .desktop
    }

    /// The coordinate space the lead story's frame is reported in. Named and
    /// not `.local`, because NewsView measures it and this view reads it.
    static let space = "widget"

    /// Opening is the moment worth dwelling on; leaving is not. Both are
    /// damped close to critical, because a whole screen that overshoots reads
    /// as a glitch.
    private static let expandAnim   = Animation.spring(response: 0.40, dampingFraction: 0.86)
    private static let collapseAnim = Animation.spring(response: 0.28, dampingFraction: 0.92)

    /// Paging is a short cross-fade from one story to the next.
    private static let pageAnim = Animation.easeOut(duration: 0.18)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // The glass: the wallpaper blurred, then tinted so text reads.
                // The tint darkens while the widget is in use.
                GlassBackground()
                Theme.bg.opacity(active ? Theme.glassTintActive : Theme.glassTint)
                    .animation(.easeOut(duration: 0.25), value: active)

                VStack(spacing: 0) {
                    header
                    if tab == .news {
                        news
                    } else {
                        LearnView(store: learn, audio: audio)
                    }
                }
                // An open story has no background of its own, so what is under
                // it fades out as the story grows and back in as it closes.
                .opacity(expanded ? 0 : 1)

                if tab == .news, let openIndex, openIndex < store.articles.count {
                    story(at: openIndex, panel: geo.size)
                }
            }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(CardFrameKey.self) { cardRect = $0 }
        }
        .onHover { hovering = $0 }
        // The window itself is transparent; this is the widget's real edge.
        .clipShape(RoundedRectangle(cornerRadius: Theme.shellRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.shellRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        )
        // The fifteen-minute countdown, as the panel's own edge. Over the
        // hairline rather than instead of it, so the unlit part of the run
        // still reads as an edge. Only while a session is actually running —
        // a full accent border sitting there permanently would turn the widget
        // into a bordered window.
        .overlay {
            if tab == .learn, learn.phase == .timer {
                TimerBorder(elapsed: learn.elapsedFraction)
            }
        }
        // NB: there is deliberately no drag gesture on the shell any more. It
        // used to move the panel from anywhere, which is incompatible with
        // pulling a verdict out of a badge — the shell's gesture won and the
        // whole widget slid instead. Dragging now lives on the header strip
        // alone; see the note there.
        .task { store.startPolling() }
        // Verdicts recorded on another client — or in an earlier session —
        // belong on the cards as soon as they are drawn.
        .task { await feedback.load(using: store.client) }
        // A poll can replace the deck wholesale; re-reading is cheap and keeps
        // a story that gained a verdict elsewhere from showing up unrated.
        .onChange(of: store.articles) {
            Task { await feedback.load(using: store.client) }
        }
        // Two fingers sideways pages the news, and walks stories when one is
        // open — the same thing the arrow keys and the nav buttons do, so
        // there is one idea of what "next" means rather than three.
        .onAppear {
            pager.trace = ProcessInfo.processInfo.environment["ESP_NEWS_TRACE_SCROLL"] != nil
            pager.onPage = { step($0) }
            pager.start()
        }
        .onDisappear { pager.stop() }
        // Every one of these is scoped to the news tab, and that is not
        // tidiness. The learning tab has a TextEditor in it: unscoped, the
        // space bar would flip a card instead of typing a space, and the arrow
        // keys would page the deck instead of moving the caret — while the
        // reader is mid-sentence, with the deck hidden behind the editor.
        // Returning .ignored is what lets the event reach the text view.
        .onKeyPress(.escape) {
            guard tab == .news, openIndex != nil else { return .ignored }
            close()
            return .handled
        }
        .onKeyPress(.leftArrow)  { newsOnly { step(-1) } }
        .onKeyPress(.rightArrow) { newsOnly { step(1)  } }
        .onKeyPress(.space)      { newsOnly { open()   } }
        // Tab switching. Done through onKeyPress rather than .keyboardShortcut
        // because that is the mechanism already proven to reach this panel —
        // the shortcut system routes through the main menu, which a borderless
        // NSPanel does not reliably own.
        .onKeyPress(KeyEquivalent("1"), phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            select(.news)
            return .handled
        }
        .onKeyPress(KeyEquivalent("2"), phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            select(.learn)
            return .handled
        }
    }

    /// Run `action` only on the news tab; otherwise let the key through.
    private func newsOnly(_ action: () -> Void) -> KeyPress.Result {
        guard tab == .news else { return .ignored }
        action()
        return .handled
    }

    private func select(_ next: Tab) {
        guard next != tab else { return }
        // Leaving news puts the story away and stops its narration — coming
        // back to a half-open story over a tab you were not on is the kind of
        // stale state that reads as a bug.
        if next == .learn {
            audio.stop()
            expanded = false
            openIndex = nil
        }
        tab = next
    }

    // MARK: - The story, grown out of the lead story
    //
    // The story does not arrive from an edge. It starts at the lead story's
    // exact rect and grows to fill the panel, fading in while the news under
    // it fades out. That makes it read as opening the thing you clicked.
    //
    // The two frames are the whole trick, and the order matters. The inner one
    // lays the story out at the *panel's* size, so its text is wrapped for
    // where it is going; the outer one is the window that grows, anchored top
    // left, with everything past it clipped away. Laying the story out at the
    // intermediate size instead would re-wrap every line on every frame, and
    // the headline would visibly reflow all the way open.
    //
    // This mirrors the firmware, where it falls out of LVGL clipping children
    // to their parent's rectangle; here it has to be asked for.

    @ViewBuilder
    private func story(at index: Int, panel: CGSize) -> some View {
        let full = CGRect(origin: .zero, size: panel)
        // Nothing to grow from: no stories, or a story opened before the news
        // has laid out. Opening at full size is right; growing out of the
        // top-left corner would not be.
        let target = (expanded || cardRect == .zero) ? full : cardRect

        DetailView(
            article: store.articles[index],
            index: index,
            client: store.client,
            onBack: close,
            audio: audio,
            feedback: feedback,
            panel: controller
        )
        .frame(width: panel.width, height: panel.height, alignment: .topLeading)
        .frame(width: target.width, height: target.height, alignment: .topLeading)
        .clipShape(
            RoundedRectangle(
                cornerRadius: expanded ? Theme.shellRadius : Theme.radius,
                style: .continuous
            )
        )
        .position(x: target.midX, y: target.midY)
        .opacity(expanded ? 1 : 0)
        .zIndex(2)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            tabSwitcher

            Spacer(minLength: 4)

            if tab == .news {
                refreshButton
            } else {
                // The streak is the learning tab's equivalent of freshness:
                // the one number worth seeing without opening anything.
                if let streak = learn.stats?.currentStreak, streak > 0 {
                    Text("\(streak) day\(streak == 1 ? "" : "s")")
                        .font(.system(size: Theme.captionSize))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(1)
                }
            }
        }
        .frame(height: 20)
        .padding(.horizontal, Theme.shellPad)
        .padding(.top, 15)
        .contentShape(Rectangle())
        // The header is the title bar. A borderless window has none, so this
        // strip is it: the one place a drag moves the panel rather than doing
        // something to a story. The refresh button inside it still takes its
        // own clicks — a Button's gesture outranks one on an ancestor.
        .gesture(controller.dragGesture())
        .contextMenu { headerMenu }
    }

    /// The two tab names are the switcher. The active one is white and
    /// semibold, the other is dimmed and regular.
    private var tabSwitcher: some View {
        HStack(spacing: 12) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { select(item) } label: {
                    Text(item.title)
                        .font(.system(size: Theme.textSize,
                                      weight: item == tab ? .semibold : .regular))
                        .foregroundStyle(item == tab ? Theme.text : Theme.textDim)
                }
                .buttonStyle(.plain)
                .help(item == .news ? "The digest (⌘1)" : "15-minute learning (⌘2)")
            }
        }
    }

    /// The digest's age, and the refresh button. There is no separate icon:
    /// clicking the age re-runs the pipeline, and the text reads "refreshing…"
    /// while it runs.
    private var refreshButton: some View {
        Button {
            Task { await store.rebuild() }
        } label: {
            Text(store.rebuilding ? store.statusText : (store.ageText ?? store.statusText))
                .font(.system(size: Theme.captionSize))
                .foregroundStyle(store.fetchFailed ? Theme.accent : Theme.textDim)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .disabled(store.rebuilding)
        .help("Re-run the pipeline (fetches new articles, ~30 s)")
    }

    @ViewBuilder
    private var headerMenu: some View {
        Button("Refresh now") { Task { await store.rebuild() } }
            .disabled(store.rebuilding)
        Button("Reload digest") { Task { await store.load() } }
        Divider()
        Picker("Placement", selection: $controller.placement) {
            ForEach(PanelController.Placement.allCases, id: \.self) { placement in
                Text(placement.title).tag(placement)
            }
        }
        Toggle("Open at Login", isOn: Binding(
            get: { LoginItem.isEnabled },
            set: { LoginItem.set($0) }
        ))
        .disabled(!LoginItem.available)
        Divider()
        Button("Quit") { NSApplication.shared.terminate(nil) }
    }

    // MARK: - News

    @ViewBuilder
    private var news: some View {
        if store.articles.isEmpty {
            emptyState
        } else {
            NewsView(articles: store.articles,
                     position: position,
                     feedback: feedback,
                     onOpen: { index in open(index) },
                     onStep: { delta in step(delta) })
        }
    }

    /// The article the lead story is showing.
    private var current: Int {
        let n = store.articles.count
        guard n > 0 else { return 0 }
        return ((position % n) + n) % n
    }

    // MARK: - Empty and error states

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: store.fetchFailed ? "wifi.exclamationmark" : "newspaper")
                .font(.system(size: 20))
                .foregroundStyle(Theme.textDim)
            Text(store.fetchFailed ? "Can't reach the backend" : "No stories yet")
                .font(.system(size: Theme.textSize, weight: .semibold))
                .foregroundStyle(Theme.text)
            // The cause is almost always one of two things: the server is not
            // running, or it is on a different port than this expects. Say
            // both rather than "error".
            Text(store.lastError ?? "Start it with `uv run esp-serve --port 8010`")
                .font(.system(size: Theme.captionSize))
                .foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center)
            Text(store.baseURL.absoluteString)
                .font(.system(size: Theme.captionSize, design: .monospaced))
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
            Button("Retry") { Task { await store.load() } }
                .buttonStyle(.plain)
                .font(.system(size: Theme.captionSize, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .padding(.top, 2)
        }
        .padding(Theme.shellPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Navigation

    /// Forward or back by `delta` stories. Works the same whether a story is
    /// open or not: with the news showing it changes the lead story, with a
    /// story open it walks to the next story and moves the news with it, so
    /// closing the story puts you where you actually are.
    private func step(_ delta: Int) {
        guard !store.articles.isEmpty else { return }
        audio.stop()
        withAnimation(Self.pageAnim) {
            position += delta
            if openIndex != nil { openIndex = current }
        }
    }

    private func open() { open(current) }

    private func open(_ index: Int) {
        guard openIndex == nil, !store.articles.isEmpty else { return }
        // Placed on the lead story first, then grown, in two steps: SwiftUI has to
        // render the collapsed state once for there to be anything to animate
        // from. Setting both in the same pass just appears at full size.
        expanded = false
        openIndex = index
        DispatchQueue.main.async {
            withAnimation(Self.expandAnim) { expanded = true }
        }
    }

    private func close() {
        // Leaving a story stops its narration — otherwise audio keeps playing
        // over news you are already paging through.
        audio.stop()
        withAnimation(Self.collapseAnim) { expanded = false }

        // The view can only be removed once it has finished shrinking, and
        // macOS 14 has no completion handler for withAnimation. The guard is
        // the point: reopening during the collapse leaves `expanded` true, and
        // without it this would fire anyway and close the story the reader has
        // just opened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            if !expanded { openIndex = nil }
        }
    }
}
