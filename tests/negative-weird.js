const check = (condition, message) => { if (!condition) throw new Error(message); };
const throws = (fn, ctor, message) => {
    let caught;
    try { fn(); } catch (e) { caught = e; }
    check(caught instanceof ctor, message + (caught ? ` (got ${caught.name})` : " (did not throw)"));
};

// Invalid syntax must fail during parsing, not quietly execute as a script.
for (const source of [
    "let = ;",
    "function ( {",
    "return 1;",
    "break;",
    "continue;",
    "class Broken { #field; #field; }",
    "const value = { ...null, ...undefined };", // object spread is valid; checked below separately
]) {
    if (source.startsWith("const value")) continue;
    throws(() => (0, eval)(source), SyntaxError, `invalid source rejected: ${source}`);
}
check(new Function("return ({ ...null, ...undefined }).x")() === undefined, "object spread ignores nullish values");
throws(() => new Function("'use strict'; const x = 1; x = 2;")(), TypeError, "const assignment fails at runtime in strict mode");
throws(() => new Function("let x; let x;"), SyntaxError, "duplicate lexical declaration is early error");
throws(() => new Function("'use strict'; with ({}) {}"), SyntaxError, "strict mode rejects with");
throws(() => new Function("'use strict'; function f(a, a) {}"), SyntaxError, "strict mode rejects duplicate parameters");
throws(() => new Function("class C { #x; m() { return this.#y; } }"), SyntaxError, "undeclared private name is early error");
throws(() => new Function("const f = (a, a) => a;"), SyntaxError, "arrow duplicate parameter early error");

// Runtime type errors from invalid operations and receiver mismatches.
throws(() => null.x, TypeError, "property access on null");
throws(() => undefined.x, TypeError, "property access on undefined");
throws(() => (1)(), TypeError, "calling a number");
throws(() => new (() => 1)(), TypeError, "arrow functions are not constructors");
throws(() => Reflect.apply(3, null, []), TypeError, "Reflect.apply requires callable target");
throws(() => Object.create(1), TypeError, "Object.create rejects primitive prototype");
throws(() => Object.setPrototypeOf({}, 1), TypeError, "setPrototypeOf rejects primitive prototype");
throws(() => Object.defineProperty({}, "x", null), TypeError, "descriptor must be object");
throws(() => Object.defineProperty({}, "x", {get: 1}), TypeError, "getter must be callable");
throws(() => Object.defineProperty({}, "x", {get() {}, set() {}, value: 1}), TypeError, "accessor and data descriptor conflict");
throws(() => new Map([1]), TypeError, "Map entry must be an object");

// Iterator protocol errors and guaranteed iterator closing.
throws(() => [...{[Symbol.iterator]: 4}], TypeError, "iterator method must be callable");
throws(() => [...{[Symbol.iterator]() { return 4; }}], TypeError, "iterator method must return object");
throws(() => [...{[Symbol.iterator]() { return {next: 1}; }}], TypeError, "iterator next must be callable");
let returnCalled = false;
const brokenIterator = {
    [Symbol.iterator]() {
        return {
            next() { return {value: undefined, done: false}; },
            return() { returnCalled = true; return {}; },
        };
    },
};
throws(() => { const [x = (() => { throw new Error("default"); })()] = brokenIterator; void x; }, Error, "destructuring closes iterator after default throws");
check(returnCalled, "destructuring attempts iterator close on abrupt completion");
let closeTrace = [];
const closingIterable = {
    [Symbol.iterator]() {
        let count = 0;
        return {
            next() { return {value: ++count, done: false}; },
            return() { closeTrace.push("close"); return {done: true}; },
        };
    },
};
try { for (const n of closingIterable) { if (n === 2) break; } } catch (_) {}
check(closeTrace.join() === "close", "break closes iterator");

// Proxy invariants are not advisory: a trap cannot violate target constraints.
const nonConfigurable = {};
Object.defineProperty(nonConfigurable, "x", {value: 1, configurable: false, writable: false});
throws(() => new Proxy(nonConfigurable, {get() { return 2; }}).x, TypeError, "get trap cannot change frozen value");
throws(() => Reflect.set(new Proxy(nonConfigurable, {set() { return true; }}), "x", 2), TypeError, "set trap cannot claim frozen write");
throws(() => Reflect.ownKeys(new Proxy(nonConfigurable, {ownKeys() { return []; }})), TypeError, "ownKeys cannot omit nonconfigurable key");
throws(() => Reflect.getOwnPropertyDescriptor(new Proxy(nonConfigurable, {getOwnPropertyDescriptor() { return undefined; }}), "x"), TypeError, "descriptor trap cannot hide nonconfigurable key");
throws(() => Reflect.preventExtensions(new Proxy({}, {preventExtensions() { return true; }})), TypeError, "preventExtensions trap must actually prevent extensions");
const revocable = Proxy.revocable({}, {});
revocable.revoke();
throws(() => Reflect.ownKeys(revocable.proxy), TypeError, "revoked proxy rejects reflection");
throws(() => Object.prototype.toString.call(revocable.proxy), TypeError, "revoked proxy rejects tag inspection");

// Read-only/frozen structures and exotic property behavior.
const frozenArray = Object.freeze([1, 2]);
throws(() => (function() { "use strict"; frozenArray[0] = 9; })(), TypeError, "strict assignment to frozen array fails");
throws(() => frozenArray.push(3), TypeError, "frozen array push fails");
check(frozenArray.join() === "1,2", "failed frozen array writes leave contents unchanged");
const sealedObject = Object.seal({x: 1});
throws(() => Object.defineProperty(sealedObject, "y", {value: 2}), TypeError, "sealed object rejects new property");
throws(() => (function() { "use strict"; delete sealedObject.x; })(), TypeError, "strict deletion of sealed property fails");
const array = [1, 2, 3];
Object.defineProperty(array, "length", {writable: false});
throws(() => array.push(4), TypeError, "non-writable array length blocks push");
check(array.length === 3 && array[2] === 3, "failed push does not corrupt array");
const accessor = {get value() { return 1; }};
throws(() => (function() { "use strict"; accessor.value = 2; })(), TypeError, "strict assignment to getter-only property fails");

// Bad numeric conversions, ranges, and invalid regular expression patterns.
throws(() => BigInt(1.5), RangeError, "BigInt rejects fractional number");
throws(() => BigInt(Infinity), RangeError, "BigInt rejects infinity");
throws(() => BigInt(Symbol("n")), TypeError, "BigInt rejects symbol conversion");
throws(() => new Array(-1), RangeError, "negative array length");
throws(() => new Array(1.5), RangeError, "fractional array length");
throws(() => new Array(4294967296), RangeError, "array length above uint32 range");
throws(() => new RegExp("["), SyntaxError, "unterminated regexp character class");
throws(() => new RegExp("(?<x>a)(?<x>b)"), SyntaxError, "duplicate named regexp group");
throws(() => new RegExp("a", "gg"), SyntaxError, "duplicate regexp flags");
throws(() => new RegExp("a", "z"), SyntaxError, "unknown regexp flag");
throws(() => new Uint8Array(-1), RangeError, "negative typed array length");
throws(() => new DataView(new ArrayBuffer(2), 3), RangeError, "DataView offset out of range");
throws(() => new ArrayBuffer(-1), RangeError, "negative ArrayBuffer length");

// Promise resolution rejects self-resolution and assimilates hostile thenables once.
let selfResolve;
const selfPromise = new Promise(resolve => { selfResolve = resolve; });
selfResolve(selfPromise);
let selfRejected = false;
selfPromise.catch(e => { selfRejected = e instanceof TypeError; });
let thenReads = 0;
let thenCalls = 0;
const thenable = Object.defineProperty({}, "then", {
    get() { thenReads++; return resolve => { thenCalls++; resolve(42); resolve(99); }; },
});
let thenValue;
Promise.resolve(thenable).then(v => { thenValue = v; });
let rejectAfterResolve;
const hostile = {then(resolve, reject) { resolve("ok"); reject("late"); throw new Error("later throw"); }};
let hostileValue;
Promise.resolve(hostile).then(v => { hostileValue = v; });
check(thenReads === 1 && thenCalls === 0, "thenable getter is read synchronously but invocation is deferred");
Promise.resolve().then(() => {
    check(selfRejected, "promise cannot resolve to itself");
    check(thenReads === 1 && thenCalls === 1 && thenValue === 42, "thenable getter and call occur exactly once");
    check(hostileValue === "ok", "first thenable settlement wins over later rejection and throw");
});

// Weird control flow and values that must not leak across scopes.
let switchValue = "";
switch (2) {
case 1: switchValue += "one";
case 2: switchValue += "two";
case 3: switchValue += "three"; break;
default: switchValue += "default";
}
check(switchValue === "twothree", "switch fallthrough stops at break");
let labelValue = 0;
outer: for (let i = 0; i < 3; i++) {
    for (let j = 0; j < 3; j++) {
        if (i === 1 && j === 1) continue outer;
        labelValue++;
    }
}
check(labelValue === 7, "labeled continue targets outer loop");
let shadow = "outer";
{
    let shadow = "inner";
    check(shadow === "inner", "block lexical shadowing");
}
check(shadow === "outer", "block lexical binding does not escape");
throws(() => { eval("let hidden = 1"); return hidden; }, ReferenceError, "direct eval lexical declaration does not escape eval scope");

// Accessors, symbols, and coercion paths that deliberately throw.
const poison = {
    [Symbol.toPrimitive]() { throw new Error("poison"); },
};
throws(() => String(poison), Error, "throwing primitive conversion propagates");
throws(() => Number(poison), Error, "numeric conversion propagates user exception");
const throwingGetter = Object.defineProperty({}, "x", {get() { throw new RangeError("getter"); }});
throws(() => throwingGetter.x, RangeError, "getter exception propagates");
const throwingSetter = Object.defineProperty({}, "x", {set() { throw new Error("setter"); }});
throws(() => (function() { "use strict"; throwingSetter.x = 1; })(), Error, "setter exception propagates");
const symbolObject = {[Symbol.toStringTag]: "Custom"};
check(Object.prototype.toString.call(symbolObject) === "[object Custom]", "custom toStringTag");
throws(() => "x" + Symbol("x"), TypeError, "implicit string concatenation rejects symbol");
check(String(Symbol("x")) === "Symbol(x)", "explicit Symbol string conversion works");

// Malformed JSON and malformed URI sequences are rejected.
for (const malformed of ["{", "[1,]", "{'x':1}", "undefined", "01", "true false"]) {
    throws(() => JSON.parse(malformed), SyntaxError, `JSON rejects ${malformed}`);
}
throws(() => decodeURIComponent("%"), URIError, "malformed URI escape rejected");
throws(() => decodeURIComponent("%E0%A4%A"), URIError, "incomplete UTF-8 escape rejected");
throws(() => encodeURI("\ud800"), URIError, "unpaired surrogate URI encoding rejected");

// Array and string APIs reject incompatible receivers or callbacks.
throws(() => Array.prototype.map.call(null, x => x), TypeError, "map rejects null receiver");
throws(() => Array.prototype.map.call([], null), TypeError, "map requires callable callback");
throws(() => String.prototype.toLowerCase.call(null), TypeError, "string method rejects null receiver");
throws(() => Function.prototype.call.call(1, null), TypeError, "call rejects non-callable receiver");
throws(() => Reflect.construct(() => {}, []), TypeError, "Reflect.construct rejects non-constructor target");
throws(() => Reflect.construct(Array, [], () => {}), TypeError, "Reflect.construct requires constructor newTarget");

// BigInt mixed arithmetic and unsigned shifts are intentionally invalid.
throws(() => 1n + 1, TypeError, "BigInt and Number cannot be mixed in addition");
check(1n < 2, "relational comparison between BigInt and Number is valid");
throws(() => 1n >>> 0n, TypeError, "BigInt has no unsigned right shift");
throws(() => 1n / 0n, RangeError, "BigInt division by zero");

// Accessing an uninitialized lexical binding triggers TDZ ReferenceError.
throws(() => { let value = value; return value; }, ReferenceError, "lexical self-initializer hits TDZ");
throws(() => { { typeof missingLexical; let missingLexical; } }, ReferenceError, "typeof does not bypass lexical TDZ");
let tdz = false;
try { eval("{ typeof laterLexical; let laterLexical; }"); } catch (e) { tdz = e instanceof ReferenceError; }
check(tdz, "eval lexical declaration preserves temporal dead zone");

// Large sparse arrays and abrupt callback behavior.
const sparse = new Array(10000);
sparse[9999] = "end";
let sparseCalls = 0;
const sparseMapped = sparse.map(v => { sparseCalls++; return v; });
check(sparseCalls === 1 && sparseMapped.length === 10000 && !(0 in sparseMapped), "map preserves huge sparse holes");
let callbackCaught = false;
try { [1, 2, 3].map(v => { if (v === 2) throw new Error("stop"); return v; }); } catch (e) { callbackCaught = e.message === "stop"; }
check(callbackCaught, "array callback abrupt completion propagates");

// Ensure ordinary errors are still instances of the right built-in classes.
for (const [fn, type] of [
    [() => null.x, TypeError],
    [() => new Array(-1), RangeError],
    [() => JSON.parse("{"), SyntaxError],
    [() => decodeURIComponent("%"), URIError],
]) {
    throws(fn, type, `built-in error class ${type.name}`);
}
