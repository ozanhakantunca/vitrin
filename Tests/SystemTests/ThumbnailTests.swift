import CoreGraphics
import Testing
@testable import VitrinSystem

@Test func thumbnailAspectFit() {
    #expect(ThumbnailMath.fit(source: CGSize(width: 400, height: 200), into: CGSize(width: 100, height: 100)) == CGSize(width: 100, height: 50))
    #expect(ThumbnailMath.fit(source: CGSize(width: 200, height: 400), into: CGSize(width: 100, height: 100)) == CGSize(width: 50, height: 100))
    #expect(ThumbnailMath.fit(source: CGSize(width: 20, height: 10), into: CGSize(width: 100, height: 100)) == CGSize(width: 20, height: 10))
    #expect(ThumbnailMath.fit(source: .zero, into: .zero) == CGSize(width: 1, height: 1))
}

@Test func thumbnailLRU() {
    var cache = ThumbnailLRU<Int, String>(capacity: 2)
    cache.set(1, "one"); cache.set(2, "two")
    #expect(cache.get(1) == "one")
    cache.set(3, "three")
    #expect(cache.get(2) == nil)
    #expect(cache.get(1) == "one")
    cache.set(3, "updated"); cache.set(4, "four")
    #expect(cache.get(1) == nil)
    #expect(cache.get(3) == "updated")
}

@Test func thumbnailLRUEvictsByCostButKeepsTheNewestEntry() {
    var cache = ThumbnailLRU<Int, String>(capacity: 10, costLimit: 100)
    cache.set(1, "a", cost: 40); cache.set(2, "b", cost: 40)
    #expect(cache.totalCost == 80 && cache.count == 2)
    cache.set(3, "c", cost: 40) // over the limit: the oldest goes
    #expect(cache.get(1) == nil && cache.get(2) == "b" && cache.totalCost == 80)
    cache.set(2, "b2", cost: 10) // replacing an entry replaces its cost
    #expect(cache.totalCost == 50)
    cache.set(4, "huge", cost: 500) // bigger than the whole budget: it alone stays
    #expect(cache.count == 1 && cache.get(4) == "huge" && cache.totalCost == 500)
    cache.remove(4)
    #expect(cache.totalCost == 0 && cache.count == 0)
    cache.set(5, "e", cost: 7); cache.removeAll()
    #expect(cache.totalCost == 0)
}

@Test func fullSizePreviewsDoNotFillTheThumbnailCache() {
    var cache = ThumbnailCache<String>()
    // A switcher session's worth of thumbnails…
    for id in 1...50 { cache.set(CGWindowID(id), "thumb\(id)", pixelWidth: 640, pixelHeight: 400) }
    // …then the user walks through every window with the full-size preview on (Retina 1440×900 windows).
    for id in 1...50 { cache.set(CGWindowID(id), "preview\(id)", pixelWidth: 2880, pixelHeight: 1800) }
    #expect(cache.previews.count <= 4)
    #expect(cache.previews.totalCost <= 4 * 2880 * 1800 * 4)
    #expect(cache.thumbnails.count == 50)
    // The newest previews are served; older windows fall back to their thumbnail.
    #expect(cache.get(50) == "preview50")
    #expect(cache.get(1) == "thumb1")
    // A newer small capture replaces a stale preview.
    cache.set(50, "fresh", pixelWidth: 640, pixelHeight: 400)
    #expect(cache.get(50) == "fresh")
    cache.remove(49)
    #expect(cache.get(49) == nil)
    cache.removeAll()
    #expect(cache.get(1) == nil && cache.thumbnails.count == 0 && cache.previews.count == 0)
}

@Test func previewCacheIsBoundedByBytesForVeryLargeWindows() {
    var cache = ThumbnailCache<String>()
    // 6K windows are 80 MB each: fewer than four fit the byte budget.
    for id in 1...4 { cache.set(CGWindowID(id), "p\(id)", pixelWidth: 6016, pixelHeight: 3384) }
    #expect(cache.previews.totalCost <= 256 << 20)
    #expect(cache.previews.count == 3 && cache.get(4) == "p4" && cache.get(1) == nil)
}
