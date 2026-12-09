import Foundation

struct LRUCache<Key: Hashable, Value> {
    fileprivate struct Node {
        var key: Key
        var value: Value
        var prev: Int
        var next: Int
    }

    let capacity: Int
    private var nodes: [Node] = []
    private var indexByKey: [Key: Int] = [:]
    private var head = -1
    private var tail = -1

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { indexByKey.count }

    func contains(_ key: Key) -> Bool { indexByKey[key] != nil }

    mutating func get(_ key: Key) -> Value? {
        guard let index = indexByKey[key] else { return nil }
        moveToFront(index)
        return nodes[index].value
    }

    mutating func put(_ value: Value, for key: Key) {
        if let index = indexByKey[key] {
            nodes[index].value = value
            moveToFront(index)
            return
        }
        if let reused = freeIndices.popLast() {
            nodes[reused] = Node(key: key, value: value, prev: -1, next: head)
            if head != -1 { nodes[head].prev = reused } else { tail = reused }
            head = reused
            indexByKey[key] = reused
            return
        }
        if nodes.count < capacity {
            let index = nodes.count
            nodes.append(Node(key: key, value: value, prev: -1, next: head))
            if head != -1 { nodes[head].prev = index } else { tail = index }
            head = index
            indexByKey[key] = index
            return
        }
        let evicted = tail
        indexByKey.removeValue(forKey: nodes[evicted].key)
        nodes[evicted].key = key
        nodes[evicted].value = value
        indexByKey[key] = evicted
        moveToFront(evicted)
    }

    mutating func evictOldest() -> (key: Key, value: Value)? {
        guard tail != -1 else { return nil }
        let oldest = tail
        let evicted = (nodes[oldest].key, nodes[oldest].value)
        removeNode(at: oldest)
        return evicted
    }

    @discardableResult
    mutating func removeValue(forKey key: Key) -> Value? {
        guard let index = indexByKey[key] else { return nil }
        let removed = nodes[index].value
        removeNode(at: index)
        return removed
    }

    mutating func removeAll() {
        nodes.removeAll(keepingCapacity: true)
        indexByKey.removeAll(keepingCapacity: true)
        freeIndices.removeAll(keepingCapacity: true)
        head = -1
        tail = -1
    }

    private var freeIndices: [Int] = []

    private mutating func removeNode(at index: Int) {
        let key = nodes[index].key
        indexByKey.removeValue(forKey: key)
        let prev = nodes[index].prev
        let next = nodes[index].next
        if prev != -1 { nodes[prev].next = next } else { head = next }
        if next != -1 { nodes[next].prev = prev } else { tail = prev }
        nodes[index].prev = -1
        nodes[index].next = -1
        freeIndices.append(index)
    }

    private mutating func moveToFront(_ index: Int) {
        guard index != head else { return }
        let prev = nodes[index].prev
        let next = nodes[index].next
        if prev != -1 { nodes[prev].next = next }
        if next != -1 { nodes[next].prev = prev } else { tail = prev }
        nodes[index].prev = -1
        nodes[index].next = head
        if head != -1 { nodes[head].prev = index }
        head = index
    }
}

extension LRUCache: Sendable where Key: Sendable, Value: Sendable {}
extension LRUCache.Node: Sendable where Key: Sendable, Value: Sendable {}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}
