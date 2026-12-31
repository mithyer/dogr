// Tests of the dogr.dev site: the language rules (lang.js), the build (build-site.mjs) and the Worker (worker.js).
// Run from the repository root with:  node --test tests/site.test.mjs
// No network and no Cloudflare: the Worker is called with plain Request objects and a stand-in for the file store.

import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, describe, test } from "node:test";
import { fileURLToPath } from "node:url";

import {
  DESKTOP_FOLDER,
  DESKTOP_WHATSNEW_FILE,
  DESKTOP_WHATSNEW_FOLDER,
  PLAIN_PAGES,
  UPDATE_RULES_DIR,
  WHATSNEW_FOLDER,
  build,
  canonicalOf,
  checkDesktopWhatsNew,
  checkStrings,
  checkUpdateRules,
  checkUpdateRulesFolder,
  checkWhatsNew,
  checkWhatsNewFolder,
  compareVersions,
  latestWhatsNew,
  loadStrings,
  parseCsv,
  placeholdersOf,
  renderPage,
  sitemap,
  updateRulesName,
} from "../build-site.mjs";
import {
  COUNTRY_LANGUAGE,
  LANGUAGES,
  isCode,
  languageForCountry,
  languageFromAccept,
  languageFromCookie,
  matchTag,
  parseAcceptLanguage,
  pickLanguage,
} from "../lang.js";
import { APP_STORE_URL } from "../app-store.js";
import { DESKTOP_DOWNLOADS, DESKTOP_RELEASES_URL, desktopFileUrl, desktopPackageUrl, desktopReleasesUrl } from "../desktop-download.js";
import worker from "../worker.js";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const TEMPLATE = readFileSync(join(ROOT, "site", "page.html"), "utf8");
/** The template of the "What's new" page; it shares the strings table with the home page. */
const WHATSNEW_TEMPLATE = readFileSync(join(ROOT, "site", "whatsnew.html"), "utf8");
/** The template of the Dogr Desktop page (/desktop); it shares the strings table with the home page too. */
const DESKTOP_TEMPLATE = readFileSync(join(ROOT, "site", "desktop.html"), "utf8");
/** The template of the "What's new" page of Dogr Desktop (/desktop/whatsnew); it shares the strings table too. */
const DESKTOP_WHATSNEW_TEMPLATE = readFileSync(join(ROOT, "site", "desktop-whatsnew.html"), "utf8");
const STRINGS_FILE = join(ROOT, "site", "i18n", "strings.csv");

// The five pictures are the current App Store scenes, with descriptions for their actual contents.
// TEST:site.test.mjs[App Store screenshots]
describe("App Store screenshots", () => {
  test("the page references the current scenes and each asset is present", () => {
    for (const [name, alt] of [
      ["iphone-machines-v05.jpg", "hero.alt"],
      ["iphone-workspaces-v05.jpg", "r1.alt"],
      ["iphone-preview-v05.jpg", "r2.alt"],
      ["iphone-conversation-v05.jpg", "r3.alt"],
      ["ipad-panels-v05.jpg", "r5.alt"],
    ]) {
      assert.ok(TEMPLATE.includes(`src="/img/${name}"`), name);
      assert.ok(TEMPLATE.includes(`alt="{{@${alt}}}"`), alt);
      assert.ok(readFileSync(join(ROOT, "site", "img", name)).length > 0, name);
    }
  });
});

describe("language table", () => {
  test("the twelve languages of the app, each code once", () => {
    assert.equal(LANGUAGES.length, 12);
    assert.equal(new Set(LANGUAGES.map((language) => language.code)).size, 12);
    assert.deepEqual(
      LANGUAGES.map((language) => language.code),
      ["en", "de", "es", "ko", "ja", "zh", "zh-tw", "ru", "it", "fr", "pt", "tr"],
    );
  });

  test("isCode accepts our codes and nothing else", () => {
    assert.ok(isCode("zh-tw"));
    assert.ok(!isCode("zh-TW"), "codes are lower case");
    assert.ok(!isCode("xx"));
    assert.ok(!isCode(undefined));
    assert.ok(!isCode(null));
  });
});

describe("matchTag", () => {
  test("plain and regional tags go to the language", () => {
    assert.equal(matchTag("de"), "de");
    assert.equal(matchTag("de-CH"), "de");
    assert.equal(matchTag("EN-us"), "en");
    assert.equal(matchTag("fr_CA"), "fr");
    assert.equal(matchTag("ja-JP"), "ja");
  });

  test("Chinese is split into Simplified and Traditional", () => {
    assert.equal(matchTag("zh"), "zh");
    assert.equal(matchTag("zh-CN"), "zh");
    assert.equal(matchTag("zh-Hans"), "zh");
    assert.equal(matchTag("zh-SG"), "zh");
    assert.equal(matchTag("zh-TW"), "zh-tw");
    assert.equal(matchTag("zh-HK"), "zh-tw");
    assert.equal(matchTag("zh-MO"), "zh-tw");
    assert.equal(matchTag("zh-Hant"), "zh-tw");
    assert.equal(matchTag("zh-Hant-TW"), "zh-tw");
  });

  test("Portuguese of either country is our Brazilian one", () => {
    assert.equal(matchTag("pt"), "pt");
    assert.equal(matchTag("pt-PT"), "pt");
    assert.equal(matchTag("pt-BR"), "pt");
  });

  test("anything we do not have gives null", () => {
    assert.equal(matchTag("*"), null);
    assert.equal(matchTag(""), null);
    assert.equal(matchTag("nl"), null);
    assert.equal(matchTag("sv-SE"), null);
    assert.equal(matchTag("zh-tw-x"), "zh-tw", "a private-use tail does not matter");
  });
});

describe("Accept-Language", () => {
  test("tags come best first, equal weights keep the written order", () => {
    assert.deepEqual(parseAcceptLanguage("de;q=0.5, fr, ja;q=0.9, it"), ["fr", "it", "ja", "de"]);
  });

  test("q=0 means not acceptable", () => {
    assert.deepEqual(parseAcceptLanguage("de;q=0, fr;q=0.0, ja"), ["ja"]);
  });

  test("empty and missing headers give nothing", () => {
    assert.deepEqual(parseAcceptLanguage(""), []);
    assert.deepEqual(parseAcceptLanguage(undefined), []);
    assert.deepEqual(parseAcceptLanguage(null), []);
  });

  test("a bad weight is read as 1 and does not break the rest", () => {
    assert.deepEqual(parseAcceptLanguage("de;q=abc, fr;q=0.8"), ["de", "fr"]);
  });

  test("the first language we have wins; English counts", () => {
    assert.equal(languageFromAccept("de-CH, fr;q=0.8"), "de");
    assert.equal(languageFromAccept("nl, sv;q=0.8, es;q=0.5"), "es");
    assert.equal(languageFromAccept("en-US,en;q=0.9,ja;q=0.8"), "en");
    assert.equal(languageFromAccept("nl, sv"), null);
    assert.equal(languageFromAccept("*"), null);
    assert.equal(languageFromAccept(undefined), null);
  });
});

describe("cookie and the final choice", () => {
  test("the cookie is read among others, and only with a valid language", () => {
    assert.equal(languageFromCookie("a=1; lang=ja; b=2"), "ja");
    assert.equal(languageFromCookie("lang=zh-tw"), "zh-tw");
    assert.equal(languageFromCookie("lang=xx"), null);
    assert.equal(languageFromCookie("lang=ZH"), null);
    assert.equal(languageFromCookie("language=ja"), null);
    assert.equal(languageFromCookie(""), null);
    assert.equal(languageFromCookie(undefined), null);
  });

  test("what the visitor picked beats the browser, the browser beats the default", () => {
    assert.equal(pickLanguage({ cookie: "lang=en", accept: "de" }), "en");
    assert.equal(pickLanguage({ cookie: "lang=ja", accept: "en" }), "ja");
    assert.equal(pickLanguage({ cookie: "lang=bogus", accept: "fr" }), "fr");
    assert.equal(pickLanguage({ cookie: null, accept: "nl" }), "en");
    assert.equal(pickLanguage({}), "en");
  });
});

describe("country guess", () => {
  test("known countries", () => {
    assert.equal(languageForCountry("CN"), "zh");
    assert.equal(languageForCountry("TW"), "zh-tw");
    assert.equal(languageForCountry("HK"), "zh-tw");
    assert.equal(languageForCountry("JP"), "ja");
    assert.equal(languageForCountry("kr"), "ko", "lower case is accepted");
    assert.equal(languageForCountry("DE"), "de");
    assert.equal(languageForCountry("CH"), "de");
    assert.equal(languageForCountry("FR"), "fr");
    assert.equal(languageForCountry("BR"), "pt");
    assert.equal(languageForCountry("MX"), "es");
    assert.equal(languageForCountry("RU"), "ru");
    assert.equal(languageForCountry("TR"), "tr");
  });

  test("no guess for the rest, for Tor and for unknown", () => {
    assert.equal(languageForCountry("US"), null);
    assert.equal(languageForCountry("T1"), null);
    assert.equal(languageForCountry("XX"), null);
    assert.equal(languageForCountry(undefined), null);
    assert.equal(languageForCountry(null), null);
  });

  test("every country in the table points at a language we have", () => {
    for (const [country, code] of Object.entries(COUNTRY_LANGUAGE)) {
      assert.match(country, /^[A-Z]{2}$/);
      assert.ok(isCode(code), `${country} -> ${code}`);
    }
  });
});

describe("string checks", () => {
  const template = "<p>{{a}}</p><img alt=\"{{@b}}\"><p>{{c}}</p>";
  const english = {
    a: "Hello <a href=\"/x\">link</a>",
    b: "Picture",
    c: "Version 17.5 and 12 languages",
  };
  const good = () => ({ en: { ...english }, de: { a: "Hallo <a href=\"/x\">Link</a>", b: "Bild", c: "Version 17.5 und 12 Sprachen" } });

  test("a matching set has no problem", () => {
    assert.deepEqual(checkStrings(good(), template), []);
  });

  test("a missing key, an extra key and a key nobody uses are found", () => {
    const strings = good();
    delete strings.de.b;
    strings.de.extra = "x";
    assert.ok(checkStrings(strings, template).some((line) => line.includes('de: missing "b"')));
    assert.ok(checkStrings(strings, template).some((line) => line.includes('de: "extra" is not in the English column')));
    const unused = { ...good(), en: { ...english, spare: "s" }, de: { ...good().de, spare: "s" } };
    assert.ok(checkStrings(unused, template).some((line) => line.includes('"spare" is not used by the template')));
    assert.ok(checkStrings(good(), template + "{{nope}}").some((line) => line.includes('"nope"')));
  });

  test("changed links, lost numbers, bare ampersands and stray brackets are found", () => {
    let strings = good();
    strings.de.a = "Hallo <a href=\"/y\">Link</a>";
    assert.ok(checkStrings(strings, template).some((line) => line.includes("different tags")));
    strings = good();
    strings.de.a = "Hallo Link";
    assert.ok(checkStrings(strings, template).some((line) => line.includes("different tags")));
    strings = good();
    strings.de.c = "Version 17 und zwölf Sprachen";
    assert.ok(checkStrings(strings, template).some((line) => line.includes("lost the number")));
    strings = good();
    strings.de.b = "Bild & Ton";
    assert.ok(checkStrings(strings, template).some((line) => line.includes("bare &")));
    strings = good();
    strings.de.b = "Bild < Ton";
    assert.ok(checkStrings(strings, template).some((line) => line.includes("stray")));
    strings = good();
    strings.de.b = "{{a}}";
    assert.ok(checkStrings(strings, template).some((line) => line.includes("contains a placeholder")));
  });

  test("tags may be reordered by a translation", () => {
    const strings = { en: { a: "<b>x</b> and <i>y</i>" }, de: { a: "<i>y</i> und <b>x</b>" } };
    assert.deepEqual(checkStrings(strings, "{{a}}"), []);
  });

  test("a string used as plain text must not carry markup", () => {
    const strings = { en: { a: "x <b>y</b>" } };
    assert.ok(checkStrings(strings, "{{@a}}").some((line) => line.includes("plain text but contains markup")));
  });

  test("the placeholders of a template are sorted by kind, and comments are ignored", () => {
    const found = placeholdersOf("<!-- {{ignored}} --> {{a}} {{@b}} {{$c}}");
    assert.deepEqual([...found.html], ["a"]);
    assert.deepEqual([...found.text], ["b"]);
    assert.deepEqual([...found.computed], ["c"]);
  });
});

describe("the string table (CSV)", () => {
  test("quoted cells keep commas, doubled quotes and line breaks; blank lines and CRLF are fine", () => {
    const rows = parseCsv('k,v\r\n"a,b","say ""hi"""\r\n\r\n"two\nlines",x\n');
    assert.deepEqual(rows, [
      ["k", "v"],
      ["a,b", 'say "hi"'],
      ["two\nlines", "x"],
    ]);
  });

  test("the last row needs no line break, and an empty cell stays an empty cell", () => {
    assert.deepEqual(parseCsv("a,,c"), [["a", "", "c"]]);
    assert.deepEqual(parseCsv(""), []);
  });

  /** Writes a table into a scratch folder and loads it. */
  function load(text) {
    const dir = mkdtempSync(join(tmpdir(), "dogr-csv-"));
    try {
      const file = join(dir, "strings.csv");
      writeFileSync(file, text);
      return loadStrings(file);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }
  const HEADER = "key," + LANGUAGES.map(({ code }) => code).join(",");
  const row = (key, ...cells) => [key, ...LANGUAGES.map((_, i) => cells[i] ?? `t${i}`)].join(",");

  test("the header may spell zh-TW as the app does, and every language gets its own column", () => {
    const { strings, problems } = load(`${HEADER.replace("zh-tw", "zh-TW")}\n${row("a")}\n`);
    assert.deepEqual(problems, []);
    assert.equal(strings.en.a, "t0");
    assert.equal(strings["zh-tw"].a, "t6");
  });

  test("a wrong header, a short row, an empty cell and a repeated key are all reported", () => {
    assert.ok(load("key,en\na,b\n").problems.some((line) => line.includes("the header must be")));
    assert.ok(load(`${HEADER}\na,only,three\n`).problems.some((line) => line.includes("cells instead of")));
    assert.ok(load(`${HEADER}\n${row("a", "")}\n`).problems.some((line) => line.includes('en: "a" is empty')));
    assert.ok(load(`${HEADER}\n${row("a")}\n${row("a")}\n`).problems.some((line) => line.includes("appears twice")));
  });

  test("a missing file is a problem, not a crash", () => {
    assert.ok(loadStrings(join(tmpdir(), "no-such-dogr-strings.csv")).problems.length > 0);
  });
});

describe("the update rules file of the app", () => {
  const good = JSON.stringify({
    schema: 1,
    releases: { "0.3": "orange", "0.4": "green", "0.5.1": "red" },
    appBelow: [{ version: "0.3", level: "orange" }, { version: "0.10", level: "red" }],
  });
  test("versions are compared as numbers, not as text", () => {
    assert.ok(compareVersions("0.10", "0.9") > 0);
    assert.equal(compareVersions("0.2", "0.2.0"), 0);
    assert.ok(compareVersions("1.0", "0.99.9") > 0);
    assert.ok(compareVersions("0.2.1", "0.3") < 0);
  });
  test("the format number is part of the file name, and the real folder passes", () => {
    assert.equal(updateRulesName(1), "update-rules-1.json");
    assert.equal(updateRulesName(2), "update-rules-2.json");
    assert.deepEqual(checkUpdateRulesFolder(join(ROOT, "site")), []);
    assert.deepEqual(checkUpdateRules(good), []);
  });
  test("every file of the folder is built to /ios/ unchanged, so old apps keep their old format", () => {
    const out = mkdtempSync(join(tmpdir(), "dogr-rules-"));
    try {
      assert.deepEqual(build({ outDir: out }).problems, []);
      const folder = join(ROOT, "site", UPDATE_RULES_DIR);
      assert.ok(readdirSync(folder).includes(updateRulesName(1)));
      for (const name of readdirSync(folder)) {
        assert.equal(readFileSync(join(out, UPDATE_RULES_DIR, name), "utf8"), readFileSync(join(folder, name), "utf8"), name);
      }
    } finally {
      rmSync(out, { recursive: true, force: true });
    }
  });
  test("the folder check wants format 1, refuses odd names, and checks the number inside against the name", () => {
    const site = mkdtempSync(join(tmpdir(), "dogr-rules-site-"));
    try {
      const folder = join(site, UPDATE_RULES_DIR);
      mkdirSync(folder);
      assert.match(checkUpdateRulesFolder(site)[0], /update-rules-1\.json: missing/);
      writeFileSync(join(folder, "update-rules-1.json"), good);
      assert.deepEqual(checkUpdateRulesFolder(site), []);
      // A second format sits beside the first, and is checked on its own number.
      writeFileSync(join(folder, "update-rules-2.json"), good.replace('"schema":1', '"schema":2'));
      assert.deepEqual(checkUpdateRulesFolder(site), []);
      writeFileSync(join(folder, "update-rules-3.json"), good);
      assert.match(checkUpdateRulesFolder(site)[0], /update-rules-3\.json: "schema" must be 3/);
      rmSync(join(folder, "update-rules-3.json"));
      writeFileSync(join(folder, "update-rule-4.json"), good);
      assert.match(checkUpdateRulesFolder(site)[0], /update-rule-4\.json: not a rules file/);
    } finally {
      rmSync(site, { recursive: true, force: true });
    }
  });
  test("a broken file is refused, so a typo cannot turn a red reminder into nothing", () => {
    const edit = (change) => {
      const rules = JSON.parse(good);
      change(rules);
      return checkUpdateRules(JSON.stringify(rules));
    };
    assert.match(checkUpdateRules("{nope")[0], /not valid JSON/);
    assert.match(checkUpdateRules("[]")[0], /must be a JSON object/);
    assert.match(edit((r) => { r.schema = 2; })[0], /"schema" must be 1, the number in the file name/);
    assert.match(edit((r) => { r.releases["0.4"] = "reed"; })[0], /expected green, orange or red/);
    assert.match(edit((r) => { r.releases["3"] = "red"; })[0], /not a version/);
    assert.match(edit((r) => { r.releases["0.3.x"] = "red"; })[0], /not a version/);
    assert.match(edit((r) => { delete r.releases["0.4"]; r.releases["0.2"] = "red"; })[0], /must come after/);
    assert.match(edit((r) => { r.appBelow = {}; })[0], /"appBelow" must be a list/);
    assert.match(edit((r) => { r.appBelow[0].level = "blue"; })[0], /appBelow\[0\] has the level/);
    assert.match(edit((r) => { r.appBelow.reverse(); })[0], /must come after/);
    assert.match(edit((r) => { r.appBelow.push({ level: "red" }); })[0], /needs a "version"/);
    assert.match(edit((r) => { r.releases = []; })[0], /"releases" must be an object/);
  });
});
// The data file the "What's new" page draws itself from. TEST:tests/site.test.mjs[the What's new page]
describe("the What's new data file", () => {
  const good = JSON.stringify({
    schema: 1,
    versions: [
      { version: "0.10", notes: { en: "Ten\n\n• a", de: "Zehn" } },
      { version: "0.9", notes: { en: "Nine" } },
    ],
  });
  /** Checks the good file after one change. */
  const edit = (change) => {
    const data = JSON.parse(good);
    change(data);
    return checkWhatsNew(JSON.stringify(data));
  };

  test("a good file passes, and the real one does too", () => {
    assert.deepEqual(checkWhatsNew(good), []);
    assert.deepEqual(checkWhatsNewFolder(join(ROOT, "site")), []);
  });

  test("the newest version is the first one, compared as numbers", () => {
    assert.equal(latestWhatsNew(join(ROOT, "site")), JSON.parse(readFileSync(join(ROOT, "site", "whatsnew-1.json"), "utf8")).versions[0].version);
    // 0.10 comes before 0.9 although it sorts lower as text.
    assert.match(edit((d) => d.versions.reverse())[0], /"0\.10" must come before "0\.9"/);
  });

  test("a broken file is refused, so a typo cannot turn into an empty or wrongly ordered page", () => {
    assert.match(checkWhatsNew("{nope")[0], /not valid JSON/);
    assert.match(checkWhatsNew("[]")[0], /must be a JSON object/);
    assert.match(edit((d) => { d.schema = 2; })[0], /"schema" must be 1/);
    assert.match(edit((d) => { d.versions = []; })[0], /at least one version/);
    assert.match(edit((d) => { d.versions[1].version = "0.10"; })[0], /must come before/);
    assert.match(edit((d) => { d.versions[0].version = "ten"; })[0], /needs a "version"/);
    assert.match(edit((d) => { d.versions[0].notes = []; })[0], /"notes" must be an object/);
    assert.match(edit((d) => { delete d.versions[1].notes.en; d.versions[1].notes.de = "Neun"; })[0], /needs an English text/);
    assert.match(edit((d) => { d.versions[0].notes.xx = "?"; })[0], /"xx" is not a language code/);
    assert.match(edit((d) => { d.versions[0].notes.de = "   "; })[0], /the de text must be a non-empty string/);
    assert.match(edit((d) => { d.versions[0].notes.de = 7; })[0], /the de text must be a non-empty string/);
    assert.match(edit((d) => { d.versions[0].notes.de = "x".repeat(4001); })[0], /longer than 4000/);
  });

  test("the folder check wants format 1 and checks every whatsnew file", () => {
    const site = mkdtempSync(join(tmpdir(), "dogr-whatsnew-site-"));
    try {
      assert.match(checkWhatsNewFolder(site)[0], /whatsnew-1\.json: missing/);
      writeFileSync(join(site, "whatsnew-1.json"), good);
      assert.deepEqual(checkWhatsNewFolder(site), []);
      writeFileSync(join(site, "whatsnew-2.json"), good);
      assert.match(checkWhatsNewFolder(site)[0], /whatsnew-2\.json: "schema" must be 2/);
    } finally {
      rmSync(site, { recursive: true, force: true });
    }
  });
});

describe("the real site", () => {
  const out = mkdtempSync(join(tmpdir(), "dogr-site-"));
  after(() => rmSync(out, { recursive: true, force: true }));

  test("the string table matches English and the template", () => {
    const { strings, problems } = loadStrings(STRINGS_FILE);
    assert.deepEqual(problems, []);
    // The table serves all the templates, so a key is "used" when any of them asks for it.
    assert.deepEqual(checkStrings(strings, `${TEMPLATE}\n${WHATSNEW_TEMPLATE}\n${DESKTOP_TEMPLATE}\n${DESKTOP_WHATSNEW_TEMPLATE}`), []);
  });

  const result = build({ outDir: out });

  test("it builds without problems and writes one page per language", () => {
    assert.deepEqual(result.problems, []);
    assert.equal(result.pages.length, 12);
    for (const { code } of LANGUAGES) {
      assert.ok(readdirSync(join(out, code)).includes("index.html"), code);
    }
    for (const file of ["style.css", "page.js", "lang.js", "icon.svg", "sitemap.xml", "robots.txt"]) {
      assert.ok(readdirSync(out).includes(file), file);
    }
  });

  test("each page says its own language, is complete, and offers English", () => {
    for (const { code, html, name } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      assert.ok(page.includes(`<html lang="${html}">`), code);
      assert.ok(!page.includes("{{"), `${code}: a placeholder is left`);
      assert.ok(!page.includes("<!--"), `${code}: a comment is left`);
      assert.equal((page.match(/rel="alternate" hreflang=/g) ?? []).length, 13, `${code}: 12 languages and x-default`);
      assert.ok(page.includes('hreflang="x-default" href="https://dogr.dev/"'), code);
      const expectedCanonical = code === "en" ? "https://dogr.dev/" : `https://dogr.dev/${code}/`;
      assert.ok(page.includes(`<link rel="canonical" href="${expectedCanonical}">`), `${code}: canonical`);
      // The page ships English and its own language only; page.js adds the browser's and the country's when the menu opens.
      assert.equal((page.match(/data-code="/g) ?? []).length, code === "en" ? 1 : 2, `${code}: the menu lists English and the page's own language only`);
      assert.ok(page.includes('data-code="en"'), `${code}: English is always in the menu`);
      assert.ok(!page.includes('class="suggest"'), `${code}: no separate group of suggestions`);
      assert.equal((page.match(/aria-current="true"/g) ?? []).length, 1, `${code}: exactly one current language`);
      assert.ok(page.includes(`<span>${name}</span>`), `${code}: the button shows the language name`);
      assert.ok(page.includes(`data-current="${code}"`), code);
      assert.ok(page.includes('<a href="/en/" lang="en"'), `${code}: English is always one click away, at its fixed address`);
    }
  });

  test("the pages keep the facts that must not change", () => {
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      assert.ok(page.includes("curl -fsSL https://dogr.dev/setup.sh | sh"), `${code}: the command`);
      assert.ok(page.includes("mailto:fb@dogr.dev"), `${code}: the address`);
      assert.ok(page.includes("800+"), `${code}: the theme count`);
      assert.ok(page.includes("data-copied="), `${code}: the copied label`);
    }
  });
  test("every page has the App Store code and badge at the right of the name and the badge and code again at the bottom, all leading to /get", () => {
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      const hero = page.slice(page.indexOf('<section class="hero">'), page.indexOf('id="herdr"'));
      const download = page.slice(page.indexOf('<section id="download">'), page.indexOf("</main>"));
      const badge = new RegExp(`<a class="storebadge" href="/get"><img src="/img/appstore/${code}\\.svg" height="\\d+" alt="[^"]+">`);
      // The code and the badge come after the <h1> in the same row, so they sit at the right of the name.
      assert.ok(hero.indexOf('<div class="titlerow">') >= 0 && hero.indexOf("<h1>") < hero.indexOf('<div class="getit">'), `${code}: the name, then the code and badge`);
      assert.match(hero, /<a class="qrlink" href="\/get"><img src="\/img\/qr-get\.svg"[^>]* alt="[^"]+">/, `${code}: the code at the top`);
      assert.match(hero, badge, `${code}: the badge at the top`);
      assert.match(download, badge, `${code}: the badge at the bottom`);
      assert.match(download, /<a class="qr" href="\/get"><img src="\/img\/qr-get\.svg"[^>]* alt="[^"]+"/, `${code}: the code at the bottom`);
      assert.ok(!page.includes("btn soon"), `${code}: no placeholder button is left`);
    }
  });
  // The hero opens the desktop home in the same language; direct downloads stay in the card below.
  // TEST:tests/site.test.mjs[worker: /get/mac]
  test("every home page links to its localized desktop page and keeps the download buttons", () => {
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      const hero = page.slice(page.indexOf('<section class="hero">'), page.indexOf('id="herdr"'));
      const download = page.slice(page.indexOf('<section id="download">'), page.indexOf("</main>"));
      // A fragment would scroll to the download card instead of opening the desktop home.
      assert.ok(hero.includes(`<a class="btn ghost" href="/${code}/desktop/">`), `${code}: the desktop home link at the top`);
      assert.doesNotMatch(hero, /href="#desk"/, `${code}: the desktop button must not scroll down`);
      assert.match(download, /id="desk"/, `${code}: the desktop card`);
      assert.match(download, /<a class="btn" href="\/get\/mac">[^<]+<\/a>/, `${code}: the Apple Silicon button`);
      assert.match(download, /<a class="btn" href="\/get\/mac-intel">[^<]+<\/a>/, `${code}: the Intel button`);
      assert.match(download, /<a class="btn" href="\/get\/windows">[^<]+<\/a>/, `${code}: the Windows button`);
    }
  });
  test("the QR code of the home page is a valid static SVG", () => {
    const svg = readFileSync(join(ROOT, "site", "img", "qr-get.svg"), "utf8");
    const box = svg.match(/viewBox="0 0 (\d+) (\d+)"/);
    // Square, and big enough for the shortest QR version (21 modules) plus a quiet zone of four modules on each side.
    assert.ok(box && box[1] === box[2] && Number(box[1]) >= 29, "a square box with a quiet zone");
    assert.equal((svg.match(/<path /g) ?? []).length, 1, "the dark modules are one path");
    assert.ok(!/<script|<image|<foreignObject|href=|onload/i.test(svg), "nothing active or outside");
    assert.ok(svg.length < 20000, "small enough to inline-load");
  });
  test("the two group cards carry a valid static code of their invite link", () => {
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      const feedback = page.slice(page.indexOf('id="feedback"'), page.indexOf('<section id="download">'));
      assert.match(feedback, /<a class="chanqr" href="https:\/\/discord\.gg\/[A-Za-z0-9]+"><img src="\/img\/qr-discord\.svg"[^>]* alt="[^"]+"/, `${code}: the Discord code`);
      assert.match(feedback, /<a class="chanqr" href="https:\/\/t\.me\/[A-Za-z0-9_]+"><img src="\/img\/qr-telegram\.svg"[^>]* alt="[^"]+"/, `${code}: the Telegram code`);
    }
    for (const name of ["qr-discord.svg", "qr-telegram.svg"]) {
      const svg = readFileSync(join(ROOT, "site", "img", name), "utf8");
      const box = svg.match(/viewBox="0 0 (\d+) (\d+)"/);
      assert.ok(box && box[1] === box[2] && Number(box[1]) >= 29, `${name}: a square box with a quiet zone`);
      assert.equal((svg.match(/<path /g) ?? []).length, 1, `${name}: the dark modules are one path`);
      assert.ok(!/<script|<image|<foreignObject|href=|onload/i.test(svg), `${name}: nothing active or outside`);
    }
  });
  test("the App Store badges are one unchanged static SVG per language", () => {
    const dir = join(ROOT, "site", "img", "appstore");
    assert.deepEqual(readdirSync(dir).sort(), LANGUAGES.map(({ code }) => `${code}.svg`).sort());
    for (const { code } of LANGUAGES) {
      const svg = readFileSync(join(dir, `${code}.svg`), "utf8");
      assert.ok(svg.trimStart().startsWith("<svg") && svg.includes("viewBox"), `${code}: an SVG with a box`);
      assert.ok(!/<script|onload|<foreignObject/i.test(svg), `${code}: nothing active`);
      assert.ok(!svg.replaceAll("http://www.w3.org/2000/svg", "").includes("http"), `${code}: no outside address`);
    }
  });

  // TEST:tests/site.test.mjs[the What's new page]
  test("the pill of every home page shows the newest version and leads to the What's new page of its language", () => {
    const latest = latestWhatsNew(join(ROOT, "site"));
    assert.match(latest, /^\d+\.\d+/);
    const { strings } = loadStrings(STRINGS_FILE);
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      assert.ok(page.includes(`href="/${code}/whatsnew/" title="`), `${code}: the pill leads to its own language's What's new page`);
      assert.match(page, new RegExp(`<a class="pill"[^>]*><span class="ver">v${latest.replaceAll(".", "\\.")}</span>`), `${code}: the pill shows the newest version`);
      // The visible word that tells people a tap opens the release notes, in the language of the page.
      const label = strings[code]["pill.label"];
      assert.ok(label && label.length <= 20, `${code}: a short word for the pill`);
      assert.ok(page.includes(`<span class="hint">${label.replaceAll("'", "&#39;")}</span></a>`) || page.includes(`<span class="hint">${label}</span></a>`), `${code}: the pill says what it opens`);
    }
  });

  // TEST:tests/site.test.mjs[the What's new page]
  test("every language has its own What's new page, complete and linked to the others", () => {
    for (const { code, html, name } of LANGUAGES) {
      const page = readFileSync(join(out, code, "whatsnew", "index.html"), "utf8");
      assert.ok(page.includes(`<html lang="${html}">`), code);
      assert.ok(!page.includes("{{") && !page.includes("<!--"), `${code}: nothing is left of the template`);
      assert.equal((page.match(/rel="alternate" hreflang=/g) ?? []).length, 13, `${code}: 12 languages and x-default`);
      assert.ok(page.includes('hreflang="x-default" href="https://dogr.dev/whatsnew/"'), `${code}: x-default`);
      assert.ok(page.includes(`<link rel="canonical" href="${canonicalOf(code, WHATSNEW_FOLDER)}">`), `${code}: canonical`);
      // The menu links lead to this same page in the other language, not to the home page.
      assert.ok(page.includes(`href="/${code}/whatsnew/" lang="${html}"`), `${code}: its own entry of the menu`);
      assert.ok(page.includes('href="/en/whatsnew/" lang="en"'), `${code}: English is always one click away`);
      assert.ok(page.includes(`data-folder="whatsnew/"`) && page.includes(`data-current="${code}"`), `${code}: page.js knows which page the menu is on`);
      assert.ok(page.includes(`<span>${name}</span>`), `${code}: the button shows the language name`);
      // The way back and the data the script draws the list from.
      assert.ok(page.includes(`<a href="/${code}/">`), `${code}: the way back to the home page of this language`);
      assert.ok(page.includes('data-src="/whatsnew-1.json"') && page.includes(`data-lang="${code}"`), `${code}: the data file and the language`);
      assert.ok(/data-loading="[^"]+" data-error="[^"]+" data-latest="[^"]+" data-older="[^"]+"/.test(page), `${code}: the texts the script draws (states and the button for earlier versions)`);
      assert.ok(page.includes('<script type="module" src="/whatsnew.js">'), `${code}: the script`);
    }
    for (const file of ["whatsnew.js", "whatsnew.mjs"]) assert.ok(readdirSync(out).includes(file), file);
  });

  // TEST:tests/site.test.mjs[the Dogr Desktop page]
  test("every language has its own Dogr Desktop page, complete, with the download buttons and linked to the others", () => {
    for (const { code, html, name } of LANGUAGES) {
      const page = readFileSync(join(out, code, "desktop", "index.html"), "utf8");
      assert.ok(page.includes(`<html lang="${html}">`), code);
      assert.ok(!page.includes("{{") && !page.includes("<!--"), `${code}: nothing is left of the template`);
      assert.equal((page.match(/rel="alternate" hreflang=/g) ?? []).length, 13, `${code}: 12 languages and x-default`);
      assert.ok(page.includes('hreflang="x-default" href="https://dogr.dev/desktop/"'), `${code}: x-default`);
      assert.ok(page.includes(`<link rel="canonical" href="${canonicalOf(code, DESKTOP_FOLDER)}">`), `${code}: canonical`);
      // The language menu leads to this same page in the other language.
      assert.ok(page.includes(`href="/${code}/desktop/" lang="${html}"`), `${code}: its own entry of the menu`);
      assert.ok(page.includes('href="/en/desktop/" lang="en"'), `${code}: English is always one click away`);
      assert.ok(page.includes(`data-folder="desktop/"`) && page.includes(`data-current="${code}"`), `${code}: page.js knows which page the menu is on`);
      assert.ok(page.includes(`<span>${name}</span>`), `${code}: the button shows the language name`);
      assert.ok(page.includes(`<a href="/${code}/">`), `${code}: the way back to the home page of this language`);
      // Both kinds of Mac, Windows and both kinds of Linux can be downloaded at the top and at the bottom, through the addresses the Worker answers.
      assert.equal((page.match(/href="\/get\/mac"/g) ?? []).length, 2, `${code}: Apple Silicon button twice`);
      assert.equal((page.match(/href="\/get\/mac-intel"/g) ?? []).length, 2, `${code}: Intel button twice`);
      assert.equal((page.match(/href="\/get\/windows"/g) ?? []).length, 2, `${code}: Windows button twice`);
      assert.equal((page.match(/href="\/get\/linux"/g) ?? []).length, 2, `${code}: Linux x86_64 button twice`);
      assert.equal((page.match(/href="\/get\/linux-arm64"/g) ?? []).length, 2, `${code}: Linux Arm64 button twice`);
      // The open-source notice and full repository address appear both in the hero and in the download card.
      assert.equal(
        (page.match(/<a href="https:\/\/github\.com\/mithyer\/dogr-desktop">https:\/\/github\.com\/mithyer\/dogr-desktop<\/a>/g) ?? []).length,
        2,
        `${code}: open-source repository address in hero and download card`,
      );
      assert.ok(page.includes('<p class="oss">') && page.includes("Apache-2.0"), `${code}: open-source notice with Apache-2.0`);
      // The four screenshots are real files, each with a description.
      for (const picture of ["desktop-overview.png", "desktop-commander.png", "desktop-dark.png", "desktop-worktree.png"]) {
        assert.ok(page.includes(`src="/img/${picture}"`), `${code}: ${picture}`);
        assert.ok(readdirSync(join(ROOT, "site", "img")).includes(picture), `${picture} exists`);
      }
      assert.ok(!/alt=""/.test(page.replace('<img src="/icon.svg" alt="">', "")), `${code}: every picture has a description`);
    }
  });

  // The home page leads to the desktop page from its top bar and from the download card. TEST:tests/site.test.mjs[the Dogr Desktop page]
  test("the home page links to the Dogr Desktop page of the same language", () => {
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      const nav = page.match(/<nav aria-label="[^"]*">([\s\S]*?)<\/nav>/)[1];
      assert.ok(nav.includes(`<a href="/${code}/desktop/">`), `${code}: the top bar links to the page`);
      assert.ok(page.includes(`<p class="deskhint"><a href="/${code}/desktop/">`), `${code}: the desktop card links to the page`);
    }
  });

  // The Dogr Desktop page shows its newest version in a pill that leads to its own What's new page. TEST:tests/site.test.mjs[the Dogr Desktop What's new page]
  test("every language has its own Dogr Desktop What's new page, complete and linked to the others", () => {
    for (const { code, html, name } of LANGUAGES) {
      const page = readFileSync(join(out, code, "desktop", "whatsnew", "index.html"), "utf8");
      assert.ok(page.includes(`<html lang="${html}">`), code);
      assert.ok(!page.includes("{{") && !page.includes("<!--"), `${code}: nothing is left of the template`);
      assert.equal((page.match(/rel="alternate" hreflang=/g) ?? []).length, 13, `${code}: 12 languages and x-default`);
      assert.ok(page.includes('hreflang="x-default" href="https://dogr.dev/desktop/whatsnew/"'), `${code}: x-default`);
      assert.ok(page.includes(`<link rel="canonical" href="${canonicalOf(code, DESKTOP_WHATSNEW_FOLDER)}">`), `${code}: canonical`);
      assert.ok(page.includes(`href="/${code}/desktop/whatsnew/" lang="${html}"`), `${code}: its own entry of the menu`);
      assert.ok(page.includes('href="/en/desktop/whatsnew/" lang="en"'), `${code}: English is always one click away`);
      assert.ok(page.includes(`data-folder="desktop/whatsnew/"`) && page.includes(`data-current="${code}"`), `${code}: page.js knows which page the menu is on`);
      assert.ok(page.includes(`<span>${name}</span>`), `${code}: the button shows the language name`);
      // The way back leads to the Dogr Desktop page, and the script reads the desktop data file, not the app's.
      assert.ok(page.includes(`<a href="/${code}/desktop/">`), `${code}: the way back to the Dogr Desktop page of this language`);
      assert.ok(page.includes('data-src="/desktop-whatsnew-1.json"') && !page.includes('data-src="/whatsnew-1.json"') && page.includes(`data-lang="${code}"`), `${code}: the data file and the language`);
      assert.ok(/data-loading="[^"]+" data-error="[^"]+" data-latest="[^"]+" data-older="[^"]+"/.test(page), `${code}: the texts the script draws`);
      assert.ok(page.includes('<script type="module" src="/whatsnew.js">'), `${code}: the script`);
    }
  });

  test("the Dogr Desktop page shows its newest version in a pill that leads to its What's new page", () => {
    const newest = latestWhatsNew(join(ROOT, "site"), DESKTOP_WHATSNEW_FILE);
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "desktop", "index.html"), "utf8");
      assert.ok(new RegExp(`<a class="pill" href="/${code}/desktop/whatsnew/"[^>]*><span class="ver">v${newest.replace(/\./g, "\\.")}</span>`).test(page), `${code}: the pill`);
    }
    // The home page keeps showing the version of the app on the App Store, not the desktop one.
    const home = readFileSync(join(out, "en", "index.html"), "utf8");
    assert.ok(home.includes(`<span class="ver">v${latestWhatsNew(join(ROOT, "site"))}</span>`));
  });

  test("the Dogr Desktop notes are copied unchanged to /, are good, and say something in all twelve languages", () => {
    const source = readFileSync(join(ROOT, "site", DESKTOP_WHATSNEW_FILE), "utf8");
    assert.equal(readFileSync(join(out, DESKTOP_WHATSNEW_FILE), "utf8"), source);
    assert.deepEqual(checkDesktopWhatsNew(join(ROOT, "site")), []);
    const data = JSON.parse(source);
    assert.ok(data.versions.length >= 2);
    for (const entry of data.versions) {
      assert.deepEqual(Object.keys(entry.notes).sort(), LANGUAGES.map((language) => language.code).sort(), `${entry.version}: a text in every language`);
      // Every text is a summary line, a blank line and bullet lines, which is what the page draws.
      for (const [code, note] of Object.entries(entry.notes)) assert.match(note, /^[^\n•]+\n\n•[^\n]+(\n•[^\n]+)*$/, `${entry.version} ${code}`);
    }
  });

  test("the check of the Dogr Desktop notes wants the file and names it in the messages", () => {
    const site = mkdtempSync(join(tmpdir(), "dogr-desktop-notes-"));
    try {
      assert.match(checkDesktopWhatsNew(site)[0], /desktop-whatsnew-1\.json: missing/);
      writeFileSync(join(site, DESKTOP_WHATSNEW_FILE), '{"schema":1,"versions":[{"version":"0.2","notes":{"de":"Neun"}}]}');
      assert.match(checkDesktopWhatsNew(site)[0], /desktop-whatsnew-1\.json: versions\[0\]: "notes" needs an English text/);
    } finally {
      rmSync(site, { recursive: true, force: true });
    }
  });

  test("the data file is copied unchanged to / and the home page names the same newest version", () => {
    const source = readFileSync(join(ROOT, "site", "whatsnew-1.json"), "utf8");
    assert.equal(readFileSync(join(out, "whatsnew-1.json"), "utf8"), source);
    assert.equal(latestWhatsNew(join(ROOT, "site")), JSON.parse(source).versions[0].version);
  });

  test("the sitemap lists every language and the robots file names it", () => {
    const text = sitemap();
    // The home page, the "What's new" page, the Dogr Desktop page and its "What's new" page of every language, then the plain pages.
    assert.equal((text.match(/<loc>/g) ?? []).length, 12 + 12 + 12 + 12 + PLAIN_PAGES.length);
    assert.ok(text.includes("<loc>https://dogr.dev/desktop/whatsnew/</loc>") && text.includes("<loc>https://dogr.dev/de/desktop/whatsnew/</loc>"));
    assert.ok(!text.includes("<loc>https://dogr.dev/en/desktop/whatsnew/</loc>"), "English is listed once, at the address without a language");
    assert.ok(text.includes("<loc>https://dogr.dev/desktop/</loc>") && text.includes("<loc>https://dogr.dev/de/desktop/</loc>"));
    assert.ok(!text.includes("<loc>https://dogr.dev/en/desktop/</loc>"), "English is listed once, at the address without a language");
    assert.ok(text.includes("<loc>https://dogr.dev/whatsnew/</loc>") && text.includes("<loc>https://dogr.dev/de/whatsnew/</loc>"));
    assert.ok(!text.includes("<loc>https://dogr.dev/en/whatsnew/</loc>"), "English is listed once, at the address without a language");
    assert.ok(text.includes("<loc>https://dogr.dev/privacy/</loc>") && text.includes("<loc>https://dogr.dev/support/</loc>"));
    assert.ok(text.includes("<loc>https://dogr.dev/</loc>"));
    assert.ok(text.includes("<loc>https://dogr.dev/zh-tw/</loc>"));
    assert.ok(!text.includes("<loc>https://dogr.dev/en/</loc>"), "English is listed once, at the root");
    assert.equal(readFileSync(join(out, "sitemap.xml"), "utf8"), text);
    assert.ok(readFileSync(join(out, "robots.txt"), "utf8").includes("Sitemap: https://dogr.dev/sitemap.xml"));
  });

  // The App Store listing points at these two addresses, so they must exist, say who they are, and link to each other.
  test("the privacy and support pages are written, finished and linked", () => {
    assert.deepEqual(PLAIN_PAGES, ["privacy", "support"]);
    for (const name of PLAIN_PAGES) {
      const page = readFileSync(join(out, name, "index.html"), "utf8");
      assert.ok(page.includes(`<link rel="canonical" href="https://dogr.dev/${name}/">`), `${name}: canonical`);
      assert.ok(!page.includes("{{") && !/TODO|lorem/i.test(page), `${name}: nothing unfinished`);
      assert.ok(page.includes('href="mailto:fb@dogr.dev"'), `${name}: the contact`);
      assert.ok(page.includes('<link rel="stylesheet" href="/style.css">'), `${name}: the style`);
    }
    assert.ok(readFileSync(join(out, "privacy", "index.html"), "utf8").includes('href="/support/"'));
    assert.ok(readFileSync(join(out, "privacy", "index.html"), "utf8").includes("Dogr Desktop"));
    assert.ok(readFileSync(join(out, "support", "index.html"), "utf8").includes('href="/privacy/"'));
    for (const { code } of LANGUAGES) {
      const page = readFileSync(join(out, code, "index.html"), "utf8");
      assert.ok(page.includes('href="/privacy/"') && page.includes('href="/support/"'), `${code}: the footer links`);
    }
  });

  // X, Slack and others draw the picture beside a link from og:image; without it (or without twitter:card) the card has no picture.
  // TEST target of build-site.mjs `shareImage`.
  test("a shared link has a picture: every page of the four kinds names the same square PNG", () => {
    const image = `https://dogr.dev/img/share-icon.png`;
    // The home page's folder is "" (join skips it); the others end with a slash.
    const folders = ["", WHATSNEW_FOLDER, DESKTOP_FOLDER, DESKTOP_WHATSNEW_FOLDER];
    for (const { code } of LANGUAGES) {
      for (const folder of folders) {
        const page = readFileSync(join(out, code, folder, "index.html"), "utf8");
        const where = `${code}/${folder}`;
        assert.ok(page.includes(`<meta property="og:image" content="${image}">`), `${where}: og:image`);
        assert.ok(page.includes('<meta name="twitter:card" content="summary">'), `${where}: twitter:card`);
        assert.ok(page.includes('<meta property="og:image:alt" content="Dogr">'), `${where}: the picture's description`);
      }
    }
    // The file itself: a PNG (X cannot read an SVG), square, at least 144 px (X's smallest) and under 5 MB.
    const file = readFileSync(join(out, "img", "share-icon.png"));
    assert.equal(file.subarray(1, 4).toString(), "PNG");
    const width = file.readUInt32BE(16);
    const height = file.readUInt32BE(20);
    assert.equal(width, height, "the picture is square");
    assert.ok(width >= 144 && file.length < 5 * 1024 * 1024, `size ${width}px, ${file.length} bytes`);
    // The size the pages declare is the file's real size.
    const home = readFileSync(join(out, "en", "index.html"), "utf8");
    assert.ok(home.includes(`og:image:width" content="${width}"`) && home.includes(`og:image:height" content="${height}"`));
  });

  test("a page cannot be rendered when the template asks for something that does not exist", () => {
    const { strings } = loadStrings(STRINGS_FILE);
    assert.throws(() => renderPage("{{missing.key}}", strings.en, "en"), /missing "missing.key"/);
    assert.throws(() => renderPage("{{$nope}}", strings.en, "en"), /computed value "nope"/);
  });
});

describe("worker: the home page", () => {
  /** A stand-in for the file store: serves the English page and records what was asked. */
  function files({ failFirst = false } = {}) {
    const asked = [];
    let failed = false;
    return {
      asked,
      ASSETS: {
        async fetch(request) {
          asked.push(new URL(request.url).pathname);
          if (failFirst && !failed) {
            failed = true;
            throw new Error("store down");
          }
          return new Response("<html>ENGLISH</html>", { headers: { "content-type": "text/html; charset=utf-8", etag: '"abc"' } });
        },
      },
    };
  }

  /** Builds a request for the home page with the given headers. */
  function homeRequest(headers = {}, { method = "GET", path = "/" } = {}) {
    return new Request(`https://dogr.dev${path}`, { method, headers });
  }

  test("no language information gives the English page itself, not a redirect", async () => {
    const env = files();
    const answer = await worker.fetch(homeRequest(), env);
    assert.equal(answer.status, 200);
    assert.equal(await answer.text(), "<html>ENGLISH</html>");
    assert.deepEqual(env.asked, ["/en/"]);
    assert.equal(answer.headers.get("vary"), "Accept-Language, Cookie");
    assert.match(answer.headers.get("cache-control"), /private/);
    assert.equal(answer.headers.get("etag"), '"abc"', "the headers of the page are kept");
  });

  test("a browser language of ours is a temporary redirect to its page", async () => {
    const answer = await worker.fetch(homeRequest({ "accept-language": "de-CH,fr;q=0.8" }), files());
    assert.equal(answer.status, 302);
    assert.equal(answer.headers.get("location"), "/de/");
    assert.equal(answer.headers.get("vary"), "Accept-Language, Cookie");
    assert.match(answer.headers.get("cache-control"), /no-store/);
  });

  test("the query string survives the redirect", async () => {
    const answer = await worker.fetch(homeRequest({ "accept-language": "ja" }, { path: "/?utm=a&b=2" }), files());
    assert.equal(answer.headers.get("location"), "/ja/?utm=a&b=2");
  });

  test("Traditional Chinese browsers land on the Traditional page", async () => {
    const answer = await worker.fetch(homeRequest({ "accept-language": "zh-HK,zh;q=0.9,en;q=0.5" }), files());
    assert.equal(answer.headers.get("location"), "/zh-tw/");
  });

  test("English first in the browser keeps the English page", async () => {
    const answer = await worker.fetch(homeRequest({ "accept-language": "en-US,en;q=0.9,ja;q=0.8" }), files());
    assert.equal(answer.status, 200);
  });

  test("a language we do not have falls back to English", async () => {
    const answer = await worker.fetch(homeRequest({ "accept-language": "nl,sv;q=0.7" }), files());
    assert.equal(answer.status, 200);
  });

  test("the cookie beats the browser, in both directions", async () => {
    const toEnglish = await worker.fetch(homeRequest({ "accept-language": "de", cookie: "lang=en" }), files());
    assert.equal(toEnglish.status, 200, "a German browser that picked English stays on English");
    const toJapanese = await worker.fetch(homeRequest({ "accept-language": "en", cookie: "x=1; lang=ja" }), files());
    assert.equal(toJapanese.status, 302);
    assert.equal(toJapanese.headers.get("location"), "/ja/");
  });

  test("a cookie that is not a language is ignored", async () => {
    const answer = await worker.fetch(homeRequest({ "accept-language": "fr", cookie: "lang=../../x" }), files());
    assert.equal(answer.headers.get("location"), "/fr/");
  });

  test("HEAD is answered like GET, other methods are refused", async () => {
    const head = await worker.fetch(homeRequest({}, { method: "HEAD" }), files());
    assert.equal(head.status, 200);
    const post = await worker.fetch(homeRequest({}, { method: "POST" }), files());
    assert.equal(post.status, 405);
  });

  test("a failing file store is tried once more before giving up", async () => {
    const env = files({ failFirst: true });
    const answer = await worker.fetch(homeRequest(), env);
    assert.equal(answer.status, 200);
    assert.equal(env.asked.length, 2);
  });

  // The "What's new" page is chosen like the home page, in its own folder of every language. TEST:tests/site.test.mjs[the What's new page]
  test("/whatsnew gives the English page itself, with or without the closing slash", async () => {
    for (const path of ["/whatsnew", "/whatsnew/"]) {
      const env = files();
      const answer = await worker.fetch(homeRequest({}, { path }), env);
      assert.equal(answer.status, 200, path);
      assert.deepEqual(env.asked, ["/en/whatsnew/"], path);
      assert.equal(answer.headers.get("vary"), "Accept-Language, Cookie");
    }
  });

  test("/whatsnew sends other languages to their own What's new page, and keeps the query string", async () => {
    const german = await worker.fetch(homeRequest({ "accept-language": "de" }, { path: "/whatsnew" }), files());
    assert.equal(german.status, 302);
    assert.equal(german.headers.get("location"), "/de/whatsnew/");
    const chinese = await worker.fetch(homeRequest({ "accept-language": "zh-TW" }, { path: "/whatsnew/?from=pill" }), files());
    assert.equal(chinese.headers.get("location"), "/zh-tw/whatsnew/?from=pill");
    const cookie = await worker.fetch(homeRequest({ "accept-language": "en", cookie: "lang=ja" }, { path: "/whatsnew" }), files());
    assert.equal(cookie.headers.get("location"), "/ja/whatsnew/");
  });

  test("/whatsnew: a file store that fails on the retry too is an error, never a wrong page", async () => {
    const env = {
      ASSETS: {
        async fetch() {
          throw new Error("store down");
        },
      },
    };
    await assert.rejects(() => worker.fetch(homeRequest({}, { path: "/whatsnew" }), env), /store down/);
  });

  test("only GET and HEAD are answered on /whatsnew", async () => {
    assert.equal((await worker.fetch(homeRequest({}, { method: "POST", path: "/whatsnew" }), files())).status, 405);
    assert.equal((await worker.fetch(homeRequest({}, { method: "HEAD", path: "/whatsnew" }), files())).status, 200);
  });

  // The "What's new" page of Dogr Desktop is chosen the same way, one folder deeper. TEST:tests/site.test.mjs[the Dogr Desktop What's new page]
  test("/desktop/whatsnew gives the English page itself, and sends other languages to their own", async () => {
    for (const path of ["/desktop/whatsnew", "/desktop/whatsnew/"]) {
      const env = files();
      const answer = await worker.fetch(homeRequest({}, { path }), env);
      assert.equal(answer.status, 200, path);
      assert.deepEqual(env.asked, ["/en/desktop/whatsnew/"], path);
    }
    const german = await worker.fetch(homeRequest({ "accept-language": "de" }, { path: "/desktop/whatsnew?from=pill" }), files());
    assert.equal(german.status, 302);
    assert.equal(german.headers.get("location"), "/de/desktop/whatsnew/?from=pill");
  });

  // The Dogr Desktop page is chosen the same way, in its own folder of every language. TEST:tests/site.test.mjs[the Dogr Desktop page]
  test("/desktop gives the English page itself, with or without the closing slash", async () => {
    for (const path of ["/desktop", "/desktop/"]) {
      const env = files();
      const answer = await worker.fetch(homeRequest({}, { path }), env);
      assert.equal(answer.status, 200, path);
      assert.deepEqual(env.asked, ["/en/desktop/"], path);
      assert.equal(answer.headers.get("vary"), "Accept-Language, Cookie");
    }
  });

  test("/desktop sends other languages to their own page, and keeps the query string", async () => {
    const german = await worker.fetch(homeRequest({ "accept-language": "de" }, { path: "/desktop" }), files());
    assert.equal(german.status, 302);
    assert.equal(german.headers.get("location"), "/de/desktop/");
    const chinese = await worker.fetch(homeRequest({ "accept-language": "zh-TW" }, { path: "/desktop/?from=top" }), files());
    assert.equal(chinese.headers.get("location"), "/zh-tw/desktop/?from=top");
  });

  test("/desktop is answered by the Worker, and only for GET and HEAD", async () => {
    const routes = readFileSync(join(ROOT, "wrangler.jsonc"), "utf8").match(/"run_worker_first": \[([^\]]*)\]/)[1];
    assert.match(routes, /"\/desktop"/);
    assert.match(routes, /"\/desktop\/"/);
    assert.equal((await worker.fetch(homeRequest({}, { method: "POST", path: "/desktop" }), files())).status, 405);
    assert.equal((await worker.fetch(homeRequest({}, { method: "HEAD", path: "/desktop" }), files())).status, 200);
  });

  test("the data file and old /ios/whatsnew paths are not the Worker's business", async () => {
    assert.equal((await worker.fetch(homeRequest({}, { path: "/whatsnew-1.json" }), files())).status, 404);
    assert.equal((await worker.fetch(homeRequest({}, { path: "/ios/whatsnew" }), files())).status, 404);
    assert.equal((await worker.fetch(homeRequest({}, { path: "/ios/whatsnew/" }), files())).status, 404);
    const routes = readFileSync(join(ROOT, "wrangler.jsonc"), "utf8").match(/"run_worker_first": \[([^\]]*)\]/)[1];
    assert.match(routes, /"\/whatsnew"/);
    assert.match(routes, /"\/whatsnew\/"/);
    assert.ok(!/ios\/whatsnew/.test(routes), "old /ios/whatsnew path is removed");
    assert.ok(!/whatsnew-1/.test(routes), "the data file is a plain file");
  });

  test("any other address is a 404", async () => {
    const answer = await worker.fetch(homeRequest({}, { path: "/nope" }), files());
    assert.equal(answer.status, 404);
  });
});

describe("worker: /get", () => {
  test("the target is the app's page in the App Store", () => {
    assert.match(APP_STORE_URL, /^https:\/\/apps\.apple\.com\/app\/id\d+$/);
  });
  test("GET is a temporary redirect that is never kept, and the query string does not change the target", async () => {
    for (const path of ["/get", "/get?utm=x"]) {
      const answer = await worker.fetch(new Request(`https://dogr.dev${path}`), {});
      assert.equal(answer.status, 302);
      assert.equal(answer.headers.get("location"), APP_STORE_URL);
      assert.match(answer.headers.get("cache-control"), /no-store/);
    }
  });
  test("HEAD is answered the same way and other methods are refused", async () => {
    const head = await worker.fetch(new Request("https://dogr.dev/get", { method: "HEAD" }), {});
    assert.equal(head.status, 302);
    assert.equal(head.headers.get("location"), APP_STORE_URL);
    const post = await worker.fetch(new Request("https://dogr.dev/get", { method: "POST" }), {});
    assert.equal(post.status, 405);
    assert.equal(post.headers.get("location"), null);
  });
  test("wrangler.jsonc sends /get to the Worker first", () => {
    assert.match(readFileSync(join(ROOT, "wrangler.jsonc"), "utf8"), /"run_worker_first": \[[^\]]*"\/get"/);
  });
});
// The download buttons lead to the newest package, found through the small file of the release script (an update file for a Mac,
// a download file for Windows and Linux). TEST:tests/site.test.mjs[worker: /get/mac]
describe("worker: /get/mac", () => {
  const realFetch = globalThis.fetch;
  after(() => {
    globalThis.fetch = realFetch;
  });

  /** An update file as the release script writes it (the fields the Worker does not read are left out). */
  const feed = (target, over = {}) =>
    JSON.stringify({
      schema: 1,
      target,
      version: "0.2.0",
      tag: `v0.2.0-${target}`,
      dmg: { name: `Dogr-0.2.0-0123456789ab-${target}.dmg`, size: 1, sha256: "0".repeat(64) },
      ...over,
    });
  const arm = "https://github.com/mithyer/dogr-desktop/releases/download/v0.2.0-macos-arm64/Dogr-0.2.0-0123456789ab-macos-arm64.dmg";

  /** Replaces the network with one answer and records the addresses that were asked. */
  function upstream(make) {
    const asked = [];
    globalThis.fetch = async (url) => {
      asked.push(String(url));
      return make();
    };
    return asked;
  }
  const desktopRequest = (path = "/get/mac", method = "GET") => new Request(`https://dogr.dev${path}`, { method });

  test("the five addresses are for Apple Silicon, Intel, Windows and the two kinds of Linux PC", () => {
    assert.deepEqual(DESKTOP_DOWNLOADS, {
      "/get/mac": "macos-arm64",
      "/get/mac-intel": "macos-x86_64",
      "/get/windows": "windows-x86_64",
      "/get/linux": "linux-x86_64",
      "/get/linux-arm64": "linux-arm64",
    });
    assert.equal(desktopFileUrl("macos-arm64"), "https://raw.githubusercontent.com/mithyer/dogr-desktop/release-feeds/update/macos-arm64.json");
    // Every small file lives on the orphan branch of the open source repository. Windows and Linux have no update file: the release
    // script writes a download file for the site in its own folder.
    assert.equal(desktopFileUrl("windows-x86_64"), "https://raw.githubusercontent.com/mithyer/dogr-desktop/release-feeds/download/windows-x86_64.json");
    assert.equal(desktopFileUrl("linux-x86_64"), "https://raw.githubusercontent.com/mithyer/dogr-desktop/release-feeds/download/linux-x86_64.json");
    assert.equal(desktopFileUrl("linux-arm64"), "https://raw.githubusercontent.com/mithyer/dogr-desktop/release-feeds/download/linux-arm64.json");
    assert.throws(() => desktopFileUrl("constructor"));
    // Every kind falls back to the one releases page that holds all the packages.
    assert.equal(desktopReleasesUrl("macos-arm64"), DESKTOP_RELEASES_URL);
    assert.equal(desktopReleasesUrl("windows-x86_64"), DESKTOP_RELEASES_URL);
    assert.equal(desktopReleasesUrl("linux-x86_64"), "https://github.com/mithyer/dogr-desktop/releases");
    assert.equal(desktopReleasesUrl("linux-arm64"), DESKTOP_RELEASES_URL);
    assert.throws(() => desktopReleasesUrl("constructor"));
  });

  test("Linux is sent to the archive its download file names, and to the releases page when the file cannot be used", async () => {
    const archive = (arch) => `Dogr-0.3.0-0123456789ab-linux-${arch}.tar.gz`;
    const linuxFeed = (arch) =>
      JSON.stringify({ schema: 1, target: `linux-${arch}`, version: "0.3.0", tag: "v0.3.0", tar_gz: { name: archive(arch), size: 1, sha256: "0".repeat(64) } });
    for (const [path, arch] of [["/get/linux", "x86_64"], ["/get/linux-arm64", "arm64"]]) {
      const asked = upstream(() => new Response(linuxFeed(arch)));
      const answer = await worker.fetch(desktopRequest(path), {});
      assert.equal(answer.status, 302);
      assert.equal(answer.headers.get("location"), `https://github.com/mithyer/dogr-desktop/releases/download/v0.3.0/${archive(arch)}`);
      assert.match(answer.headers.get("cache-control"), /no-store/);
      assert.deepEqual(asked, [desktopFileUrl(`linux-${arch}`)]);
    }
    // When the small file does not exist, is damaged or cannot be read, the visitor lands on the releases page of the open source
    // repository, however GitHub fails to answer.
    upstream(() => new Response("not found", { status: 404 }));
    assert.equal((await worker.fetch(desktopRequest("/get/linux"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    upstream(() => new Response("{ not json"));
    assert.equal((await worker.fetch(desktopRequest("/get/linux-arm64"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    globalThis.fetch = async () => {
      throw new Error("offline");
    };
    assert.equal((await worker.fetch(desktopRequest("/get/linux"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    // A file of the other kind of Linux PC, of a Mac or of Windows is never used for it.
    upstream(() => new Response(linuxFeed("x86_64")));
    assert.equal((await worker.fetch(desktopRequest("/get/linux-arm64"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    upstream(() => new Response(feed("macos-arm64")));
    assert.equal((await worker.fetch(desktopRequest("/get/linux"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    // Linux answers only to GET and HEAD like the others.
    assert.equal((await worker.fetch(desktopRequest("/get/linux", "POST"), {})).status, 405);
  });

  test("Windows prefers the installer when published and falls back to the ZIP for older feeds", async () => {
    const zip = "Dogr-0.2.1-0123456789ab-windows-x86_64.zip";
    const askedLegacy = upstream(
      () => new Response(JSON.stringify({ schema: 1, target: "windows-x86_64", tag: "v0.2.1-windows-x86_64", zip: { name: zip } })),
    );
    const legacy = await worker.fetch(desktopRequest("/get/windows"), {});
    assert.equal(legacy.status, 302);
    assert.equal(legacy.headers.get("location"), `https://github.com/mithyer/dogr-desktop/releases/download/v0.2.1-windows-x86_64/${zip}`);
    assert.match(legacy.headers.get("cache-control"), /no-store/);
    assert.deepEqual(askedLegacy, [desktopFileUrl("windows-x86_64")]);

    const installer = "Dogr-0.3.5-0123456789ab-windows-x86_64-setup.exe";
    const zipNext = "Dogr-0.3.5-0123456789ab-windows-x86_64.zip";
    upstream(
      () => new Response(JSON.stringify({ schema: 1, target: "windows-x86_64", tag: "v0.3.5", installer: { name: installer }, zip: { name: zipNext } })),
    );
    const answer = await worker.fetch(desktopRequest("/get/windows"), {});
    assert.equal(answer.status, 302);
    assert.equal(answer.headers.get("location"), `https://github.com/mithyer/dogr-desktop/releases/download/v0.3.5/${installer}`);
    assert.match(answer.headers.get("cache-control"), /no-store/);

    // A malformed installer entry is refused rather than silently downgraded to the ZIP; a Mac file does not serve Windows.
    upstream(
      () => new Response(JSON.stringify({ schema: 1, target: "windows-x86_64", tag: "v0.3.5", installer: { name: "bad.exe" }, zip: { name: zipNext } })),
    );
    assert.equal((await worker.fetch(desktopRequest("/get/windows"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    upstream(() => new Response(feed("macos-arm64")));
    assert.equal((await worker.fetch(desktopRequest("/get/windows"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
  });

  test("GET is a temporary redirect to the disk image of the kind of Mac, never kept", async () => {
    const asked = upstream(() => new Response(feed("macos-arm64")));
    const answer = await worker.fetch(desktopRequest(), {});
    assert.equal(answer.status, 302);
    assert.equal(answer.headers.get("location"), arm);
    assert.match(answer.headers.get("cache-control"), /no-store/);
    assert.deepEqual(asked, [desktopFileUrl("macos-arm64")]);

    const intel = upstream(() => new Response(feed("macos-x86_64")));
    const other = await worker.fetch(desktopRequest("/get/mac-intel?utm=x"), {});
    assert.equal(
      other.headers.get("location"),
      "https://github.com/mithyer/dogr-desktop/releases/download/v0.2.0-macos-x86_64/Dogr-0.2.0-0123456789ab-macos-x86_64.dmg",
    );
    assert.deepEqual(intel, [desktopFileUrl("macos-x86_64")]);
  });

  test("a missing, unreadable or unreachable file sends people to the releases page", async () => {
    upstream(() => new Response("not found", { status: 404 }));
    assert.equal((await worker.fetch(desktopRequest(), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    upstream(() => new Response("{ not json"));
    assert.equal((await worker.fetch(desktopRequest(), {})).headers.get("location"), DESKTOP_RELEASES_URL);
    globalThis.fetch = async () => {
      throw new Error("offline");
    };
    const answer = await worker.fetch(desktopRequest(), {});
    assert.equal(answer.status, 302);
    assert.equal(answer.headers.get("location"), DESKTOP_RELEASES_URL);
    assert.match(answer.headers.get("cache-control"), /no-store/);
  });

  test("HEAD is answered the same way and other methods are refused", async () => {
    upstream(() => new Response(feed("macos-arm64")));
    const head = await worker.fetch(desktopRequest("/get/mac", "HEAD"), {});
    assert.equal(head.status, 302);
    assert.equal(head.headers.get("location"), arm);
    const post = await worker.fetch(desktopRequest("/get/mac", "POST"), {});
    assert.equal(post.status, 405);
    assert.equal(post.headers.get("location"), null);
  });

  test("Intel is not sent the Apple Silicon file, and the other way round", async () => {
    upstream(() => new Response(feed("macos-arm64")));
    assert.equal((await worker.fetch(desktopRequest("/get/mac-intel"), {})).headers.get("location"), DESKTOP_RELEASES_URL);
  });

  test("addresses that are not desktop downloads are not answered by it", async () => {
    upstream(() => new Response(feed("macos-arm64")));
    for (const path of ["/get/mac/", "/get/macos", "/get/windows/", "/get/win", "/get/linux/", "/get/linux-x86_64", "/get/constructor", "/get/__proto__"]) {
      assert.equal((await worker.fetch(desktopRequest(path), {})).status, 404, path);
    }
  });

  test("wrangler.jsonc sends the five addresses to the Worker first", () => {
    const text = readFileSync(join(ROOT, "wrangler.jsonc"), "utf8");
    assert.match(text, /"run_worker_first": \[[^\]]*"\/get\/mac"/);
    assert.match(text, /"run_worker_first": \[[^\]]*"\/get\/mac-intel"/);
    assert.match(text, /"run_worker_first": \[[^\]]*"\/get\/windows"/);
    assert.match(text, /"run_worker_first": \[[^\]]*"\/get\/linux"/);
    assert.match(text, /"run_worker_first": \[[^\]]*"\/get\/linux-arm64"/);
  });
});

describe("desktop-download: reading a small file", () => {
  const good = (over = {}, dmg = {}) =>
    JSON.stringify({
      schema: 1,
      target: "macos-arm64",
      tag: "v0.2.0-macos-arm64",
      dmg: { name: "Dogr-0.2.0-0123456789ab-macos-arm64.dmg", ...dmg },
      ...over,
    });
  const read = (text) => desktopPackageUrl(text, "macos-arm64");

  test("a good file gives an address inside the fixed repository", () => {
    assert.equal(
      read(good()),
      "https://github.com/mithyer/dogr-desktop/releases/download/v0.2.0-macos-arm64/Dogr-0.2.0-0123456789ab-macos-arm64.dmg",
    );
  });

  test("an address written in the file is never used", () => {
    const answer = read(good({ url: "https://evil.example/x.dmg", release_url: "https://evil.example/" }));
    assert.match(answer, /^https:\/\/github\.com\/mithyer\/dogr-desktop\/releases\/download\//);
  });

  test("a tag or a name that could change the path is refused", () => {
    for (const tag of ["../x", "v1/../../x", "v1/x", "", " v1", "v1?x", "-v1", 7, null, "v".repeat(129)]) {
      assert.equal(read(good({ tag })), null, JSON.stringify(tag));
    }
    for (const name of [
      "../Dogr-1-macos-arm64.dmg",
      "Dogr-1/../x-macos-arm64.dmg",
      "Dogr-1..2-macos-arm64.dmg",
      "Dogr-1-macos-arm64.zip",
      "Dogr-1-macos-x86_64.dmg",
      "Other-1-macos-arm64.dmg",
      "Dogr-1-macos-arm64.dmg?x=1",
      "",
      7,
      null,
    ]) {
      assert.equal(read(good({}, { name })), null, JSON.stringify(name));
    }
  });

  test("a Windows file prefers a setup installer, falls back to a ZIP when absent, and validates both strictly", () => {
    const windows = (over = {}, zip = {}) =>
      JSON.stringify({
        schema: 1,
        target: "windows-x86_64",
        tag: "v0.2.1-windows-x86_64",
        zip: { name: "Dogr-0.2.1-0123456789ab-windows-x86_64.zip", ...zip },
        ...over,
      });
    const readWindows = (text) => desktopPackageUrl(text, "windows-x86_64");
    assert.equal(
      readWindows(windows()),
      "https://github.com/mithyer/dogr-desktop/releases/download/v0.2.1-windows-x86_64/Dogr-0.2.1-0123456789ab-windows-x86_64.zip",
    );
    assert.equal(
      readWindows(
        windows({
          tag: "v0.3.5",
          installer: { name: "Dogr-0.3.5-0123456789ab-windows-x86_64-setup.exe" },
          zip: { name: "Dogr-0.3.5-0123456789ab-windows-x86_64.zip" },
        }),
      ),
      "https://github.com/mithyer/dogr-desktop/releases/download/v0.3.5/Dogr-0.3.5-0123456789ab-windows-x86_64-setup.exe",
    );
    for (const name of [
      "Dogr-1-windows-x86_64-setup.zip",
      "Dogr-1-windows-x86_64.exe",
      "Dogr-1-macos-arm64-setup.exe",
      "../Dogr-1-windows-x86_64-setup.exe",
      "Dogr-1..2-windows-x86_64-setup.exe",
      "Other-1-windows-x86_64-setup.exe",
      "Dogr-1-windows-x86_64-setup.exe?x=1",
      "",
      7,
      null,
    ]) {
      assert.equal(readWindows(windows({ installer: { name } })), null, JSON.stringify(name));
    }
    for (const badInstaller of ["x", null, {}, 7]) {
      assert.equal(readWindows(windows({ installer: badInstaller })), null, JSON.stringify(badInstaller));
    }
    for (const name of ["Dogr-1-windows-x86_64.dmg", "Dogr-1-macos-arm64.zip", "../Dogr-1-windows-x86_64.zip", "Dogr-1..2-windows-x86_64.zip", "Other-1-windows-x86_64.zip", "Dogr-1-windows-x86_64.zip?x=1", "", 7, null]) {
      assert.equal(readWindows(windows({}, { name })), null, JSON.stringify(name));
    }
    for (const text of [windows({ tag: "../x" }), windows({ schema: 2 }), windows({ target: "macos-arm64" }), windows({ zip: undefined }), good()]) {
      assert.equal(readWindows(text), null, text);
    }
    // A Mac file is not read as a Windows one, and an unknown kind is refused outright.
    assert.equal(read(windows()), null);
    assert.equal(desktopPackageUrl(good(), "constructor"), null);
  });

  test("a Linux file names a .tar.gz archive in the open source repository, and the same rules apply", () => {
    const linux = (over = {}, tarGz = {}, target = "linux-x86_64") =>
      JSON.stringify({
        schema: 1,
        target,
        tag: "v0.3.0",
        tar_gz: { name: `Dogr-0.3.0-0123456789ab-${target}.tar.gz`, ...tarGz },
        ...over,
      });
    const readLinux = (text, target = "linux-x86_64") => desktopPackageUrl(text, target);
    assert.equal(readLinux(linux()), "https://github.com/mithyer/dogr-desktop/releases/download/v0.3.0/Dogr-0.3.0-0123456789ab-linux-x86_64.tar.gz");
    assert.equal(
      readLinux(linux({}, {}, "linux-arm64"), "linux-arm64"),
      "https://github.com/mithyer/dogr-desktop/releases/download/v0.3.0/Dogr-0.3.0-0123456789ab-linux-arm64.tar.gz",
    );
    for (const name of [
      "Dogr-1-linux-x86_64.zip",
      "Dogr-1-linux-x86_64.tar",
      "Dogr-1-linux-x86_64.tarXgz",
      "Dogr-1-linux-x86_64.gz",
      "Dogr-1-linux-arm64.tar.gz",
      "../Dogr-1-linux-x86_64.tar.gz",
      "Dogr-1..2-linux-x86_64.tar.gz",
      "Other-1-linux-x86_64.tar.gz",
      "Dogr-1-linux-x86_64.tar.gz?x=1",
      "",
      7,
      null,
    ]) {
      assert.equal(readLinux(linux({}, { name })), null, JSON.stringify(name));
    }
    for (const text of [linux({ tag: "../x" }), linux({ schema: 2 }), linux({ target: "linux-arm64" }), linux({ tar_gz: undefined }), good()]) {
      assert.equal(readLinux(text), null, text);
    }
    // A file of one kind of Linux PC, a Mac or Windows is not read as another.
    assert.equal(readLinux(linux(), "linux-arm64"), null);
    assert.equal(read(linux()), null);
  });

  test("a file of another format, another kind of Mac or no disk image is refused", () => {
    for (const text of [
      good({ schema: 2 }),
      good({ schema: undefined }),
      good({ target: "macos-x86_64" }),
      good({ dmg: undefined }),
      good({ dmg: "x" }),
      "null",
      "[]",
      "7",
      "",
      "{",
    ]) {
      assert.equal(read(text), null, text);
    }
  });
});

describe("worker: /_geo", () => {
  /** A request that carries the country Cloudflare would have put on it. */
  function geoRequest(country) {
    const request = new Request("https://dogr.dev/_geo");
    if (country !== undefined) Object.defineProperty(request, "cf", { value: { country } });
    return request;
  }

  test("answers with the language of the country, never the country", async () => {
    const answer = await worker.fetch(geoRequest("JP"), {});
    assert.deepEqual(await answer.json(), { language: "ja" });
    assert.match(answer.headers.get("content-type"), /application\/json/);
    assert.match(answer.headers.get("cache-control"), /no-store/);
  });

  test("answers null for an unknown country and when there is no country", async () => {
    assert.deepEqual(await (await worker.fetch(geoRequest("US"), {})).json(), { language: null });
    assert.deepEqual(await (await worker.fetch(geoRequest("T1"), {})).json(), { language: null });
    assert.deepEqual(await (await worker.fetch(geoRequest(undefined), {})).json(), { language: null });
  });
});

describe("worker: /setup.sh", () => {
  const realFetch = globalThis.fetch;
  after(() => {
    globalThis.fetch = realFetch;
  });

  /** Replaces the network with one answer. */
  function upstream(make) {
    globalThis.fetch = async () => make();
  }

  const setupRequest = (method = "GET") => new Request("https://dogr.dev/setup.sh", { method });

  test("a real script is passed through as plain text", async () => {
    upstream(() => new Response("#!/bin/sh\necho hi\n"));
    const answer = await worker.fetch(setupRequest(), {});
    assert.equal(answer.status, 200);
    assert.equal(await answer.text(), "#!/bin/sh\necho hi\n");
    assert.match(answer.headers.get("content-type"), /text\/plain/);
    assert.equal(answer.headers.get("x-content-type-options"), "nosniff");
  });

  test("something that is not a script never reaches sh", async () => {
    upstream(() => new Response("<html>error</html>"));
    const answer = await worker.fetch(setupRequest(), {});
    assert.equal(answer.status, 502);
  });

  test("a failed or unreachable upstream is a 502", async () => {
    upstream(() => new Response("nope", { status: 404 }));
    assert.equal((await worker.fetch(setupRequest(), {})).status, 502);
    globalThis.fetch = async () => {
      throw new Error("offline");
    };
    assert.equal((await worker.fetch(setupRequest(), {})).status, 502);
  });

  test("only GET and HEAD are answered", async () => {
    upstream(() => new Response("#!/bin/sh\n"));
    assert.equal((await worker.fetch(setupRequest("POST"), {})).status, 405);
    const head = await worker.fetch(setupRequest("HEAD"), {});
    assert.equal(head.status, 200);
    assert.equal(await head.text(), "");
  });
});
