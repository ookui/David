import Foundation
import Testing
@testable import David

@Suite("复盘片段选择")
struct ClipStripTests {
    private func clip(_ start: Double, _ status: ReviewStatus = .kept) -> Highlight {
        var item = Highlight(sourceID: UUID(), start: start, end: start + 10)
        item.status = status
        return item
    }

    @Test func tacticsAndTechniqueProgressAreSeparate() {
        var item = clip(0)
        #expect(!item.isReviewed(technique: true) && !item.isReviewed(technique: false))
        var note = Moment(time: 2)
        note.topic = .posture
        item.moments = [note]
        #expect(item.isReviewed(technique: true))
        #expect(!item.isReviewed(technique: false))
        // An empty mark is a bookmark, not a finished review.
        var marked = clip(0)
        marked.moments = [Moment(time: 1)]
        #expect(!marked.isReviewed(technique: false))
        note.topic = .support
        marked.moments = [note]
        #expect(marked.isReviewed(technique: false))
    }

    @Test func filtersKeepTheCurrentClipAndDropOtherPlayers() {
        var done = clip(0), star = clip(20)
        var note = Moment(time: 2)
        note.topic = .support
        done.moments = [note]
        star.favorite = true
        let other = clip(40, .excluded), pending = clip(60, .pending)
        let all = [done, star, other, pending]
        func ids(_ filter: ClipFilter, _ current: Highlight) -> [UUID] {
            ClipStrip.clips(all, filter: filter, technique: false, current: current.id).map(\.id)
        }
        #expect(ids(.all, done) == [done.id, star.id, pending.id])
        #expect(ids(.todo, star) == [star.id, pending.id])
        #expect(ids(.todo, done) == [done.id, star.id, pending.id])
        #expect(ids(.done, done) == [done.id])
        #expect(ids(.favorite, star) == [star.id])
        #expect(ids(.all, other).contains(other.id))
    }
}
