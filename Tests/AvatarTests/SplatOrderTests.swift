import Testing

struct SplatOrderTests {
    @Test("The order is from far to near, and equal depths keep their source order")
    func order() {
        #expect(SplatOrder.farToNear([1, 3, 2, 3, 0.5]) == [1, 3, 2, 0, 4])
        #expect(SplatOrder.farToNear([2, 2, 2]) == [0, 1, 2])
        #expect(SplatOrder.farToNear([]).isEmpty)
    }
}
