// Stand-ins for the bits of the browser the assets/js tests touch (#4312):
// one copy here, imported by every test, rather than one pasted into each.
// Their own test is assets/js/browser_fakes.test.js, where CI runs it.

// A localStorage that keeps what it is given in `items`, as strings, the way
// Storage does.
export function fakeStorage(initial = {}) {
  const items = {...initial}
  return {
    items,
    getItem: k => (k in items ? items[k] : null),
    setItem: (k, v) => { items[k] = String(v) },
    removeItem: k => { delete items[k] },
  }
}

// A storage that refuses everything, as a full or locked-down one does.
export const refusingStorage = Object.freeze({
  getItem() { throw new Error("denied") },
  setItem() { throw new Error("quota") },
  removeItem() { throw new Error("denied") },
})

// The descriptor for a `localStorage` that throws on being read at all, as a
// browser blocking storage does.
export const blockedStorage = Object.freeze({
  get() { throw new DOMException("The operation is insecure.", "SecurityError") },
})

// Runs `fn` with globalThis.localStorage replaced by `descriptor` (a property
// descriptor: `{value: store}` or `blockedStorage`), then puts the original
// back, or deletes it when there was none, even if `fn` throws.
export function withGlobalStorage(descriptor, fn) {
  const before = Object.getOwnPropertyDescriptor(globalThis, "localStorage")
  Object.defineProperty(globalThis, "localStorage", {configurable: true, ...descriptor})
  try { return fn() } finally {
    if (before) Object.defineProperty(globalThis, "localStorage", before)
    else delete globalThis.localStorage
  }
}

// Runs `fn` where reading `localStorage` itself throws.
export function whileStorageBlocked(fn) {
  return withGlobalStorage(blockedStorage, fn)
}

// An event target: every listener added for a type is kept, in order, in
// `listeners[type]`, and dispatchEvent calls each of them.
export function eventTarget() {
  const listeners = {}
  return {
    listeners,
    addEventListener: (t, f) => { (listeners[t] ||= []).push(f) },
    removeEventListener: (t, f) => { listeners[t] = (listeners[t] || []).filter(g => g !== f) },
    dispatchEvent(e) { (listeners[e.type] || []).forEach(f => f(e)); return true },
  }
}

// An element's `style`: custom properties set on it are kept in `props`.
export function fakeStyle() {
  const props = {}
  return {
    props,
    setProperty: (k, v) => { props[k] = v },
    removeProperty: k => { delete props[k] },
    getPropertyValue: k => props[k] || "",
  }
}
