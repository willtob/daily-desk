//
//  DetailView.swift — one story, opened out of the lead story.
//
//  It has no background of its own. It sits on the same glass as the news it
//  grew out of, in the same white type, so opening a story does not change
//  what the widget looks like on the desktop.
//

import AppKit
import SwiftUI

struct DetailView: View {
    let article: Article
    let index: Int
    let client: NewsClient

    let onBack: () -> Void

    @ObservedObject var audio: AudioPlayer

    /// Nil in snapshots, which renders the badge exactly as it was before the
    /// pull existed. See AreaBadge.
    var feedback: FeedbackStore?

    /// The panel, so the strip beside the badge can move the window.
    ///
    /// An open story covers the header, which is the only other place a drag
    /// moves the panel — without this the widget would be pinned to the desk
    /// for as long as a story is open. Nil in snapshots.
    var panel: PanelController?

    /// See Scrollable — snapshot mode only.
    var scrollable = true

    private var isThisPlaying: Bool { audio.playingIndex == index }

    var body: some View {
        VStack(spacing: 0) {

            // Back and badge share the top row, which keeps the story's own
            // headline as the first thing you read.
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Theme.glassButton))
                }
                .buttonStyle(.plain)

                // The gap between the back button and the badge is the story
                // view's title bar. Deliberately a region of its own rather
                // than a gesture on the whole row: the badge is in this row,
                // and a drag on the row would be the same argument the window
                // drag has just been taken out of.
                if let panel {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: 22)
                        .contentShape(Rectangle())
                        .gesture(panel.dragGesture())
                        // A Spacer yields to the views around it; a Color does
                        // not, and this one was taking its width out of the
                        // badge — on a 252-point panel the label wrapped to two
                        // lines and made the row taller than the badge it is
                        // named for. Negative priority hands the strip whatever
                        // is left after the badge and the score have theirs.
                        .layoutPriority(-1)
                } else {
                    Spacer(minLength: 4)
                }

                // The badge you pull to rate a story. This is the only place
                // it lives: an open story is where a verdict is formed, because
                // it is the only view where the summary has been read.
                AreaBadge(article: article, feedback: feedback, client: client)

                Text(String(format: "%.2f", article.score))
                    .font(.system(size: Theme.captionSize).monospacedDigit())
                    .foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, Theme.shellPad)
            // Headroom, not styling. An upward pull anchors on the top edge of
            // the badge and reaches `SlimePull.headroom` above it; this row sat
            // twelve points from the top of the panel, which clips a dislike in
            // half exactly as it commits.
            .padding(.top, SlimePull.headroom)
            .padding(.bottom, 8)
            // As on the card: the blob is drawn over the story, not under it.
            .zIndex(1)

            Scrollable(scrollable) {
                VStack(alignment: .leading, spacing: 8) {

                    Text(article.title)
                        .font(.system(size: Theme.headlineSize, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(article.source)
                        .font(.system(size: Theme.captionSize))
                        .foregroundStyle(Theme.textDim)

                    Rectangle()
                        .fill(Theme.glassRule)
                        .frame(height: 0.5)
                        .padding(.vertical, 2)

                    // The empty case is real: a fetch failure leaves the RSS
                    // summary, and some feeds ship nothing worth showing.
                    if article.summary.isEmpty {
                        Text("(no summary in the feed)")
                            .font(.system(size: Theme.textSize))
                            .foregroundStyle(Theme.textDim)
                    } else {
                        // Blocks rather than one Text: the summary may carry
                        // bullets, and a marker has to sit outside the text
                        // column for wrapped lines to indent correctly.
                        SummaryBody(text: article.summary,
                                    size: Theme.textSize,
                                    color: Theme.textSoft)
                    }

                    // A Button rather than a Link: Link has no useful
                    // behaviour for a malformed url, and ImageRenderer draws
                    // it as a placeholder, which makes snapshots misleading.
                    if let url = URL(string: article.url) {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            HStack(spacing: 4) {
                                Text("Read the article")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(.system(size: Theme.captionSize, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, Theme.shellPad)
                .padding(.bottom, Theme.pad)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            // Opening a story always starts at the top, wherever the last one
            // was left. `id:` forces a fresh scroll view per article, which is
            // the cheapest way to get that.
            .id(article.id)

            listenButton
        }
    }

    private var listenButton: some View {
        Button {
            audio.toggle(index: index, using: client)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: buttonIcon)
                Text(buttonLabel)
            }
            .font(.system(size: Theme.captionSize, weight: .semibold))
            .foregroundStyle(audio.failed && !isThisPlaying ? Theme.textDim : Theme.text)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(Theme.glassButton)
        }
        .buttonStyle(.plain)
    }

    private var buttonIcon: String {
        if audio.isLoading            { return "waveform" }
        if isThisPlaying              { return "stop.fill" }
        if audio.failed               { return "exclamationmark.triangle" }
        return "play.fill"
    }

    private var buttonLabel: String {
        if audio.isLoading            { return "Synthesizing…" }
        if isThisPlaying              { return "Stop" }
        if audio.failed               { return "Audio failed" }
        return "Listen"
    }
}
