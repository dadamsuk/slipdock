// The browser half of tools/e2e/world.sh (#4733).
//
//   node tools/e2e/world.mjs <login-url> <base-url>
import { createRequire } from 'node:module'
const require = createRequire(import.meta.url)
const { chromium } = require(require.resolve('playwright-core', { paths: (process.env.NODE_PATH || '').split(':') }))
const [loginUrl, base] = process.argv.slice(2)
const shots = process.env.SHOTS
const fail = (w) => { throw new Error(w) }

const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH, args: ['--no-sandbox'] })
const page = await browser.newPage({ viewport: { width: 1440, height: 1000 } })
await page.goto(loginUrl, { waitUntil: 'networkidle' })
const confirm = page.locator('form[method=post] button[type=submit]').first()
if (await confirm.count()) await Promise.all([page.waitForNavigation(), confirm.click()])

await page.goto(`${base}/world`, { waitUntil: 'load' })
await page.waitForSelector('.phx-connected')
await page.waitForTimeout(400)
const theme = (t) => page.evaluate((t) => document.documentElement.setAttribute('data-theme', t), t)
const shot = async (name) => { if (shots) await page.screenshot({ path: `${shots}/${name}.png`, fullPage: true }) }
const text = async (sel) => (await page.locator(sel).first().innerText()).trim()

const stats = { overdue: '1', today: '1', week: '2', doing: '1', flagged: '1', runners: '1/1', queue: '1' }
for (const [key, n] of Object.entries(stats)) {
  const got = (await text(`#world-stat-${key}`)).split('\n')[0]
  if (got !== n) fail(`${key} says ${got}, not ${n}`)
}

const band = async (key) => page.locator(`#world-band-${key} a`).allInnerTexts()
for (const [key, title] of [['overdue', 'Renew the domain'], ['today', 'Send the invoice'], ['soon', 'Reply to the recruiter'], ['flagged', 'Answer the open question'], ['urgent', 'Fix the login bug'], ['doing', 'Build the glance page']]) {
  const got = await band(key)
  if (!got.some((t) => t.includes(title))) fail(`band ${key} has ${JSON.stringify(got)}, not ${title}`)
}

const machine = await text('[id^=world-machine-]')
for (const want of ['build-box', '78%', 'load 6.2 on 8 CPUs', 'mem 63%', 'Build the glance page', 'Running the tests', '…/src/keystone'])
  if (!machine.includes(want)) fail(`the machine tile lacks ${want}: ${machine}`)
if (!(await text('#world-queue')).includes('Next in line')) fail('the queue lacks its job')
if ((await page.locator('#world-boards [id^=world-board-]').count()) !== 2) fail('not two board bars')

await shot('world-light')
await theme('dark')
await page.waitForTimeout(200)
await shot('world-dark')
if (process.env.PROBE) console.log(await page.evaluate(() => [...document.querySelectorAll('[id^=world-card-]')].map((a) => { const s = getComputedStyle(a); const t = getComputedStyle(a.querySelector('span.line-clamp-2')); return `${a.id} bg=${s.backgroundColor} color=${t.color} cls=${a.className}` }).join('\n')))
await theme('light')

// A card tile opens the card.
await page.locator('#world-band-overdue a').first().click()
await page.waitForURL(/\/boards\/\d+\/cards\/\d+/)
await page.goBack()
await page.waitForSelector('.phx-connected')

await theme('dark')
await page.setViewportSize({ width: 390, height: 900 })
await page.waitForTimeout(300)
const over = await page.evaluate(() => document.querySelector('#world-shell').scrollWidth - document.querySelector('#world-shell').clientWidth)
if (over > 1) fail(`the page runs ${over}px off the side at 390`)
await shot('world-phone')
console.log('ok: stats, six bands, machine gauge and job, queue, two boards, card opens, fits at 390')
await browser.close()
