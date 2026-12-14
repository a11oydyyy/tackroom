import Combine

/// `@Published`, but only for real changes. Every view that reads the model is
/// worked out again each time it announces a change, and one click sets several
/// values that are often already what they should be (no document open, nothing
/// multi-selected): announcing those too made each click redraw the window
/// several times over.
@propertyWrapper
struct Changing<Value: Equatable> {
    private var value: Value

    init(wrappedValue: Value) { value = wrappedValue }

    @available(*, unavailable, message: "Only for properties of an ObservableObject class")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    static subscript<Owner: ObservableObject>(
        _enclosingInstance owner: Owner,
        wrapped _: ReferenceWritableKeyPath<Owner, Value>,
        storage storage: ReferenceWritableKeyPath<Owner, Self>
    ) -> Value where Owner.ObjectWillChangePublisher == ObservableObjectPublisher {
        get { owner[keyPath: storage].value }
        set {
            guard owner[keyPath: storage].value != newValue else { return }
            owner.objectWillChange.send()
            owner[keyPath: storage].value = newValue
        }
    }
}
