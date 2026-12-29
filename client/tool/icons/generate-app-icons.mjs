#!/usr/bin/env node
//
// Regenerate the branded PWA icon set, and the PNG copy of every brand logo, from
// the SVG files in docs/brand/logos/.
//
//   Issue: #682 (provenance) / #233, #681 (the shipped set)
//   Requirements: FR-PL-1 · Decisions: D-10 (PWA-first)
//
// Inputs : docs/brand/logos/*.svg  (the bee comes from melargil-black.svg — see README.md)
// Outputs: client/web/icons/Icon-{192,512}.png
//          client/web/icons/Icon-maskable-{192,512}.png
//          client/web/favicon.png
//          client/web/brand/email-logo.png
//          docs/brand/logos/*.png
//
// Usage:
//   npm run generate     rewrite the icon set and the logo PNGs
//   npm run check        regenerate in memory and fail if the committed PNGs differ
//   node generate-app-icons.mjs [--check] [--out <dir>]
//
// Every geometry constant below is load-bearing: changing one changes the shipped
// artwork, so `npm run check` fails until the regenerated set is committed alongside.
//
// See README.md for why each constant is what it is.

import fs from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";
import { createCanvas, loadImage, Path2D } from "@napi-rs/canvas";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, "..", "..", "..");
const LOGOS = "docs/brand/logos";

/** The logo whose bee the app icons use. */
const MASTER = `${LOGOS}/melargil-black.svg`;

/** Rasterisation scale for the master (221.77 x 100.34 units -> 5323x2409). */
const RENDER_SCALE = 24;

/** The bee's fill in the master. No other artwork there has it. */
const BEE_FILL = "#FCAE1A";

/** Pixels more opaque than this set the bee's bounding box. */
const BOX_MIN_ALPHA = 128;

/** Breathing room around the bee's bounding box, as a fraction of its longest side. */
const PAD_FRACTION = 0.02;

/** Pixels at least this opaque are part of the silhouette. */
const SILHOUETTE_MIN_ALPHA = 8;

/** Brand amber — also the manifest's `theme_color`/`background_color`. */
const BRAND_AMBER = "#FCAE1A";

/**
 * The shipped set. `fill` is the fraction of the canvas's shorter side the bee
 * spans: the plain icons fill the square, the maskable pair stays inside
 * Android's circle/squircle safe zone.
 */
const OUTPUTS = [
  { file: "client/web/icons/Icon-192.png", size: 192, fill: 0.86 },
  { file: "client/web/icons/Icon-512.png", size: 512, fill: 0.86 },
  { file: "client/web/icons/Icon-maskable-192.png", size: 192, fill: 0.62 },
  { file: "client/web/icons/Icon-maskable-512.png", size: 512, fill: 0.62 },
  { file: "client/web/favicon.png", size: 32, fill: 0.92 },
];

/** PNG copies of the logos, for places that cannot show an SVG. Transparent ground. */
const LOGO_WIDTHS = {
  "beekeepingit-on-dark": 1320,
  "beekeepingit-on-light": 1320,
  "melargil-black": 1320,
  "melargil-white": 1320,
  bee: 512,
};

function parseArgs(argv) {
  const opts = {
    check: false,
    out: REPO,
  };
  for (let i = 0; i < argv.length; i++) {
    switch (argv[i]) {
      case "--check":
        opts.check = true;
        break;
      case "--out":
        opts.out = path.resolve(argv[++i]);
        break;
      default:
        throw new Error(`unknown argument: ${argv[i]}`);
    }
  }
  return opts;
}

/** Draw only the bee's paths from the master onto a transparent canvas. */
function renderBee() {
  const svg = fs.readFileSync(path.join(REPO, MASTER), "utf8");
  const [x, y, w, h] = svg
    .match(/viewBox="([^"]+)"/)[1]
    .split(" ")
    .map(Number);
  const canvas = createCanvas(Math.ceil(w * RENDER_SCALE), Math.ceil(h * RENDER_SCALE));
  const cx = canvas.getContext("2d");
  cx.setTransform(RENDER_SCALE, 0, 0, RENDER_SCALE, -x * RENDER_SCALE, -y * RENDER_SCALE);
  cx.fillStyle = BEE_FILL;
  const paths = [...svg.matchAll(/<path fill="([^"]+)" d="([^"]+)"/g)].filter(
    ([, fill]) => fill === BEE_FILL,
  );
  if (paths.length === 0) throw new Error(`no ${BEE_FILL} path in ${MASTER}`);
  for (const [, , d] of paths) cx.fill(new Path2D(d));
  return canvas;
}

/** The bee's bounding box, padded by PAD_FRACTION of its longest side. */
function beeBounds(page) {
  const { width, height } = page;
  const px = page.getContext("2d").getImageData(0, 0, width, height).data;
  let x0 = width;
  let y0 = height;
  let x1 = 0;
  let y1 = 0;
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (px[(y * width + x) * 4 + 3] <= BOX_MIN_ALPHA) continue;
      x0 = Math.min(x0, x);
      x1 = Math.max(x1, x);
      y0 = Math.min(y0, y);
      y1 = Math.max(y1, y);
    }
  }
  const pad = Math.round(Math.max(x1 - x0, y1 - y0) * PAD_FRACTION);
  return { x: x0 - pad, y: y0 - pad, width: x1 - x0 + 2 * pad + 1, height: y1 - y0 + 2 * pad + 1 };
}

function cropBee(page, box) {
  const canvas = createCanvas(box.width, box.height);
  canvas
    .getContext("2d")
    .drawImage(page, box.x, box.y, box.width, box.height, 0, 0, box.width, box.height);
  return canvas;
}

/**
 * Flat-white silhouette of the cropped bee, anti-aliased alpha preserved.
 *
 * Deliberately a second canvas rather than one fused pass over `cropBee`'s
 * pixels: the `drawImage` round-trip trips the canvas's premultiplied-alpha
 * storage, and the committed PNGs are the output of that exact sequence.
 */
function whiten(bee) {
  const canvas = createCanvas(bee.width, bee.height);
  const cx = canvas.getContext("2d");
  cx.drawImage(bee, 0, 0);
  const frame = cx.getImageData(0, 0, bee.width, bee.height);
  const px = frame.data;
  for (let i = 0; i < px.length; i += 4) {
    if (px[i + 3] > SILHOUETTE_MIN_ALPHA) {
      px[i] = 255;
      px[i + 1] = 255;
      px[i + 2] = 255;
    }
  }
  cx.putImageData(frame, 0, 0);
  return canvas;
}

/**
 * `image` halved until the next halving would go below `width` x `height`. One big
 * reduction samples too few source pixels and leaves jagged edges.
 */
function halveTowards(image, width, height) {
  let current = image;
  while (current.width >= 2 * width && current.height >= 2 * height) {
    const next = createCanvas(Math.ceil(current.width / 2), Math.ceil(current.height / 2));
    next.getContext("2d").drawImage(current, 0, 0, next.width, next.height);
    current = next;
  }
  return current;
}

/** Centre `bee` on a `size`-square amber tile, spanning `fill` of the canvas. */
function renderIcon(bee, size, fill) {
  const canvas = createCanvas(size, size);
  const cx = canvas.getContext("2d");
  cx.fillStyle = BRAND_AMBER;
  cx.fillRect(0, 0, size, size);
  const scale = (size * fill) / Math.max(bee.width, bee.height);
  const w = bee.width * scale;
  const h = bee.height * scale;
  cx.drawImage(halveTowards(bee, w, h), (size - w) / 2, (size - h) / 2, w, h);
  return canvas.toBuffer("image/png");
}

/** Draw a whole logo on a transparent canvas `width` pixels wide. */
async function renderLogo(name, width) {
  const svg = fs.readFileSync(path.join(REPO, LOGOS, `${name}.svg`), "utf8");
  const [, , w, h] = svg
    .match(/viewBox="([^"]+)"/)[1]
    .split(" ")
    .map(Number);
  const height = Math.round((width * h) / w);
  // Without its own size an SVG is rasterised small and then stretched.
  const img = await loadImage(
    Buffer.from(svg.replace("<svg ", `<svg width="${width}" height="${height}" `)),
  );
  const canvas = createCanvas(width, height);
  canvas.getContext("2d").drawImage(img, 0, 0, width, height);
  return canvas.toBuffer("image/png");
}

/**
 * The logo the emails show, on their own cream ground (BrandTokens.cream): a mail app that
 * darkens the page must not leave plum letters on black.
 */
const EMAIL_LOGO = {
  file: "client/web/brand/email-logo.png",
  logo: "beekeepingit-on-light",
  width: 480,
  margin: 16,
  ground: "#F6F3EC",
};

async function renderEmailLogo({ logo, width, margin, ground }) {
  const picture = await loadImage(await renderLogo(logo, width));
  const canvas = createCanvas(width + 2 * margin, picture.height + 2 * margin);
  const cx = canvas.getContext("2d");
  cx.fillStyle = ground;
  cx.fillRect(0, 0, canvas.width, canvas.height);
  cx.drawImage(picture, margin, margin);
  return canvas.toBuffer("image/png");
}

/** How far one colour channel may differ before two pixels count as different. */
const CHANNEL_TOLERANCE = 2;

/**
 * True when two PNG buffers decode to the same picture.
 *
 * Not a byte comparison: encoders differ between platforms for the same raster (#687).
 * The tolerance absorbs rounding on anti-aliased edges, which the eye cannot see.
 */
async function samePixels(a, b) {
  const pixels = async (buf) => {
    // Decoding is asynchronous. Drawing before it ends gives an empty canvas, and
    // two empty canvases are always "the same".
    const img = await loadImage(buf);
    const c = createCanvas(img.width, img.height);
    const cx = c.getContext("2d");
    cx.drawImage(img, 0, 0);
    const { data } = cx.getImageData(0, 0, img.width, img.height);
    if (!data.some((v) => v !== 0)) throw new Error("a PNG decoded to an empty picture");
    return { w: img.width, h: img.height, data };
  };
  const [A, B] = await Promise.all([pixels(a), pixels(b)]);
  if (A.w !== B.w || A.h !== B.h) return false;
  return A.data.every((v, i) => Math.abs(v - B.data[i]) <= CHANNEL_TOLERANCE);
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));

  const page = renderBee();
  console.log(`rendered master at ${page.width}x${page.height} (scale ${RENDER_SCALE})`);
  const box = beeBounds(page);
  console.log(`bee bounding box ${box.width}x${box.height} at ${box.x},${box.y}`);
  const bee = whiten(cropBee(page, box));

  const files = OUTPUTS.map(({ file, size, fill }) => ({ file, png: renderIcon(bee, size, fill) }));
  files.push({ file: EMAIL_LOGO.file, png: await renderEmailLogo(EMAIL_LOGO) });
  for (const [name, width] of Object.entries(LOGO_WIDTHS)) {
    files.push({ file: `${LOGOS}/${name}.png`, png: await renderLogo(name, width) });
  }

  let drift = 0;
  for (const { file, png } of files) {
    const target = path.join(opts.out, file);
    if (opts.check) {
      const committed = fs.existsSync(target) ? fs.readFileSync(target) : null;
      if (committed === null) {
        drift++;
        console.error(`  DRIFT  ${file} — missing`);
      } else if (await samePixels(committed, png)) {
        const note =
          committed.length === png.length
            ? ""
            : ` (re-encoded: ${committed.length} vs ${png.length} bytes)`;
        console.log(`  ok     ${file}${note}`);
      } else {
        drift++;
        console.error(`  DRIFT  ${file} — the rendered artwork differs`);
      }
    } else if (fs.existsSync(target) && (await samePixels(fs.readFileSync(target), png))) {
      // Same artwork: keep the committed bytes, which other files are copies of.
      console.log(`  same   ${file}`);
    } else {
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, png);
      console.log(`  wrote  ${file} (${png.length} bytes)`);
    }
  }

  if (drift > 0) {
    console.error(
      `\n${drift} file(s) differ from this generator's output. ` +
        "Run `npm run generate` and commit the result, or restore the files.",
    );
    process.exitCode = 1;
  } else if (opts.check) {
    console.log("\nevery committed PNG matches the generator.");
  }
}

await main();
