// node --test assets/js — the board's remembered Display options (#1879),
// with localStorage faked down to what is touched.
import {test} from "node:test"
import assert from "node:assert/strict"
import {DisplayPrefs, PREFIX, handlePrefs, recall, remember} from "./display_prefs.js"
import {fakeStorage, refusingStorage, whileStorageBlocked} from "../../test/support/fixtures/browser_fakes.mjs"

test("a visit that may not restore remembers what is in use", () => {
  const store = fakeStorage({[PREFIX + "display:3:board"]: JSON.stringify({density: "compact"})})
  const back = handlePrefs({key: "display:3:board", query: {width: "wide"}, restore: false}, store)
  assert.equal(back, null)
  assert.deepEqual(JSON.parse(store.items[PREFIX + "display:3:board"]), {width: "wide"})
})

test("a restoring visit sends back what is remembered and leaves it alone", () => {
  const saved = {density: "compact", show_compact: "tags,id"}
  const store = fakeStorage({[PREFIX + "display:3:board"]: JSON.stringify(saved)})
  const back = handlePrefs({key: "display:3:board", query: {}, restore: true}, store)
  assert.deepEqual(back, saved)
  assert.deepEqual(JSON.parse(store.items[PREFIX + "display:3:board"]), saved)
})

test("a restoring visit with nothing remembered remembers the defaults", () => {
  const store = fakeStorage()
  assert.equal(handlePrefs({key: "display:3:table", query: {}, restore: true}, store), null)
  assert.equal(store.items[PREFIX + "display:3:table"], "{}")
})

test("a remembered reset to the defaults restores nothing", () => {
  const store = fakeStorage({[PREFIX + "display:3:board"]: "{}"})
  assert.equal(handlePrefs({key: "display:3:board", query: {}, restore: true}, store), null)
})

test("each board and mode keeps its own", () => {
  const store = fakeStorage()
  remember("display:3:board", {width: "wide"}, store)
  remember("display:4:board", {width: "narrow"}, store)
  assert.deepEqual(recall("display:3:board", store), {width: "wide"})
  assert.deepEqual(recall("display:4:board", store), {width: "narrow"})
  assert.equal(recall("display:3:table", store), null)
})

test("recall ignores junk: bad JSON, arrays, non-string values", () => {
  const store = fakeStorage({
    [PREFIX + "a"]: "{not json",
    [PREFIX + "b"]: "[1,2]",
    [PREFIX + "c"]: JSON.stringify({density: "compact", width: 3, show: null}),
    [PREFIX + "d"]: "null",
  })
  assert.equal(recall("a", store), null)
  assert.equal(recall("b", store), null)
  assert.deepEqual(recall("c", store), {density: "compact"})
  assert.equal(recall("d", store), null)
})

test("a storage that refuses everything neither throws nor restores", () => {
  assert.equal(recall("display:3:board", refusingStorage), null)
  assert.doesNotThrow(() => remember("display:3:board", {width: "wide"}, refusingStorage))
  assert.equal(handlePrefs({key: "display:3:board", query: {}, restore: true}, refusingStorage), null)
})

test("the hook pushes display_restore only when something is remembered", () => {
  const saved = {density: "compact"}
  const original = globalThis.localStorage
  globalThis.localStorage = fakeStorage({[PREFIX + "display:3:board"]: JSON.stringify(saved)})
  try {
    const pushed = []
    const handlers = {}
    const hook = {
      handleEvent: (name, fn) => { handlers[name] = fn },
      pushEvent: (name, payload) => pushed.push([name, payload]),
    }
    DisplayPrefs.mounted.call(hook)
    handlers["display-prefs"]({key: "display:3:board", query: {}, restore: true})
    handlers["display-prefs"]({key: "display:3:board", query: {width: "wide"}, restore: false})
    assert.deepEqual(pushed, [["display_restore", {query: saved}]])
    assert.deepEqual(recall("display:3:board"), {width: "wide"})
  } finally {
    globalThis.localStorage = original
  }
})

test("where reading localStorage throws, a push neither throws nor restores", () => {
  whileStorageBlocked(() => {
    assert.equal(recall("display:3:board"), null)
    assert.doesNotThrow(() => remember("display:3:board", {width: "wide"}))
    assert.equal(handlePrefs({key: "display:3:board", query: {}, restore: true}), null)
  })
})
