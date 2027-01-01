const check = (condition, message) => { if (!condition) throw new Error(message); };

let state = "start";
Promise.resolve(2)
    .then(value => {
        check(value === 2, "promise value");
        state = "first reaction";
        return value * 3;
    })
    .then(value => {
        check(value === 6, "promise chaining");
        state = "complete";
    });

// Promise reactions run as QuickJS pending jobs; the C harness drains that queue.
Promise.resolve().then(() => check(state === "complete", "microtask ordering"));
