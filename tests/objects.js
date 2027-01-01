const check = (condition, message) => { if (!condition) throw new Error(message); };

class Point {
    constructor(x, y) { this.x = x; this.y = y; }
    get lengthSquared() { return this.x ** 2 + this.y ** 2; }
    move(dx, dy) { return new Point(this.x + dx, this.y + dy); }
}
class ColoredPoint extends Point {
    constructor(x, y, color) { super(x, y); this.color = color; }
}
const point = new ColoredPoint(3, 4, "blue");
check(point.lengthSquared === 25 && point.color === "blue", "class inheritance and getter");
check(point.move(1, 2).x === 4, "class method");

const proto = {greeting: "hello"};
const child = Object.create(proto);
child.name = "world";
check(child.greeting === "hello" && Object.keys(child).join() === "name", "prototype and own keys");
const merged = Object.assign({}, {a: 1}, {b: 2});
check(merged.a + merged.b === 3, "Object.assign");

const values = [5, 1, 4, 2, 3];
check(values.slice().sort((a, b) => a - b).join("") === "12345", "array sort");
check(values.reduce((sum, n) => sum + n, 0) === 15, "array reduce");

function factorial(n) { return n < 2 ? 1 : n * factorial(n - 1); }
check(factorial(8) === 40320, "recursion");
let caught = false;
try { throw new TypeError("expected"); }
catch (error) { caught = error instanceof TypeError && error.message === "expected"; }
check(caught, "exception handling");
