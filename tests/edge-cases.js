const check = (condition, message) => { if (!condition) throw new Error(message); };

check(Number.isNaN(NaN) && !Number.isNaN("NaN"), "NaN identity");
check(Object.is(NaN, NaN) && Object.is(-0, -0) && !Object.is(0, -0), "Object.is edge cases");
check(1 / 0 === Infinity && 1 / -0 === -Infinity, "signed zero division");
check(Number.isFinite(1e308) && !Number.isFinite(Infinity), "finite numbers");
check((0.1 + 0.2).toFixed(1) === "0.3", "floating point formatting");

const sparse = [];
sparse[3] = "x";
check(sparse.length === 4 && !(0 in sparse) && 3 in sparse, "sparse array holes");
const mappedSparse = sparse.map(v => v || "_");
check(mappedSparse.length === 4 && !(0 in mappedSparse) && mappedSparse[3] === "x", "sparse map preserves holes");
check([, 1, , 2].filter(v => v !== undefined).join() === "1,2", "sparse filter");

const map = new Map();
map.set(NaN, "nan");
map.set(-0, "zero");
check(map.get(NaN) === "nan" && map.get(+0) === "zero" && map.size === 2, "Map key equality");
const set = new Set([NaN, NaN, -0, +0]);
check(set.size === 2, "Set SameValueZero equality");

const object = {};
Object.defineProperty(object, "fixed", {value: 7, enumerable: false});
check(object.fixed === 7 && Object.keys(object).length === 0, "property descriptor enumerability");
let assignmentFailed = false;
try { (function() { "use strict"; object.fixed = 8; })(); }
catch (_) { assignmentFailed = true; }
check(object.fixed === 7 && assignmentFailed, "non-writable data property");

let order = [];
try {
    try { order.push("try"); throw new Error("x"); }
    finally { order.push("finally"); }
} catch (_) { order.push("catch"); }
check(order.join("/") === "try/finally/catch", "nested try/finally ordering");

const text = "A\u{1f642}e\u0301";
check(text.length === 5 && text.codePointAt(1) === 0x1f642, "unicode codePointAt and UTF-16 length");
const normalized = "e\u0301".normalize("NFC");
check(normalized.length === 1 && normalized === "é", "unicode normalization");

const buffer = new ArrayBuffer(8);
const view = new DataView(buffer);
view.setUint32(0, 0x12345678, false);
check(view.getUint32(0, false) === 0x12345678, "DataView big-endian round trip");
const bytes = new Uint8Array(buffer);
check(bytes[0] === 0x12 && bytes[3] === 0x78, "typed-array buffer sharing");

const proxyTarget = {count: 2};
const proxy = new Proxy(proxyTarget, {
    get(target, key) { return key === "count" ? target[key] * 2 : target[key]; },
    set(target, key, value) { target[key] = value + 1; return true; },
});
check(proxy.count === 4, "Proxy get trap");
proxy.count = 4;
check(proxyTarget.count === 5 && proxy.count === 10, "Proxy set trap");
