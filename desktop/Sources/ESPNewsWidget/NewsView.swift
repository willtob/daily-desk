//
//  NewsView.swift — the digest on the glass: one story, then the page dots.
//
//  This replaced the deck of tinted cards. The widget now reads like the stock
//  ones beside it: text straight on the shell, one story at a time. The
//  interest area is a coloured dot, not a badge.
//
//  ── Position ──────────────────────────────────────────────────────────────
//
//  `position` is monotonic and may go negative. The story on show is
//  `articles[position mod count]`, so paging cycles in both directions and a
//  short digest repeats.
//
//  ── Rating ────────────────────────────────────────────────────────────────
//
//  The badge you pull to like or dislike a story is in the open story only
//  (DetailView). Here a recorded verdict shows as a small mark after the source.
//

import SwiftUI

struct NewsView: View {

    let articles: [Article]
    let position: Int
    @ObservedObject var feedback: FeedbackStore

    /// Open the story at this index into `articles`.
    let onOpen: (Int) -> Void
    /// Move this many stories forward, or back when negative.
    let onStep: (Int) -> Void

    /// Past this many stories the dots stop fitting and a counter replaces them.
    private static let maxDots = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            // A ZStack so the old and the new lead story overlap while they
            // cross-fade. In the VStack directly they would stack for a moment.
            ZStack(alignment: .topLeading) {
                LeadStory(article: articles[current],
                          verdict: feedback.verdict(for: articles[current].url)) {
                    onOpen(current)
                }
                // Reported so an opened story can grow out of this block.
                .background(
                    GeometryReader { lead in
                        Color.clear.preference(
                            key: CardFrameKey.self,
                            value: lead.frame(in: .named(RootView.space))
                        )
                    }
                )
                .id(current)
                .transition(.opacity)
            }
            // The story gets the height first, so the summary runs as long as
            // the panel allows before the spacer takes what is left.
            .layoutPriority(1)

            Spacer(minLength: 8)

            nav
        }
        .padding(.horizontal, Theme.shellPad)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    // MARK: - Nav

    private var nav: some View {
        HStack(spacing: 8) {
            navButton("chevron.left") { onStep(-1) }
            Spacer(minLength: 0)
            pageDots
            Spacer(minLength: 0)
            navButton("chevron.right") { onStep(1) }
        }
        .frame(height: 24)
        .padding(.top, 7)
    }

    private func navButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.text)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.glassButton))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var pageDots: some View {
        if articles.count > Self.maxDots {
            Text("\(current + 1) of \(articles.count)")
                .font(.system(size: Theme.captionSize))
                .foregroundStyle(Theme.textDim)
        } else {
            HStack(spacing: 5) {
                ForEach(0 ..< articles.count, id: \.self) { index in
                    Capsule()
                        .fill(index == current ? Theme.text : Color.white.opacity(0.42))
                        .frame(width: index == current ? 14 : 5, height: 5)
                }
            }
        }
    }

    // MARK: - Indexing

    /// The article on show.
    private var current: Int { wrap(position) }

    /// Positive modulo. `%` in Swift keeps the sign of the dividend, so a plain
    /// `p % n` runs off the front of the array when you page back past story one.
    private func wrap(_ p: Int) -> Int {
        let n = articles.count
        return ((p % n) + n) % n
    }
}

/// Where the lead story is, in the widget's coordinate space.
///
/// RootView reads this so an opened story grows out of the lead story and not
/// out of a corner. While two lead stories cross-fade both write to the key,
/// and `reduce` keeps the last frame that is not zero.
struct CardFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

// MARK: - The lead story

struct LeadStory: View {

    let article: Article
    var verdict: FeedbackStore.Verdict?
    let onOpen: () -> Void

    /// The most lines of summary the story shows.
    private static let summaryLines = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            HStack(spacing: 6) {
                Circle()
                    .fill(AreaStyle.forArticle(article).tint)
                    .frame(width: 7, height: 7)

                Text(article.source)
                    .font(.system(size: Theme.captionSize))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)

                if let verdict {
                    SlimeMark(mark: verdict.glyph, color: Theme.textDim)
                        .frame(width: 10, height: Theme.captionSize)
                }

                Spacer(minLength: 0)
            }
            .frame(height: 14)

            Text(article.title)
                .font(.system(size: Theme.headlineSize, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)

            if !article.summary.isEmpty {
                // Plain text on purpose. A few clipped lines of a longer summary
                // have no room for a bullet or a bold fragment. No fixed height:
                // on a short panel the summary gives up lines, not the headline.
                Text(Paragraphs.plain(article.summary))
                    .font(.system(size: Theme.textSize))
                    .foregroundStyle(Theme.textSoft)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .lineLimit(Self.summaryLines)
                    .padding(.top, 7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // The whole block opens the story, including the gaps between lines.
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}
