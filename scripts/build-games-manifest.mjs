// Scans games/<letter or 0-9>/<game>/ and writes games/games.json for the Game Hub.
// Optional game.json: { name, genre|category, emoji, icon|cover, remoteIcon }.
import { readdir, readFile, writeFile, access } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const IMAGE_NAMES = ["cover", "thumbnail", "thumb", "icon", "logo", "preview"];
const IMAGE_EXTS = ["png", "jpg", "jpeg", "webp", "gif", "svg"];

const exists = file => access(file).then(() => true, () => false);
const readJson = async file => JSON.parse(await readFile(file, "utf8").catch(() => "{}"));

function titleCase(slug) {
  return slug.replace(/[-_]+/g, " ").replace(/([a-z])(\d)/gi, "$1 $2").replace(/\b\w/g, c => c.toUpperCase()).trim();
}
function genreCase(value) {
  return titleCase(String(value || "Game")).slice(0, 30);
}

async function findImage(dir, meta) {
  const isLocal = name => typeof name === "string" && !/^[a-z]+:|^\/\//i.test(name);
  const names = [meta.cover].filter(isLocal);
  for (const ext of IMAGE_EXTS) names.push(`cover.${ext}`);
  if (isLocal(meta.icon)) names.push(meta.icon);
  for (const name of IMAGE_NAMES.slice(1)) for (const ext of IMAGE_EXTS) names.push(`${name}.${ext}`);
  let placeholder = false;
  for (const name of new Set(names)) {
    const file = path.join(dir, name);
    if (!(await exists(file))) continue;
    if (/\.svg$/i.test(name) && /lunamix/i.test(await readFile(file, "utf8"))) {
      placeholder = true;
      continue;
    }
    return name;
  }
  if (placeholder && typeof meta.remoteIcon === "string") {
    try {
      const url = new URL(meta.remoteIcon);
      if (url.protocol === "https:" && !url.username && !url.password) return url.href;
    } catch (error) {
      if (!(error instanceof TypeError)) throw error;
    }
  }
  return "";
}

async function describe(dir, slug, urlBase) {
  const meta = await readJson(path.join(dir, "game.json"));
  const image = await findImage(dir, meta);
  const html = await readFile(path.join(dir, "index.html"), "utf8").catch(() => "");
  const title = (html.match(/<title>([^<]*)<\/title>/i)?.[1] || "").trim();
  const name = String(meta.name || (title && !/^clever$/i.test(title) ? title : titleCase(slug))).slice(0, 60);
  return {
    id: String(meta.slug || slug).toLowerCase().replace(/[^a-z0-9]+/g, "-"),
    name,
    genre: genreCase(meta.genre || meta.category),
    emoji: typeof meta.emoji === "string" && meta.emoji ? meta.emoji : "🎮",
    image: image && !image.startsWith("https://") ? `${urlBase}/${image}` : image,
    url: `${urlBase}/index.html`
  };
}

export async function buildManifest(baseDir = root) {
  const gamesDir = path.join(baseDir, "games");
  const games = [];
  const seen = new Set();
  const letters = (await readdir(gamesDir, { withFileTypes: true })).filter(entry => entry.isDirectory() && (/^[a-z0-9]$/i.test(entry.name) || entry.name === "0-9"));
  for (const letter of letters.map(entry => entry.name).sort()) {
    const letterDir = path.join(gamesDir, letter);
    const entries = (await readdir(letterDir, { withFileTypes: true })).filter(entry => entry.isDirectory()).map(entry => entry.name).sort();
    // A letter folder that is itself a game (index.html + game.json).
    if (await exists(path.join(letterDir, "index.html")) && await exists(path.join(letterDir, "game.json"))) {
      entries.unshift("");
    }
    for (const slug of entries) {
      const dir = path.join(letterDir, slug);
      if (!(await exists(path.join(dir, "index.html")))) continue;
      const game = await describe(dir, slug || letter, `games/${letter}${slug ? `/${slug}` : ""}`);
      let id = game.id;
      for (let n = 2; seen.has(id); n++) id = `${game.id}-${n}`;
      seen.add(id);
      games.push({ ...game, id });
    }
  }
  return games;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const games = await buildManifest();
  await writeFile(path.join(root, "games", "games.json"), JSON.stringify({ games }, null, 2) + "\n");
  console.log(`Wrote ${games.length} games to games/games.json`);
}
