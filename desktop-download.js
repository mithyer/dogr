// Where the desktop downloads of dogr.dev come from. The Worker (worker.js) sends /get/mac, /get/mac-intel and /get/windows to the
// newest package of the desktop app, so the buttons on the pages never have to change when a new version is released.
//
// The releases live in a public GitHub repository, one release per kind of computer (the tag ends in -macos-arm64, -macos-x86_64
// or -windows-x86_64), so GitHub's "latest release" cannot tell which one is newest. Next to them the release script keeps one
// small file per kind that names the newest version: `update/<target>.json` for a Mac (the same file the desktop app reads to find
// out about a new version) and `download/<target>.json` for Windows (read only here: the Windows app has no updater). The Worker
// reads that file and builds the address of the disk image (Mac) or the ZIP (Windows) from it.
//
// This is its own file, not part of worker.js, for the reason given in app-store.js: a Worker must export only its handler.
// TEST:tests/site.test.mjs[worker: /get/mac]

/** The public GitHub repository that holds the desktop releases and the small files. */
export const DESKTOP_REPOSITORY = "mithyer/dogr-desktop-publish";

/** The branch of that repository where the release script writes the small files. */
const FILE_BRANCH = "main";

/**
 * Where a person lands when the newest package cannot be found (no release yet, GitHub did not answer, the file looks wrong).
 * A page they can read is better than an error text for someone who pressed a button.
 */
export const DESKTOP_RELEASES_URL = `https://github.com/${DESKTOP_REPOSITORY}/releases`;

/**
 * The addresses the Worker answers with a desktop download, and the kind of computer each one is for.
 * The plain Mac address is Apple Silicon, the kind of every Mac sold since late 2020; Intel Macs and Windows have their own.
 */
export const DESKTOP_DOWNLOADS = { "/get/mac": "macos-arm64", "/get/mac-intel": "macos-x86_64", "/get/windows": "windows-x86_64" };

/**
 * What differs between the kinds of computer: the folder of the small file, the field that names the package in it, and the
 * ending of the package's file name. A Mac gets a disk image, Windows a ZIP.
 */
const KINDS = {
  "macos-arm64": { folder: "update", field: "dmg", extension: "dmg" },
  "macos-x86_64": { folder: "update", field: "dmg", extension: "dmg" },
  "windows-x86_64": { folder: "download", field: "zip", extension: "zip" },
};

/** What a release tag may look like. The same rule the release script uses, so a tag cannot add a slash or a dot-dot. */
const TAG = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;

/**
 * Builds the address of the small file of one kind of computer.
 * @param {string} target One of the values of `DESKTOP_DOWNLOADS`, for example "macos-arm64".
 * @returns {string} The address of the file on the raw-content host of GitHub.
 * @throws {Error} When the target is not one of the known kinds.
 */
export function desktopFileUrl(target) {
  const kind = Object.hasOwn(KINDS, target) ? KINDS[target] : null;
  if (kind === null) throw new Error(`unknown desktop target: ${target}`);
  return `https://raw.githubusercontent.com/${DESKTOP_REPOSITORY}/${FILE_BRANCH}/${kind.folder}/${target}.json`;
}

/**
 * Reads a small file and builds the address of the package it names (a disk image for a Mac, a ZIP for Windows).
 * Nothing in the file is used as an address: only the tag and the file name are taken, each checked against a strict pattern,
 * and the address is built here from the fixed repository. A damaged or tampered file can therefore never send a visitor anywhere
 * but to a file of that repository.
 * @param {string} text The content of the small file.
 * @param {string} target The kind of computer asked for. The file must say the same.
 * @returns {string | null} The address of the package, or null when the file is not a valid file of that kind.
 */
export function desktopPackageUrl(text, target) {
  const kind = Object.hasOwn(KINDS, target) ? KINDS[target] : null;
  if (kind === null) return null;
  let file;
  try {
    file = JSON.parse(text);
  } catch {
    return null;
  }
  if (file === null || typeof file !== "object" || file.schema !== 1 || file.target !== target) return null;
  const tag = file.tag;
  const name = file[kind.field]?.name;
  if (typeof tag !== "string" || !TAG.test(tag)) return null;
  // The name starts with the product name, ends with the kind of computer and the extension, and holds only plain characters.
  const ending = `-${target}.${kind.extension}`;
  // `kind.extension` is one of the constants above, never text from the file, so it is safe inside the pattern.
  const plain = new RegExp(`^Dogr-[A-Za-z0-9._-]{1,100}\\.${kind.extension}$`);
  if (typeof name !== "string" || !plain.test(name) || !name.endsWith(ending) || name.includes("..")) return null;
  return `https://github.com/${DESKTOP_REPOSITORY}/releases/download/${tag}/${name}`;
}
