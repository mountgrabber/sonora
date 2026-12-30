//! When anything on a karaoke sheet moves with the song. Between those stretches every frame
//! would draw what the last one did, so the sheet sleeps through the gaps.

use std::time::Duration;

use lyrics::romanize::{Reading, Wording};
use music::LyricsLine;
use ui::Motion;

use super::verse::{Span, karaoke_tail, lyrics_parts, own_sung_end, sung_stretches};

/// How long before a stretch the sheet wakes, which covers a timer firing late. A sheet that is
/// awake draws until it has drawn past the end of the stretch, so it needs no such room there.
const EARLY: Duration = Duration::from_millis(10);

/// The stretches of a song in which something on its sheet moves, in order and apart.
pub(super) struct Stirs(Vec<Span>);

/// What the sheet does at one position of the song.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Stir {
    /// Something moves, or is about to.
    Now,
    /// Nothing moves for this long.
    In(Duration),
    /// Nothing moves until the song ends.
    Over,
}

impl Stirs {
    /// The stretches of `lines` as they are drawn in `reading`, with the pace limits of the lines
    /// and of the texts under them. They may be longer than what moves but never shorter.
    pub(super) fn new(lines: &[LyricsLine], reading: Reading, (pace, under): (f32, f32)) -> Self {
        let mut spans: Vec<Span> = Vec::new();
        for line in lines {
            let mut text = |wording: Wording, start: Duration, pace: f32| {
                if let Some(words) = wording.words {
                    let parts = lyrics_parts(wording.text, Some(words));
                    spans.extend(sung_stretches(&parts, start, words, pace));
                }
            };
            let stacked = reading.line(line);
            text(stacked.main, line.start, pace);
            if let Some(wording) = stacked.under {
                text(wording, line.start, under);
            }
            for lane in &line.secondary {
                let stacked = reading.lane(lane);
                text(stacked.main, lane.start, pace);
                if let Some(wording) = stacked.under {
                    text(wording, lane.start, under);
                }
            }
            let own = own_sung_end(line);
            // the line fades from its own end on and is drawn plain once its tail is over
            spans.extend(own.map(|end| (end, end + Motion::Control.span())));
            let moments = [Some(line.start), line.sung_end()]
                .into_iter()
                .chain([own.map(|end| end + karaoke_tail())])
                .chain(
                    line.secondary
                        .iter()
                        .flat_map(|lane| [Some(lane.start), lane.sung_end()]),
                );
            spans.extend(moments.flatten().map(|at| (at, at)));
        }
        spans.sort_unstable();
        let mut merged: Vec<Span> = Vec::new();
        for (start, end) in spans {
            let start = start.saturating_sub(EARLY);
            match merged.last_mut() {
                Some(last) if start <= last.1 => last.1 = last.1.max(end),
                _ => merged.push((start, end)),
            }
        }
        Self(merged)
    }

    /// What the sheet does at `position`.
    pub(super) fn at(&self, position: Duration) -> Stir {
        let next = self.0.partition_point(|&(_, end)| end < position);
        match self.0.get(next) {
            Some(&(start, _)) if start <= position => Stir::Now,
            Some(&(start, _)) => Stir::In(start - position),
            None => Stir::Over,
        }
    }
}
