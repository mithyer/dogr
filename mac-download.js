// Where the Mac downloads of dogr.dev come from. The Worker (worker.js) sends /get/mac and /get/mac-intel to the newest disk image
// of the desktop app, so the buttons on the page never have to change when a new version is released.
//
// The releases live in a public GitHub repository, one release per processor kind (the tag ends in -macos-arm64 or
// -macos-x86_64), so GitHub's "latest release" cannot tell which one is newest. Next to them the release script keeps one small file per
// kind, `update/<target>.json`, that names the newest version. The Worker reads that file and builds the address of the disk image
// from it. This is the same file the desktop app reads to find out about a new version.
//
// This is its own file, not part of worker.js, for the reason given in app-store.js: a Worker must export only its handler.
// TEST:tests/site.test.mjs[worker: /get/mac]

/** The public GitHub repository that holds the macOS releases and the update files. */
export const MAC_REPOSITORY = "mithyer/dogr-desktop-publish";

/** The branch of that repository where the release script writes the update files. */
const FEED_BRANCH = "main";

/**
 * Where a person lands when the newest disk image cannot be found (no release yet, GitHub did not answer, the file looks wrong).
 * A page they can read is better than an error text for someone who pressed a button.
 */
export const MAC_RELEASES_URL = `https://github.com/${MAC_REPOSITORY}/releases`;

/**
 * The addresses the Worker answers with a Mac download, and the kind of Mac each one is for.
 * The plain address is Apple Silicon, the kind of every Mac sold since late 2020; Intel has its own address.
 */
export const MAC_DOWNLOADS = { "/get/mac": "macos-arm64", "/get/mac-intel": "macos-x86_64" };

/** What a release tag may look like. The same rule the release script uses, so a tag cannot add a slash or a dot-dot. */
const TAG = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;

/**
 * Builds the address of the update file of one kind of Mac.
 * @param {string} target One of the values of `MAC_DOWNLOADS`, for example "macos-arm64".
 * @returns {string} The address of the file on the raw-content host of GitHub.
 */
export function macFeedUrl(target) {
  return `https://raw.githubusercontent.com/${MAC_REPOSITORY}/${FEED_BRANCH}/update/${target}.json`;
}

/**
 * Reads an update file and builds the address of the disk image it names.
 * Nothing in the file is used as an address: only the tag and the file name are taken, each checked against a strict pattern,
 * and the address is built here from the fixed repository. A damaged or tampered file can therefore never send a visitor anywhere
 * but to a file of that repository.
 * @param {string} text The content of the update file.
 * @param {string} target The kind of Mac asked for. The file must say the same.
 * @returns {string | null} The address of the disk image, or null when the file is not a valid update file of that kind.
 */
export function macDiskImageUrl(text, target) {
  let feed;
  try {
    feed = JSON.parse(text);
  } catch {
    return null;
  }
  if (feed === null || typeof feed !== "object" || feed.schema !== 1 || feed.target !== target) return null;
  const tag = feed.tag;
  const name = feed.dmg?.name;
  if (typeof tag !== "string" || !TAG.test(tag)) return null;
  // The name starts with the product name, ends with the kind of Mac and ".dmg", and holds only plain characters.
  if (typeof name !== "string" || !/^Dogr-[A-Za-z0-9._-]{1,100}\.dmg$/.test(name) || !name.endsWith(`-${target}.dmg`)) return null;
  if (name.includes("..")) return null;
  return `https://github.com/${MAC_REPOSITORY}/releases/download/${tag}/${name}`;
}
