const check = (condition, message) => { if (!condition) throw new Error(message); };

class RecordBase {
    constructor(value) { this.value = value; }
    m01() { return this.value + 1; }
    m02() { return this.value + 2; }
    m03() { return this.value + 3; }
    m04() { return this.value + 4; }
    m05() { return this.value + 5; }
    m06() { return this.value + 6; }
    m07() { return this.value + 7; }
    m08() { return this.value + 8; }
    m09() { return this.value + 9; }
    m10() { return this.value + 10; }
    m11() { return this.value + 11; }
    m12() { return this.value + 12; }
    sumBase() {
        return this.m01() + this.m02() + this.m03() + this.m04() +
            this.m05() + this.m06() + this.m07() + this.m08() +
            this.m09() + this.m10() + this.m11() + this.m12();
    }
}

class ExtendedRecord extends RecordBase {
    #scale;
    constructor(value, scale) {
        super(value);
        this.#scale = scale;
    }
    m13() { return this.value + 13; }
    m14() { return this.value + 14; }
    m15() { return this.value + 15; }
    m16() { return this.value + 16; }
    m17() { return this.value + 17; }
    m18() { return this.value + 18; }
    m19() { return this.value + 19; }
    m20() { return this.value + 20; }
    m21() { return this.value + 21; }
    m22() { return this.value + 22; }
    m23() { return this.value + 23; }
    m24() { return this.value + 24; }
    get scaled() { return this.value * this.#scale; }
    set scaled(value) { this.#scale = value / this.value; }
    total() {
        return super.sumBase() + this.m13() + this.m14() + this.m15() + this.m16() +
            this.m17() + this.m18() + this.m19() + this.m20() + this.m21() +
            this.m22() + this.m23() + this.m24();
    }
    static create(value) { return new ExtendedRecord(value, 3); }
    static kind() { return "extended"; }
}

const record = ExtendedRecord.create(2);
check(record instanceof ExtendedRecord && record instanceof RecordBase, "prototype chain");
check(record.m01() === 3 && record.m12() === 14, "base methods");
check(record.m13() === 15 && record.m24() === 26, "derived methods");
check(record.total() === 348, "method dispatch across full method set");
check(record.scaled === 6, "private field getter");
record.scaled = 10;
check(record.scaled === 10, "private field setter");
check(ExtendedRecord.kind() === "extended", "static method");
check(Object.getOwnPropertyNames(RecordBase.prototype).length >= 14, "prototype method inventory");

class Counter {
    #value = 0;
    increment() { return ++this.#value; }
    decrement() { return --this.#value; }
    get value() { return this.#value; }
}
const counter = new Counter();
check(counter.increment() === 1 && counter.increment() === 2, "private field mutation");
check(counter.decrement() === 1 && counter.value === 1, "private field read");
