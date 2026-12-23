/// One value and what it was made for: asked with another key, it is made again.
struct KeyedCache<Value> {
    private(set) var key: String?
    private(set) var value: Value?

    mutating func value(for key: String, make: () -> Value) -> Value {
        if let value, self.key == key { return value }
        let made = make()
        self.key = key
        value = made
        return made
    }

    mutating func clear() { self = KeyedCache() }
}
