const check = (condition, message) => { if (!condition) throw new Error(message); };
const same = (actual, expected, message) => check(Object.is(actual, expected), `${message}: ${actual} !== ${expected}`);

// Coercion, evaluation order, and abrupt completion.
let trace = [];
const coercible = { valueOf() { trace.push("valueOf"); return 12; }, toString() { trace.push("toString"); return "12"; } };
same(+coercible, 12, "numeric coercion");
check(trace.join() === "valueOf", "valueOf precedes toString for numeric coercion");
trace = [];
same(`${coercible}`, "12", "template coercion");
check(trace.join() === "toString", "template string coercion");
let conversions = 0;
const once = { [Symbol.toPrimitive](hint) { conversions++; return hint === "number" ? 5 : "five"; } };
same(+once, 5, "Symbol.toPrimitive numeric hint");
same(String(once), "five", "Symbol.toPrimitive string hint");
same(conversions, 2, "primitive conversion count");
let keyOrder = [];
const key = { [Symbol.toPrimitive]() { keyOrder.push("key"); return "x"; } };
const target = { set x(v) { keyOrder.push(`set${v}`); } };
target[key] = 3;
check(keyOrder.join("/") === "key/set3", "computed key is converted before setter call");

// Destructuring defaults, rest, nested patterns, and iterator closing.
let defaultCalls = 0;
const [a = ++defaultCalls, b = ++defaultCalls] = [undefined, null];
same(a, 1, "undefined uses destructuring default");
same(b, null, "null does not use destructuring default");
same(defaultCalls, 1, "defaults evaluated lazily");
const {p: renamed, absent = 9, ...remaining} = {p: 2, q: 3, r: 4};
check(renamed === 2 && absent === 9 && remaining.q === 3 && !("p" in remaining), "object rest and rename");
const [[nested], ...tail] = [[7], 8, 9];
check(nested === 7 && tail.join() === "8,9", "nested array destructuring");
let closed = false;
const iterable = {
    [Symbol.iterator]() {
        let n = 0;
        return {
            next() { return {value: ++n, done: false}; },
            return() { closed = true; return {done: true}; },
        };
    },
};
const [first] = iterable;
same(first, 1, "iterator destructuring value");
check(closed, "destructuring closes unfinished iterator");

// Iterator protocol and mutation during traversal.
const custom = {
    *[Symbol.iterator]() { yield "a"; yield "b"; yield "c"; },
};
check([...custom].join("") === "abc", "custom iterable spread");
const iterator = custom[Symbol.iterator]();
check(iterator.next().value === "a" && iterator.next().value === "b", "manual iterator progression");
check(iterator.next().value === "c" && iterator.next().done, "manual iterator completion");
const array = [1, 2, 3];
const visited = [];
array.forEach((v, i) => { visited.push(v); if (i === 0) array[1] = 20; });
check(visited.join() === "1,20,3", "forEach reads changed values when visited");
const growing = [1];
const growthSeen = [];
growing.forEach(v => { growthSeen.push(v); growing.push(2); });
check(growthSeen.join() === "1", "forEach snapshots initial length");

// Prototypes, descriptors, and property-key ordering.
const proto = {inherited: 4};
const child = Object.create(proto);
child.own = 5;
check(child.inherited === 4 && child.hasOwnProperty("own") && !child.hasOwnProperty("inherited"), "prototype ownership");
check(Object.getPrototypeOf(child) === proto, "prototype identity");
Object.setPrototypeOf(child, null);
check(child.inherited === undefined && Object.getPrototypeOf(child) === null, "null prototype transition");
const descriptorObject = {};
Object.defineProperty(descriptorObject, "locked", {value: 1, configurable: false, writable: true});
let redefineFailed = false;
try { Object.defineProperty(descriptorObject, "locked", {configurable: true}); } catch (_) { redefineFailed = true; }
check(redefineFailed && descriptorObject.locked === 1, "non-configurable descriptor cannot be relaxed");
const ordered = {z: 0, 10: 10, 2: 2, a: 1};
check(Reflect.ownKeys(ordered).join("|") === "2|10|z|a", "integer keys precede strings in insertion order");
const symbolA = Symbol("a");
ordered[symbolA] = 7;
check(Reflect.ownKeys(ordered)[4] === symbolA && Object.keys(ordered).length === 4, "symbols are own keys but not Object.keys");

// Proxy invariants and reflective operations.
const sealed = Object.freeze({value: 3});
const liar = new Proxy(sealed, {get() { return 4; }});
let invariantCaught = false;
try { void liar.value; } catch (e) { invariantCaught = e instanceof TypeError; }
check(invariantCaught, "proxy cannot lie about frozen data property");
const log = [];
const watched = new Proxy({x: 1}, {
    get(t, k, r) { log.push(`get:${String(k)}`); return Reflect.get(t, k, r); },
    set(t, k, v, r) { log.push(`set:${String(k)}`); return Reflect.set(t, k, v, r); },
    ownKeys(t) { log.push("keys"); return Reflect.ownKeys(t); },
});
watched.x = watched.x + 1;
Reflect.ownKeys(watched);
check(log.join("/") === "get:x/set:x/keys" && watched.x === 2, "proxy trap sequence and Reflect forwarding");
const revokedPair = Proxy.revocable({}, {});
revokedPair.revoke();
let revokedCaught = false;
try { revokedPair.proxy.x; } catch (e) { revokedCaught = e instanceof TypeError; }
check(revokedCaught, "revoked proxy rejects access");

// Map and Set iteration semantics, object identity, and mutation.
const objectKey1 = {};
const objectKey2 = {};
const map = new Map([[objectKey1, "one"], [objectKey2, "two"]]);
check(map.get(objectKey1) === "one" && map.get({}) === undefined, "Map compares object keys by identity");
const keysSeen = [];
for (const k of map.keys()) { keysSeen.push(map.get(k)); if (k === objectKey1) map.set("later", "three"); }
check(keysSeen.join() === "one,two,three", "Map iterator observes entries appended during iteration");
const set = new Set([1, 2, 3]);
const setSeen = [];
for (const v of set) { setSeen.push(v); if (v === 1) { set.delete(2); set.add(4); } }
check(setSeen.join() === "1,3,4", "Set iteration observes deletion and later insertion");
const mapCopy = new Map(map);
map.clear();
check(map.size === 0 && mapCopy.size === 3 && mapCopy.get("later") === "three", "Map copy is independent");

// Strings, Unicode, regex capture behavior, and replacement callbacks.
const astral = "A\u{1f680}Z";
check([...astral].length === 3 && astral.length === 4, "string iterator uses code points while length uses UTF-16 units");
check(astral.slice(1, 3).length === 2 && astral.codePointAt(1) === 0x1f680, "surrogate pair slicing and code point");
check("\u212b".normalize("NFD") === "A\u030a", "canonical Unicode decomposition");
check("straße".includes("ß") && "abc".startsWith("a") && "abc".endsWith("c"), "string search predicates");
const regex = /(?<word>[a-z]+)(\d+)?/gi;
const match = regex.exec("Abc42");
check(match[0] === "Abc42" && match.groups.word === "Abc" && match[2] === "42", "named and numbered capture groups");
check(regex.lastIndex === 5 && regex.exec("Abc42") === null && regex.lastIndex === 0, "global regexp lastIndex reset");
const replaced = "a1 b2".replace(/([a-z])(\d)/g, (all, letter, digit, offset) => `${letter.toUpperCase()}${Number(digit) + offset}`);
check(replaced === "A1 B5", "replace callback arguments and offsets");
check("x💩y".replaceAll("💩", "!") === "x!y", "replaceAll with astral search string");

// Numeric corner cases and typed-array coercion.
check(Number.parseInt("0x20", 16) === 32 && Number.parseFloat("-1.25e2tail") === -125, "numeric parsers");
check(Number.isNaN(Number("not a number")) && Number("  ") === 0, "Number conversion of invalid and blank strings");
check(Math.trunc(-2.9) === -2 && Math.sign(-0) === -0, "truncation and signed sign");
check((2 ** 53) + 1 === 2 ** 53, "integer precision boundary");
const int8 = new Int8Array([127, 128, 255, 256, -129]);
check([...int8].join() === "127,-128,-1,0,127", "signed integer typed-array wrapping");
const floats = new Float32Array([Math.PI]);
check(floats[0] !== Math.PI && Math.abs(floats[0] - Math.PI) < 1e-6, "Float32 rounding");
const data = new DataView(new ArrayBuffer(4));
data.setInt16(0, -1234, true);
check(data.getInt16(0, true) === -1234 && data.getUint8(0) === 0x2e, "DataView signed little-endian storage");
let rangeCaught = false;
try { data.getUint32(1); } catch (e) { rangeCaught = e instanceof RangeError; }
check(rangeCaught, "DataView out-of-range access");

// Classes, super dispatch, private fields, and static inheritance.
class Base {
    constructor(value) { this.value = value; }
    get doubled() { return this.value * 2; }
    describe() { return `base:${this.value}`; }
    static kind() { return "base"; }
}
class Derived extends Base {
    #secret = 11;
    constructor(value) { super(value); this.extra = 3; }
    describe() { return `${super.describe()}:derived:${this.#secret}`; }
    reveal() { return this.#secret; }
    static kind() { return `${super.kind()}-derived`; }
}
const derived = new Derived(8);
check(derived.doubled === 16 && derived.describe() === "base:8:derived:11", "inherited getter and super method");
check(derived.reveal() === 11 && Derived.kind() === "base-derived", "private field and static super");
check(derived instanceof Derived && derived instanceof Base, "inheritance instanceof chain");
let privateCaught = false;
try { Derived.prototype.reveal.call({}); } catch (e) { privateCaught = e instanceof TypeError; }
check(privateCaught, "private fields reject incompatible receivers");

// Closures, recursion, and mutation isolation.
function makeCounter(start) {
    let value = start;
    return {next: () => ++value, current: () => value};
}
const leftCounter = makeCounter(0);
const rightCounter = makeCounter(10);
check(leftCounter.next() === 1 && rightCounter.next() === 11 && leftCounter.current() === 1, "independent closure environments");
function factorial(n) { return n < 2 ? 1 : n * factorial(n - 1); }
check(factorial(10) === 3628800, "recursive function call");
const makeAdder = x => y => x + y;
const adders = [makeAdder(1), makeAdder(5), makeAdder(9)];
check(adders.map(f => f(2)).join() === "3,7,11", "nested closure capture");
let loopClosures = [];
for (let i = 0; i < 4; i++) loopClosures.push(() => i);
check(loopClosures.map(f => f()).join() === "0,1,2,3", "per-iteration lexical binding");

// JSON, cloning-like round trips, and cyclic structure rejection.
const jsonValue = {n: 2, list: [true, null, "x"], nested: {ok: false}};
const encoded = JSON.stringify(jsonValue);
const decoded = JSON.parse(encoded);
check(decoded.n === 2 && decoded.list[2] === "x" && decoded.nested.ok === false, "nested JSON round trip");
const jsonOrder = JSON.stringify({b: 1, a: 2});
check(jsonOrder === '{"b":1,"a":2}', "JSON preserves string property order");
const cyclic = {}; cyclic.self = cyclic;
let cycleCaught = false;
try { JSON.stringify(cyclic); } catch (e) { cycleCaught = e instanceof TypeError; }
check(cycleCaught, "JSON rejects cyclic structures");
const omitted = JSON.stringify({a: undefined, b: function(){}, c: null});
check(omitted === '{"c":null}', "JSON omits unsupported object values");

// Error objects and finally precedence.
const error = new TypeError("bad input");
check(error instanceof Error && error.name === "TypeError" && error.message === "bad input", "Error subclass fields");
let finallyTrace = [];
function finallyReturn() { try { return 1; } finally { finallyTrace.push("cleanup"); } }
check(finallyReturn() === 1 && finallyTrace[0] === "cleanup", "finally executes before return completes");
function finallyOverride() { try { throw new Error("old"); } finally { return "new"; } }
check(finallyOverride() === "new", "return from finally overrides throw");
let caughtName = "";
try { throw new RangeError("range"); } catch (e) { caughtName = e.name; } finally { finallyTrace.push("caught"); }
check(caughtName === "RangeError" && finallyTrace[1] === "caught", "catch and finally ordering");

// Promise chaining, assimilation, rejection recovery, and queue order.
let promiseTrace = [];
Promise.resolve(2)
    .then(v => { promiseTrace.push(`first${v}`); return v + 3; })
    .then(v => { promiseTrace.push(`second${v}`); return Promise.resolve(v * 2); })
    .then(v => { promiseTrace.push(`third${v}`); });
Promise.reject("problem")
    .catch(reason => { promiseTrace.push(`caught:${reason}`); return 7; })
    .then(v => { promiseTrace.push(`recovered:${v}`); });
check(promiseTrace.length === 0, "Promise callbacks are deferred");
// The C test runner drains jobs after this script; a final queued callback records the chain.
Promise.resolve().then(() => {
    check(promiseTrace.join("|") === "first2|caught:problem|second5|recovered:7|third10", "Promise FIFO chain and assimilation");
});
