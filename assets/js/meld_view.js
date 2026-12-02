// Meld Encrypt's encrypted text on a page, opened in the browser (W-103 R6).
//
// The server draws each block locked: `.meld-locked` carrying its ciphertext
// in `data-meld-block` (an inline block) or `data-meld-note` (a whole .mdenc
// note). Selecting one asks for the passphrase in the root layout's
// `#meld-dialog`, decrypts with WebCrypto (meld.js), and shows the plaintext
// in place, as text. Nothing here talks to the server: no pushEvent, no
// fetch, no storage, and no console but the one line reporting an unlock that
// threw (a fixed message and the error, never a passphrase or plaintext). The
// plaintext is gone again when the reader locks it, after RELOCK_MS, on
// navigation, or on reload; a passphrase kept "for this session" lives in
// this module's memory and nowhere else.

import {decryptBlock, decryptNote, parseBlock, parseNote, checkHint} from "./meld.js"

export const RELOCK_MS = 5 * 60 * 1000

// Passphrases the reader asked to keep, newest first. Memory only.
export const session = {
  passphrases: [],
  remember(passphrase) {
    this.passphrases = [passphrase, ...this.passphrases.filter(p => p !== passphrase)].slice(0, 5)
  },
  forget() {
    this.passphrases = []
  },
}

function cipherOf(el) {
  if (el.dataset.meldBlock !== undefined) return {kind: "block", data: el.dataset.meldBlock}
  if (el.dataset.meldNote !== undefined) return {kind: "note", data: el.dataset.meldNote}
  return null
}

export function hintOf(el) {
  const c = cipherOf(el)
  if (!c) return ""
  const parsed = c.kind === "block" ? parseBlock(c.data) : parseNote(c.data)
  return (parsed && parsed.hint) || ""
}

export function decryptCipher(cipher, passphrase) {
  return cipher.kind === "block" ? decryptBlock(cipher.data, passphrase) : decryptNote(cipher.data, passphrase)
}

// Opens the dialog and resolves to {action, passphrase, remember, hint,
// text}, or null when it was cancelled. The modes:
//   decrypt  one passphrase
//   encrypt  the passphrase twice and a hint (for text already chosen)
//   insert   as encrypt, with a box to type the new secret into
//   edit     the decrypted text to change, and Remove encryption; no passphrase
// An encrypting mode will not close on a mismatch, an empty secret or a hint
// that would break the format. Whatever was typed is cleared on closing.
export function askPassphrase(dialog, {mode = "decrypt", hint = "", error = "", text = ""} = {}) {
  const q = sel => dialog.querySelector(sel)
  const form = q("[data-meld-form]")
  const pass = q("[data-meld-passphrase]")
  const confirm = q("[data-meld-confirm]")
  const newHint = q("[data-meld-new-hint]")
  const remember = q("[data-meld-remember]")
  const textBox = q("[data-meld-text]")
  const err = q("[data-meld-error]")
  const encrypting = mode === "encrypt" || mode === "insert"
  const withText = mode === "insert" || mode === "edit"
  const title = {decrypt: "Decrypt", encrypt: "Encrypt", insert: "Add encrypted text", edit: "Edit encrypted text"}[mode]

  q("#meld-dialog-title").textContent = title
  q("[data-meld-ok]").textContent = {decrypt: "Decrypt", edit: "Encrypt again"}[mode] || "Encrypt"
  q("[data-meld-hint]").textContent = hint ? `Hint: ${hint}` : ""
  q("[data-meld-hint]").hidden = !hint
  q("[data-meld-text-row]").hidden = !withText
  q("[data-meld-text-label]").textContent = mode === "edit" ? "Decrypted text, only in this browser" : "Text to encrypt"
  q("[data-meld-pass-rows]").hidden = mode === "edit"
  q("[data-meld-confirm-row]").hidden = !encrypting
  q("[data-meld-hint-row]").hidden = !encrypting
  q("[data-meld-remove]").hidden = mode !== "edit"
  err.textContent = error
  err.hidden = !error
  pass.value = confirm.value = newHint.value = ""
  textBox.value = text
  dialog.returnValue = ""

  const check = e => {
    if (!encrypting || e.submitter?.value !== "ok") return
    const problem = mode === "insert" && !textBox.value ? "Type the text to encrypt."
      : !pass.value ? "Enter a passphrase."
      : pass.value !== confirm.value ? "The two passphrases don't match."
      : checkHint(newHint.value)
    if (problem) {
      e.preventDefault()
      err.textContent = problem
      err.hidden = false
    }
  }
  form.addEventListener("submit", check)

  return new Promise(resolve => {
    dialog.addEventListener("close", () => {
      form.removeEventListener("submit", check)
      const action = dialog.returnValue
      const answered = (action === "ok" && (mode === "edit" || pass.value)) || (action === "remove" && mode === "edit")
      const result = answered
        ? {action, passphrase: pass.value, remember: remember.checked, hint: newHint.value, text: textBox.value}
        : null
      // Neither the passphrase nor the secret stays in the page once read.
      pass.value = confirm.value = textBox.value = ""
      resolve(result)
    }, {once: true})
    dialog.showModal()
    ;(withText ? textBox : pass).focus()
  })
}

// Asks until the passphrase opens it or the reader gives up. Resolves to the
// plaintext, or null.
export async function unlockCipher(cipher, opts) {
  const opened = await unlockWith(cipher, opts)
  return opened && opened.plain
}

// The same, resolving to {plain, passphrase}: editing needs the passphrase
// again to encrypt the changed text.
export async function unlockWith(cipher, {hint = "", prompt}) {
  for (const passphrase of session.passphrases) {
    const plain = await decryptCipher(cipher, passphrase)
    if (plain !== null) return {plain, passphrase}
  }
  let error = ""
  for (;;) {
    const answer = await prompt({mode: "decrypt", hint, error})
    if (!answer) return null
    const plain = await decryptCipher(cipher, answer.passphrase)
    if (plain !== null) {
      if (answer.remember) session.remember(answer.passphrase)
      return {plain, passphrase: answer.passphrase}
    }
    error = "That passphrase doesn't open it."
  }
}

// Puts the plaintext beside the locked element (hidden meanwhile), with a
// Lock button. Returns the open element.
export function showPlain(el, plaintext, {relockMs = RELOCK_MS, setTimer = setTimeout, clearTimer = clearTimeout} = {}) {
  const doc = el.ownerDocument
  const open = doc.createElement(el.dataset.meldNote !== undefined ? "div" : "span")
  open.className = "meld-open"
  open.setAttribute("data-meld-open", "")
  const text = doc.createElement("span")
  text.className = "meld-plain"
  text.textContent = plaintext
  const lock = doc.createElement("button")
  lock.type = "button"
  lock.className = "meld-lock"
  lock.setAttribute("data-meld-lock", "")
  lock.title = "Lock again"
  lock.textContent = "🔒 Lock"
  open.append(text, lock)
  el.hidden = true
  el.after(open)
  const timer = setTimer(() => relock(open), relockMs)
  open.meldRelock = () => clearTimer(timer)
  return open
}

export function relock(open) {
  if (!open || !open.isConnected) return
  if (open.meldRelock) open.meldRelock()
  const locked = open.previousElementSibling
  open.remove()
  if (locked && locked.classList.contains("meld-locked")) locked.hidden = false
}

export function relockAll(doc) {
  doc.querySelectorAll("[data-meld-open]").forEach(relock)
}

// Asks with the root layout's #meld-dialog; a page without it asks nothing.
export function dialogPrompt(doc) {
  return o => {
    const dialog = doc.getElementById("meld-dialog")
    return dialog && dialog.showModal ? askPassphrase(dialog, o) : Promise.resolve(null)
  }
}

export function installMeld(win, opts = {}) {
  const doc = win.document
  const prompt = opts.prompt || dialogPrompt(doc)

  const open = async el => {
    if (el.dataset.meldBusy) return
    el.dataset.meldBusy = "1"
    try {
      const cipher = cipherOf(el)
      const plain = cipher && (await unlockCipher(cipher, {hint: hintOf(el), prompt}))
      if (plain !== null && plain !== undefined && el.isConnected && !el.hidden) showPlain(el, plain, opts)
    } finally {
      delete el.dataset.meldBusy
    }
  }

  // The prompt or showPlain can throw (a dialog missing a field, say). Say so
  // rather than drop it: the block stays locked, to be tried again.
  const reportFailed = err => console.error("meld: couldn't open the block", err)

  doc.addEventListener("click", e => {
    const target = e.target && e.target.closest ? e.target : null
    if (!target) return
    const lock = target.closest("[data-meld-lock]")
    if (lock) return relock(lock.closest("[data-meld-open]"))
    const el = target.closest(".meld-locked")
    if (el) {
      e.preventDefault()
      open(el).catch(reportFailed)
    }
  })

  doc.addEventListener("keydown", e => {
    if (e.key !== "Enter" && e.key !== " ") return
    const el = e.target && e.target.closest ? e.target.closest(".meld-locked") : null
    if (el) {
      e.preventDefault()
      open(el).catch(reportFailed)
    }
  })

  // Leaving the page locks everything: a live navigation keeps this script
  // running, so the plaintext would otherwise outlive the page it was on.
  win.addEventListener("phx:page-loading-start", () => relockAll(doc))
  win.addEventListener("pagehide", () => relockAll(doc))
}
