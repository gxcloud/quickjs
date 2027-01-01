const check = (condition, message) => { if (!condition) throw new Error(message); };

check("quickjs".toUpperCase() === "QUICKJS", "string case conversion");
check("a,b,c".split(",").join("|") === "a|b|c", "string split/join");
check("  padded  ".trim() === "padded", "string trim");
check("😀".codePointAt(0) === 0x1f600, "unicode code point");

const re = /(?<word>quick)js/;
const match = re.exec("quickjs");
check(match && match.groups.word === "quick", "named regexp capture");
check("a1b22".match(/\d+/g).join(",") === "1,22", "global regexp matches");
check("quickjs".replace(/js$/, "JS") === "quickJS", "regexp replacement");

const map = new Map([["one", 1], ["two", 2]]);
check(map.get("one") + map.get("two") === 3 && map.size === 2, "Map");
const set = new Set([1, 1, 2, 3, 3]);
check([...set].join(",") === "1,2,3", "Set uniqueness and iteration");

const json = JSON.stringify({a: [1, true, null]});
check(json === '{"a":[1,true,null]}' && JSON.parse(json).a[1] === true, "JSON round trip");
const bytes = new Uint8Array([3, 5, 8]);
check(bytes.length === 3 && bytes[0] + bytes[2] === 11, "typed arrays");

const sym = Symbol("key");
const obj = {[sym]: 42};
check(obj[sym] === 42, "symbol property");
