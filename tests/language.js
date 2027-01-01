const check = (condition, message) => { if (!condition) throw new Error(message); };

check(1 + 2 * 3 === 7, "operator precedence");
check((0 || "fallback") === "fallback", "logical OR");
check((null ?? "fallback") === "fallback", "nullish coalescing");
check((2 ** 10) === 1024, "exponentiation");

function makeCounter(start) {
    let value = start;
    return () => ++value;
}
const counter = makeCounter(4);
check(counter() === 5 && counter() === 6, "closure state");

const [first, , ...tail] = [1, 2, 3, 4];
check(first === 1 && tail.join(":") === "3:4", "array destructuring");
const {x, y: renamed = 9} = {x: 2};
check(x === 2 && renamed === 9, "object destructuring and defaults");

let total = 0;
for (const n of [1, 2, 3, 4]) total += n;
check(total === 10, "for-of iteration");
check([1, 2, 3].map(n => n * n).join(",") === "1,4,9", "array map");

const huge = 9007199254740993n;
check(huge + 7n === 9007199254741000n, "BigInt arithmetic");
check((15n / 4n) === 3n && (15n % 4n) === 3n, "BigInt division and remainder");
