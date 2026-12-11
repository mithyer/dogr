// Worker for dogr.dev. wrangler.jsonc sends exactly these addresses here; everything else on dogr.dev is a plain file from
// ./dist (built from ./site by build-site.mjs) that Cloudflare serves without running this code.
//   /setup.sh  passes through the script that is on the main branch of the dogr repository on GitHub.
//   /get       sends people to the app in the App Store. The download buttons and the QR code of the home page point here, so the
//              place they lead to can change without touching the page or the printed code.
//   /get/mac, /get/mac-intel, /get/windows, /get/linux, /get/linux-arm64  send people to the newest package of the desktop app
//              (disk image for a Mac with Apple Silicon or Intel, ZIP for Windows, .tar.gz archive for a Linux PC with x86_64 or
//              Arm64), found through the small file the release script keeps on GitHub (desktop-download.js). The download buttons of the home page and of the desktop page point here.
//   /          the home page: picks a language (what the visitor picked, else the browser's, else English) and answers with it.
//   /whatsnew (and /whatsnew/)  the "What's new" page, which has a page per language like the home page: chosen the same way.
//   /desktop (and /desktop/)    the Dogr Desktop page, which has a page per language like the home page: chosen the same way.
//   /desktop/whatsnew (and with a slash)  the "What's new" page of the Dogr Desktop app, a page per language, chosen the same way.
//   /_geo      tells the page which language people in the visitor's country usually read, for the "Suggested" part of its menu.
// TEST:tests/site.test.mjs

import { APP_STORE_URL } from "./app-store.js";
import { languageForCountry, pickLanguage } from "./lang.js";
import { DESKTOP_DOWNLOADS, desktopFileUrl, desktopPackageUrl, desktopReleasesUrl } from "./desktop-download.js";

/** Where the script lives. Whatever is on this branch is what the next person runs, exactly as with the GitHub address. */
const SCRIPT_URL = "https://raw.githubusercontent.com/mithyer/dogr/main/setup.sh";

/** How long Cloudflare may keep a copy of the script, in seconds. A new push reaches people within about this time. */
const CACHE_SECONDS = 60;

/**
 * The addresses that answer with the page of the visitor's language, and where that page lives in each language folder.
 * The "What's new" page answers with and without the closing slash. TEST:tests/site.test.mjs[worker: the home page]
 */
const LANGUAGE_PAGES = { "/": "", "/whatsnew": "whatsnew/", "/whatsnew/": "whatsnew/", "/desktop": "desktop/", "/desktop/": "desktop/", "/desktop/whatsnew": "desktop/whatsnew/", "/desktop/whatsnew/": "desktop/whatsnew/" };
/** The first line a real script has. Anything else (an HTML error page, say) must never reach `| sh`. */
const SHEBANG = "#!/bin/sh";

/**
 * Builds a plain-text error answer.
 * @param {number} status HTTP status; 4xx and 5xx make `curl -f` stop, so nothing is piped into `sh`.
 * @param {string} message One line telling the person what went wrong.
 * @returns {Response} The answer, never cached.
 */
function failure(status, message) {
  return new Response(`${message}\n`, {
    status,
    headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" },
  });
}

/**
 * Answers a request for /setup.sh.
 * @param {Request} request The incoming request.
 * @returns {Promise<Response>} The script as plain text, or an error answer with a status above 399.
 */
async function setupScript(request) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return failure(405, "Use GET.");
  }

  let upstream;
  try {
    upstream = await fetch(SCRIPT_URL, { cf: { cacheTtl: CACHE_SECONDS, cacheEverything: true } });
  } catch {
    return failure(502, "The script could not be fetched from GitHub. Try again in a minute.");
  }
  if (!upstream.ok) return failure(502, "GitHub did not give out the script. Try again in a minute.");

  // Read the whole script (about 100 KB) so it can be checked before a single byte is sent on.
  const script = await upstream.text();
  if (!script.startsWith(SHEBANG)) return failure(502, "What GitHub returned is not the setup script.");

  return new Response(request.method === "HEAD" ? null : script, {
    headers: {
      "content-type": "text/plain; charset=utf-8",
      "cache-control": `public, max-age=${CACHE_SECONDS}`,
      "x-content-type-options": "nosniff",
    },
  });
}

/**
 * Answers a request for /get with a temporary redirect to the App Store page of the app.
 * It is temporary (302) and never kept, because the target is expected to change (a test build, another store page).
 * @param {Request} request The incoming request.
 * @returns {Response} The redirect, or a plain 405 for anything but GET and HEAD.
 */
function getApp(request) {
  if (request.method !== "GET" && request.method !== "HEAD") return failure(405, "Use GET.");
  return new Response(null, { status: 302, headers: { location: APP_STORE_URL, "cache-control": "private, no-store" } });
}

/**
 * Answers a request for /get/mac, /get/mac-intel, /get/windows, /get/linux or /get/linux-arm64 with a temporary redirect to the
 * newest package of the desktop app (a disk image for a Mac, a ZIP for Windows, a `.tar.gz` archive for Linux).
 * The package is found through the small file of that kind of computer (see desktop-download.js), kept by Cloudflare for
 * `CACHE_SECONDS`, so a new release reaches the page within about a minute without a new deployment. When the file cannot
 * be read or does not look right (for Linux this is the case until the first release is published), the visitor goes to the
 * releases page of the repository that holds that kind's packages instead of seeing an error.
 * The answer is temporary (302) and never kept by the browser, because the target changes with every release.
 * @param {Request} request The incoming request.
 * @param {string} target The kind of computer, for example "macos-arm64"; a value of `DESKTOP_DOWNLOADS`.
 * @returns {Promise<Response>} The redirect, or a plain 405 for anything but GET and HEAD.
 * TEST:tests/site.test.mjs[worker: /get/mac]
 */
async function getDesktop(request, target) {
  if (request.method !== "GET" && request.method !== "HEAD") return failure(405, "Use GET.");
  const releases = desktopReleasesUrl(target);
  let location = releases;
  try {
    const file = await fetch(desktopFileUrl(target), { cf: { cacheTtl: CACHE_SECONDS, cacheEverything: true } });
    // Only an answer that passes the checks gives a direct address; anything else keeps the releases page.
    if (file.ok) location = desktopPackageUrl(await file.text(), target) ?? releases;
  } catch {
    // GitHub did not answer: the releases page is still a good place to send people.
  }
  return new Response(null, { status: 302, headers: { location, "cache-control": "private, no-store" } });
}

/**
 * Answers a request for a page that exists once per language ("/", the home page, and "/whatsnew", the "What's new" page):
 * the page in the language that suits the visitor.
 * English is sent as the page itself (status 200), not as a redirect, because link-preview fetchers and crawlers send no
 * language and may not follow a redirect. Any other language is a temporary redirect (302) to its own address, which the
 * browser does not remember, so a visitor who later changes language is not stuck. The answer depends on two request
 * headers, so it says so (`Vary`) and is never kept by shared caches.
 * @param {Request} request The incoming request.
 * @param {{ ASSETS: { fetch: (request: Request) => Promise<Response> } }} env The Worker bindings; ASSETS serves the built files.
 * @param {string} folder The page inside a language folder: "" for the home page, "whatsnew/" for the "What's new" page, "desktop/" for the Dogr Desktop page.
 * @returns {Promise<Response>} The English page, a redirect to another language, or a plain 405.
 */
async function languagePage(request, env, folder) {
  if (request.method !== "GET" && request.method !== "HEAD") return failure(405, "Use GET.");
  const url = new URL(request.url);
  const code = pickLanguage({
    cookie: request.headers.get("cookie"),
    accept: request.headers.get("accept-language"),
  });

  if (code !== "en") {
    return new Response(null, {
      status: 302,
      headers: { location: `/${code}/${folder}${url.search}`, vary: "Accept-Language, Cookie", "cache-control": "private, no-store" },
    });
  }
  const page = await env.ASSETS.fetch(new Request(new URL(`/en/${folder}`, url), { method: request.method, headers: request.headers }));
  const answer = new Response(page.body, page);
  answer.headers.set("vary", "Accept-Language, Cookie");
  answer.headers.set("cache-control", "private, max-age=0, must-revalidate");
  return answer;
}

/**
 * Answers /_geo with a language suggested by the WebRTC IP's country (POST), or Cloudflare's request country (GET).
 * The country itself is never sent back, and the answer is never cached.
 * @param {Request & { cf?: { country?: string } }} request The incoming request; `cf.country` comes from Cloudflare.
 * @returns {Promise<Response>} JSON containing a language or null, or an error when the lookup fails.
 * TEST:tests/country.test.mjs
 */
async function geo(request) {
  if (request.method === "GET") return geoAnswer(languageForCountry(request.cf?.country));
  if (request.method !== "POST") return failure(405, "Use GET or POST.");

  try {
    // Do not put the visitor's address in our URL, where it could be retained by access logs.
    const body = await request.text();
    if (body.length > 256) return failure(400, "Invalid address.");
    const { ip } = JSON.parse(body);
    if (!validAddress(ip)) return failure(400, "Invalid address.");
    // The provider sees this address; request only the country and never cache its answer.
    const response = await fetch(`https://ipwho.is/${ip}?fields=success,country_code`, {
      headers: { accept: "application/json" }, signal: AbortSignal.timeout(3000),
    });
    if (!response.ok) return failure(502, "Country lookup failed.");
    const result = await response.json();
    if (result.success !== true || !/^[A-Z]{2}$/.test(result.country_code)) return failure(502, "Country lookup failed.");
    return geoAnswer(languageForCountry(result.country_code));
  } catch {
    return failure(502, "Country lookup failed.");
  }
}

/**
 * Validates an IP literal before inserting it into the fixed provider URL.
 * @param {unknown} ip Candidate address supplied by the browser.
 * @returns {boolean} Whether this is a syntactically valid IPv4 or IPv6 address.
 * TEST:tests/country.test.mjs
 */
function validAddress(ip) {
  if (typeof ip !== "string" || ip.length > 45) return false;
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(ip)) return ip.split(".").every((part) => Number(part) <= 255);
  if (!/^[0-9a-f:]+$/i.test(ip) || !ip.includes(":")) return false;
  try { return new URL(`http://[${ip}]/`).hostname.startsWith("["); } catch { return false; }
}

/**
 * Sends only the suggested language, including null for a country without a suggestion.
 * @param {string | null} language Suggested language.
 * @returns {Response} A private, uncached JSON answer.
 */
function geoAnswer(language) {
  return new Response(JSON.stringify({ language }), {
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "private, no-store" },
  });
}

export default {
  /**
   * Routes the addresses this Worker answers.
   * @param {Request} request The incoming request.
   * @param {{ ASSETS: { fetch: (request: Request) => Promise<Response> } }} env The Worker bindings.
   * @returns {Promise<Response>} The answer; anything unexpected gets a plain 404.
   */
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === "/setup.sh") return setupScript(request);
    if (pathname === "/_geo") return geo(request);
    if (pathname === "/get") return getApp(request);
    if (Object.hasOwn(DESKTOP_DOWNLOADS, pathname)) return getDesktop(request, DESKTOP_DOWNLOADS[pathname]);
    // The address of a page that exists once per language, and the folder of its pages inside each language folder.
    const folder = LANGUAGE_PAGES[pathname];
    if (folder !== undefined) {
      try {
        return await languagePage(request, env, folder);
      } catch {
        // Whatever went wrong, the English page is better than an error.
        return env.ASSETS.fetch(new Request(new URL(`/en/${folder}`, request.url)));
      }
    }
    return failure(404, "Not found.");
  },
};
