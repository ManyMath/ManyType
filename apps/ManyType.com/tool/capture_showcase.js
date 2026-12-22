// Web and phone screenshots for the ManyType.com showcase, run by
// capture_showcase.sh (see there for usage and prerequisites):
//
//   node capture_showcase.js <web|phone> <base-url> <shots-dir> <logs-dir>
//
// Every run starts from an empty browser profile and opens the demo
// workspace with "Explore demo workspace", which seeds the same invented
// content as the app does for anyone who tries it. Requests that leave
// <base-url> are refused, so a run makes none off the machine. Flutter draws
// to a canvas, so the script turns on Flutter's semantics tree, finds
// controls by their accessible labels and clicks or taps their centres.
// Nothing is injected into the app or its database. The dark shots are the
// same pages with the browser's colour scheme switched to dark; the app
// follows it.
//
// Set DEBUG=1 to keep a screenshot and a dump of the semantics tree for each
// stage in logs-dir. A failed run writes failure.png and failure.txt there
// and exits with status 1.

const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");

const PLATFORM = process.argv[2];
const BASE = (process.argv[3] || "").replace(/\/$/, "");
const OUT = path.resolve(process.argv[4] || ".");
const LOGS = path.resolve(process.argv[5] || "capture-logs");
const DEBUG = !!process.env.DEBUG;
const CHANNEL = process.env.CHANNEL || "chrome";

// Shot name and the demo page it shows, per platform.
const VIEWS = {
  web: [["web", "Projects"]],
  phone: [
    ["phone", "Start here"],
    ["phone-2", "Weekend on the coast"],
  ],
};

const CONTEXT = {
  web: { viewport: { width: 1152, height: 720 }, deviceScaleFactor: 2 },
  phone: {
    viewport: { width: 390, height: 844 },
    deviceScaleFactor: 2,
    isMobile: true,
    hasTouch: true,
  },
};

let page;
let stage = 0;

function log(...args) {
  console.log(new Date().toISOString().slice(11, 19), PLATFORM, ...args);
}

// One line per semantics node: tag, role, label, own text or value, rect.
async function dump() {
  return page.evaluate(() =>
    [...document.querySelectorAll("flt-semantics, input, textarea")]
      .map((e) => {
        const r = e.getBoundingClientRect();
        const own = [...e.childNodes]
          .filter((n) => n.nodeType === 3)
          .map((n) => n.textContent)
          .join("");
        return [
          e.tagName.toLowerCase(),
          e.getAttribute("role") || "",
          JSON.stringify(e.getAttribute("aria-label") || ""),
          JSON.stringify((own || e.value || "").slice(0, 100)),
          [r.x, r.y, r.width, r.height].map(Math.round).join(","),
        ].join(" | ");
      })
      .filter((line) => !/^flt-semantics \|  \| "" \| "" \|/.test(line))
      .join("\n")
  );
}

async function checkpoint(name) {
  stage += 1;
  log("stage", stage, name);
  if (!DEBUG) return;
  const base = path.join(LOGS, `${PLATFORM}-${String(stage).padStart(2, "0")}-${name}`);
  await page.screenshot({ path: base + ".png" });
  fs.writeFileSync(base + ".txt", await dump());
}

// A node's label is its aria-label, or else its own text. `match` is a
// string (exact) or { starts: "..." }. `role` filters by ARIA role or tag.
function finder({ match, role }) {
  for (const e of document.querySelectorAll("flt-semantics, input, textarea")) {
    if (role && e.getAttribute("role") !== role && e.tagName.toLowerCase() !== role) continue;
    const own = [...e.childNodes]
      .filter((n) => n.nodeType === 3)
      .map((n) => n.textContent)
      .join("");
    const label = e.getAttribute("aria-label") || own || "";
    const ok = typeof match === "string" ? label === match : label.startsWith(match.starts);
    if (!ok) continue;
    const r = e.getBoundingClientRect();
    if (r.width > 0 && r.height > 0) return { x: r.x, y: r.y, w: r.width, h: r.height };
  }
  return null;
}

async function find(match, opts = {}) {
  const handle = await page.waitForFunction(
    finder,
    { match, role: opts.role || null },
    { timeout: opts.timeout || 30000 }
  );
  return handle.jsonValue();
}

async function present(match, role) {
  return page.evaluate(finder, { match, role: role || null });
}

async function settle(ms = 400) {
  await page.waitForTimeout(ms);
}

async function press(match, opts = {}) {
  let r = await find(match, opts);
  // Scroll a control below the fold into view first.
  const height = page.viewportSize().height;
  for (let i = 0; i < 8 && r.y + r.h > height - 8; i++) {
    await page.mouse.move(r.x + r.w / 2, height / 2);
    await page.mouse.wheel(0, Math.min(400, r.y + r.h - height / 2));
    await settle(500);
    r = await find(match, opts);
  }
  const x = r.x + r.w / 2;
  const y = r.y + r.h / 2;
  if (PLATFORM === "phone") await page.touchscreen.tap(x, y);
  else await page.mouse.click(x, y);
  await settle(opts.wait);
}

async function openDemo() {
  await page.goto(`${BASE}/home/`, { waitUntil: "networkidle" });
  await page.waitForFunction(() => !!document.querySelector("flt-semantics-placeholder"), null, {
    timeout: 60000,
  });
  // Turn on Flutter's semantics tree so controls can be found by label.
  await page.evaluate(() => document.querySelector("flt-semantics-placeholder").click());
  await find("Explore demo workspace", { role: "button", timeout: 60000 });
  await checkpoint("onboarding");
  await press("Explore demo workspace", { role: "button" });
  // The demo opens on Start here once the seed has finished.
  await find("Page title", { timeout: 180000 });
  await settle(1500);
  await checkpoint("demo");
}

// Opens a demo page from the page list. On a phone the list is a screen of
// its own, behind the open page. The demo opens on Start here.
let current = "Start here";

async function openPage(name) {
  if (name === current) return;
  if (PLATFORM === "phone") {
    for (const back of ["Back to library", "Back"]) {
      if (await present(back, "button")) {
        await press(back, { role: "button", wait: 800 });
        break;
      }
    }
  }
  await press(await rowFor(name), { role: "button", wait: 2000 });
  current = name;
}

// The page list labels a row "Open <type> <name>", unlike the "Open <name>"
// links inside pages.
async function rowFor(name) {
  const handle = await page.waitForFunction(
    (wanted) => {
      for (const e of document.querySelectorAll("flt-semantics[role=button]")) {
        const own = [...e.childNodes]
          .filter((n) => n.nodeType === 3)
          .map((n) => n.textContent)
          .join("");
        const label = e.getAttribute("aria-label") || own || "";
        if (label.startsWith("Open ") && label.endsWith(" " + wanted) && label !== "Open " + wanted) {
          return label;
        }
      }
      return null;
    },
    name,
    { timeout: 60000 }
  );
  return handle.jsonValue();
}

// Leave the page at rest: nothing focused or hovered, scrolled to the top.
async function rest() {
  if (PLATFORM === "web") await page.mouse.move(576, 28);
  await settle(1500);
}

(async () => {
  if (!VIEWS[PLATFORM]) throw new Error("platform must be web or phone");
  fs.mkdirSync(OUT, { recursive: true });
  fs.mkdirSync(LOGS, { recursive: true });
  const browser = await chromium.launch({
    headless: true,
    ...(CHANNEL === "chromium" ? {} : { channel: CHANNEL }),
  });
  try {
    // A fresh context has empty storage, so the app starts at onboarding.
    const context = await browser.newContext({
      ...CONTEXT[PLATFORM],
      colorScheme: "light",
      timezoneId: "UTC",
    });
    // Nothing leaves the machine: refuse every request not to BASE.
    await context.route("**/*", (route) =>
      route.request().url().startsWith(BASE + "/") ? route.continue() : route.abort()
    );
    page = await context.newPage();
    page.on("pageerror", (e) => log("pageerror", String(e).slice(0, 300)));

    await openDemo();
    for (const theme of ["light", "dark"]) {
      await page.emulateMedia({ colorScheme: theme });
      for (const [shot, name] of VIEWS[PLATFORM]) {
        await openPage(name);
        await rest();
        await checkpoint(`${shot}-${theme}`);
        const file = path.join(OUT, `${shot}-${theme}.png`);
        await page.screenshot({ path: file });
        log("captured", path.basename(file));
      }
    }
  } catch (error) {
    console.error(error);
    if (page) {
      await page.screenshot({ path: path.join(LOGS, `${PLATFORM}-failure.png`) }).catch(() => {});
      fs.writeFileSync(path.join(LOGS, `${PLATFORM}-failure.txt`), await dump().catch(() => ""));
    }
    process.exitCode = 1;
  } finally {
    await browser.close();
  }
})();
