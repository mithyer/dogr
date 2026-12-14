// Where the desktop downloads of dogr.dev come from. The Worker (worker.js) sends /get/mac, /get/mac-intel, /get/windows,
// /get/linux and /get/linux-arm64 to the newest package of the desktop app, so the buttons on the pages never have to change when
// a new version is released.
//
// Every release lives in the open source repository `mithyer/dogr-desktop`: one release per version holds the packages of all five
// kinds of computer, so GitHub's "latest release" cannot tell which package fits which computer. Next to them the release script
// keeps one small file per kind on the orphan branch `release-feeds` that names the newest version: `update/<target>.json` for a
// Mac (the same file the desktop app reads to find out about a new version; a preview release does not write it) and
// `download/<target>.json` for Windows and Linux (read only here: those apps have no updater). The Worker reads that file and
// builds the address of the disk image (Mac), the installer or fallback ZIP (Windows) or the `.tar.gz` archive (Linux) from it. The buttons work before
// a release exists: the small file is missing then, and the visitor lands on the releases page of that repository, which is the
// same place the package will be found in once it is published.
//
// Until 2026-12-11 the Mac and Windows packages came from `mithyer/dogr-desktop-publish` (branch `main`, 0.2.6, one release per
// kind of computer). That repository is no longer written, so reading it would have kept offering 0.2.6.
//
// This is its own file, not part of worker.js, for the reason given in app-store.js: a Worker must export only its handler.
// TEST:tests/site.test.mjs[worker: /get/mac]

/** The open source repository of the desktop app: every package of every kind of computer is published in its releases. */
export const DESKTOP_REPOSITORY = "mithyer/dogr-desktop";

/** The orphan branch of that repository where the release script writes the small files. */
const FILE_BRANCH = "release-feeds";

/**
 * Where a person lands when the newest package cannot be found (no release yet, GitHub did not answer, the file looks wrong).
 * A page they can read is better than an error text for someone who pressed a button.
 */
export const DESKTOP_RELEASES_URL = `https://github.com/${DESKTOP_REPOSITORY}/releases`;

/**
 * The addresses the Worker answers with a desktop download, and the kind of computer each one is for.
 * The plain Mac address is Apple Silicon, the kind of every Mac sold since late 2020; Intel Macs, Windows and the two kinds of
 * Linux PC have their own.
 */
export const DESKTOP_DOWNLOADS = {
  "/get/mac": "macos-arm64",
  "/get/mac-intel": "macos-x86_64",
  "/get/windows": "windows-x86_64",
  "/get/linux": "linux-x86_64",
  "/get/linux-arm64": "linux-arm64",
};

/**
 * What differs between the kinds of computer: the repository, the branch and the folder of the small file, the field that names
 * the package in it, the ending of the package's file name, an optional preferred installer descriptor, and the page to fall back to.
 * A Mac gets a disk image, Windows prefers its Inno Setup installer and falls back to its portable ZIP when older feeds only list
 * `zip`, and Linux gets a `.tar.gz` archive.
 */
const KINDS = {
  "macos-arm64": { repository: DESKTOP_REPOSITORY, branch: FILE_BRANCH, folder: "update", field: "dmg", extension: "dmg", releases: DESKTOP_RELEASES_URL },
  "macos-x86_64": { repository: DESKTOP_REPOSITORY, branch: FILE_BRANCH, folder: "update", field: "dmg", extension: "dmg", releases: DESKTOP_RELEASES_URL },
  "windows-x86_64": {
    repository: DESKTOP_REPOSITORY,
    branch: FILE_BRANCH,
    folder: "download",
    field: "zip",
    extension: "zip",
    preferred: { field: "installer", ending: "-windows-x86_64-setup.exe", extension: "exe" },
    releases: DESKTOP_RELEASES_URL,
  },
  "linux-x86_64": { repository: DESKTOP_REPOSITORY, branch: FILE_BRANCH, folder: "download", field: "tar_gz", extension: "tar.gz", releases: DESKTOP_RELEASES_URL },
  "linux-arm64": { repository: DESKTOP_REPOSITORY, branch: FILE_BRANCH, folder: "download", field: "tar_gz", extension: "tar.gz", releases: DESKTOP_RELEASES_URL },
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
  return `https://raw.githubusercontent.com/${kind.repository}/${kind.branch}/${kind.folder}/${target}.json`;
}

/**
 * The page a visitor is sent to when the newest package of one kind of computer cannot be found.
 * @param {string} target One of the values of `DESKTOP_DOWNLOADS`, for example "linux-arm64".
 * @returns {string} The address of the releases page of the repository that holds that kind's packages.
 * @throws {Error} When the target is not one of the known kinds.
 */
export function desktopReleasesUrl(target) {
  const kind = Object.hasOwn(KINDS, target) ? KINDS[target] : null;
  if (kind === null) throw new Error(`unknown desktop target: ${target}`);
  return kind.releases;
}

/**
 * Checks whether a package asset name starts with `Dogr-`, uses only safe plain characters, and ends with the expected suffix.
 * @param {unknown} name Candidate file name from the feed JSON.
 * @param {string} ending Expected trailing suffix such as `-macos-arm64.dmg` or `-windows-x86_64-setup.exe`.
 * @param {string} extension Expected extension from `KINDS`, without leading dot (`dmg`, `zip`, `exe`, `tar.gz`).
 * @returns {boolean} True when `name` may be placed in a GitHub Release download path.
 */
function validPackageName(name, ending, extension) {
  // `extension` is one of the constants above, never text from the file; its dot is escaped so it matches only a dot.
  const plain = new RegExp(`^Dogr-[A-Za-z0-9._-]{1,100}\\.${extension.replace(".", "\\.")}$`);
  return typeof name === "string" && plain.test(name) && name.endsWith(ending) && !name.includes("..");
}

/**
 * Reads a small file and builds the address of the package it names (a disk image for a Mac, the installer or fallback ZIP
 * for Windows, a `.tar.gz` archive for Linux).
 * Nothing in the file is used as an address: only the tag and the file name are taken, each checked against a strict pattern,
 * and the address is built here from the fixed repository of that kind. A damaged or tampered file can therefore never send a visitor anywhere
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
  if (typeof tag !== "string" || !TAG.test(tag)) return null;
  // When a target defines a preferred field (Windows installer) and the feed includes it, validate it strictly and reject
  // tampered or malformed entries instead of silently falling back to the portable ZIP.
  if (kind.preferred && file[kind.preferred.field] !== undefined) {
    const preferredName = file[kind.preferred.field]?.name;
    if (!validPackageName(preferredName, kind.preferred.ending, kind.preferred.extension)) return null;
    return `https://github.com/${kind.repository}/releases/download/${tag}/${preferredName}`;
  }
  const name = file[kind.field]?.name;
  const ending = `-${target}.${kind.extension}`;
  if (!validPackageName(name, ending, kind.extension)) return null;
  return `https://github.com/${kind.repository}/releases/download/${tag}/${name}`;
}
