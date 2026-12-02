// node --test assets/js — the shared browser fakes the other tests import
// (test/support/fixtures/browser_fakes.mjs, #4312) behave as the browser does.
import {test} from "node:test"
import assert from "node:assert/strict"
import {readFileSync, readdirSync} from "node:fs"
import {
  blockedStorage, eventTarget, fakeStorage, fakeStyle, refusingStorage,
  whileStorageBlocked, withGlobalStorage,
} from "../../test/support/fixtures/browser_fakes.mjs"

test("fakeStorage starts from a copy of what it's given, and keeps strings", () => {
  const initial = {a: "1"}
  const s = fakeStorage(initial)
  assert.equal(s.getItem("a"), "1")
  assert.equal(s.getItem("missing"), null)
  s.setItem("n", 42)
  assert.equal(s.items.n, "42")
  s.removeItem("a")
  assert.equal(s.getItem("a"), null)
  assert.deepEqual(initial, {a: "1"}, "the caller's object is untouched")
})

test("refusingStorage throws on every call", () => {
  assert.throws(() => refusingStorage.getItem("k"))
  assert.throws(() => refusingStorage.setItem("k", "v"))
  assert.throws(() => refusingStorage.removeItem("k"))
})

test("withGlobalStorage swaps localStorage in and puts it back, even when fn throws", () => {
  const outer = fakeStorage()
  withGlobalStorage({value: outer}, () => {
    const inner = fakeStorage()
    assert.equal(withGlobalStorage({value: inner}, () => globalThis.localStorage), inner)
    assert.equal(globalThis.localStorage, outer)
    assert.throws(() => withGlobalStorage({value: inner}, () => { throw new Error("boom") }), /boom/)
    assert.equal(globalThis.localStorage, outer)
  })
})

test("withGlobalStorage leaves no localStorage behind where there was none", () => {
  const before = Object.getOwnPropertyDescriptor(globalThis, "localStorage")
  if (before) delete globalThis.localStorage
  try {
    withGlobalStorage({value: fakeStorage()}, () => {})
    assert.equal("localStorage" in globalThis, false)
  } finally {
    if (before) Object.defineProperty(globalThis, "localStorage", before)
  }
})

test("whileStorageBlocked makes reading localStorage itself throw, and returns fn's value", () => {
  assert.equal(whileStorageBlocked(() => {
    assert.throws(() => globalThis.localStorage, {name: "SecurityError"})
    return "done"
  }), "done")
  assert.throws(() => blockedStorage.get(), {name: "SecurityError"})
})

test("eventTarget keeps every listener, dispatches to each, and removes just the one", () => {
  const t = eventTarget()
  const seen = []
  const a = e => seen.push(["a", e.type])
  const b = e => seen.push(["b", e.type])
  t.addEventListener("click", a)
  t.addEventListener("click", b)
  assert.equal(t.dispatchEvent({type: "click"}), true)
  t.removeEventListener("click", a)
  t.dispatchEvent({type: "click"})
  t.dispatchEvent({type: "keydown"})
  assert.deepEqual(seen, [["a", "click"], ["b", "click"], ["b", "click"]])
  assert.deepEqual(t.listeners.click, [b])
})

test("fakeStyle keeps custom properties and reads a missing one as empty", () => {
  const s = fakeStyle()
  s.setProperty("--w", "300px")
  assert.equal(s.getPropertyValue("--w"), "300px")
  assert.deepEqual(s.props, {"--w": "300px"})
  s.removeProperty("--w")
  assert.equal(s.getPropertyValue("--w"), "")
})

// The kind, not just the copies (#4312): a test that pastes one of these fakes
// back in, rather than importing it, fails here.
const PASTED = [
  ["a fake storage's getItem", /getItem: k => \(k in \w+ \? \w+\[k\] : null\)/],
  ["a swap of globalThis.localStorage", /if \(before\) Object\.defineProperty\(globalThis, "localStorage", before\)/],
  ["a refusing storage", /getItem\(\) \{ throw new Error\([^)]*\) \},?\s*setItem\(\) \{ throw/],
  ["a list of listeners per type", /addEventListener: \(t, f\) => \{ \(listeners\[t\] \|\|= \[\]\)\.push\(f\) \}/],
  ["a style keeping custom properties", /setProperty: \(k, v\) => \{ props\[k\] = v \}/],
]

test("no assets/js test pastes in a fake that browser_fakes.mjs has", () => {
  const dir = new URL("./", import.meta.url)
  const found = []
  for (const file of readdirSync(dir).filter(f => f.endsWith(".test.js") && f !== "browser_fakes.test.js")) {
    const src = readFileSync(new URL(file, dir), "utf8")
    for (const [what, re] of PASTED) if (re.test(src)) found.push(`${file}: ${what}`)
  }
  assert.deepEqual(found, [], "import it from test/support/fixtures/browser_fakes.mjs instead")
})

test("the paste check knows each fake it guards against", () => {
  const fakes = readFileSync(new URL("../../test/support/fixtures/browser_fakes.mjs", import.meta.url), "utf8")
  const missed = PASTED.filter(([, re]) => !re.test(fakes)).map(([what]) => what)
  assert.deepEqual(missed, [])
})
