// How a club's pages and Portal screens look. The site build, the Portal and its preview all use this file.
// A club picks from these lists. The colours are worked out here, so text can be read whatever the club picks.
export const THEMES = [["harbour", "Harbour", "A banner in the club's colour."], ["regatta", "Regatta", "Bold, with square corners and the club's colour across the top."], ["clubhouse", "Clubhouse", "Quiet and centred, with the photo in a frame."]];
export const APPEARANCES = [["dark", "Dark"], ["light", "Light"]];
export const FONTS = [["kedebideri", "Kedebideri", "Clear and modern"], ["saira", "Saira", "Sporty and narrow"], ["atkinson", "Atkinson", "Made to be easy to read"], ["serif", "Source Serif", "Traditional"]];
/** These two are for the Portal only. */
export const SPACINGS = [["compact", "Compact"], ["roomy", "Roomy"]];
export const ICON_STYLES = [["filled", "Filled"], ["outline", "Outline"]];
export const LAYOUTS = [["a", "Large banner, then one section after another"], ["b", "Short banner, with sections side by side"], ["c", "Short banner, with a main column and a narrow column"]];
export const SECTIONS = [["events", "Next on the water"], ["results", "Latest results"], ["membership", "Membership"], ["weather", "Wind and weather"], ["about", "About the club"], ["classes", "Classes we sail"], ["venue", "Where we sail"], ["officials", "Officials"]];
export const PAGES = [["events", "Calendar"], ["join", "Join"], ["about", "About"]];
/** The order of the sail colours, c0 to c11 in site.css. A class keeps its colour at every club. */
export const CLASS_HUES = ["IOM", "10R", "A", "RM", "DF65", "DF95", "RCL", "SOL", "GEN", "EC12", "WW", "1.5M"];
/** The name of a class's drawing in classes.svg, or nothing for a class with no drawing, which gets a plain sail. */
export const classIcon = (code) => (CLASS_HUES.includes(code) ? code.toLowerCase().replace(/\W/g, "-") : "");
/** What a club has until it chooses. The same as the defaults in the database. */
export const DEFAULTS = { theme: "harbour", appearance: "dark", font: "kedebideri", spacing: "compact", icons: "filled", state_colours: true, home_layout: "a", brand_colour: "#0f3550", accent_colour: "#5eead4", home_sections: ["events", "results", "membership"], pages: ["events", "join", "about"] };

/** What a State has until it chooses. Its public pages keep Saira, and its Portal screens the standard lettering. */
export const STATE_DEFAULTS = { appearance: "dark", font: "saira", brand_colour: DEFAULTS.brand_colour, accent_colour: DEFAULTS.accent_colour };

const hex = (c, or) => (/^#[0-9a-f]{6}$/i.test(c ?? "") ? c.toLowerCase() : or);
const known = (list, v, or) => (list.some(([k]) => k === v) ? v : or);
const knownAll = (list, v, or) => (Array.isArray(v) ? [...new Set(v)].filter((x) => list.some(([k]) => k === x)) : or);
/** A club's settings with anything missing or unknown filled in. */
export const settings = (s) => ({ theme: known(THEMES, s?.theme, DEFAULTS.theme), appearance: known(APPEARANCES, s?.appearance, DEFAULTS.appearance), font: known(FONTS, s?.font, DEFAULTS.font), spacing: known(SPACINGS, s?.spacing, DEFAULTS.spacing), icons: known(ICON_STYLES, s?.icons, DEFAULTS.icons), home_layout: known(LAYOUTS, s?.home_layout, DEFAULTS.home_layout), state_colours: s?.state_colours ?? DEFAULTS.state_colours,
  brand_colour: hex(s?.brand_colour, DEFAULTS.brand_colour), accent_colour: hex(s?.accent_colour, DEFAULTS.accent_colour), home_sections: knownAll(SECTIONS, s?.home_sections, DEFAULTS.home_sections), pages: knownAll(PAGES, s?.pages, DEFAULTS.pages) });

/** A club's settings, with its State's two colours until it picks its own. state: what the State has published, if anything. */
export const inState = (club, state) => (state && (club?.state_colours ?? true) ? { ...club, brand_colour: state.brand_colour, accent_colour: state.accent_colour } : club);

// ------------------------------------------------------------ colour
const rgb = (c) => [1, 3, 5].map((i) => parseInt(c.slice(i, i + 2), 16) / 255);
const toHex = (v) => "#" + v.map((x) => Math.round(Math.min(1, Math.max(0, x)) * 255).toString(16).padStart(2, "0")).join("");
const linear = (c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4), gamma = (c) => (c <= 0.0031308 ? c * 12.92 : 1.055 * c ** (1 / 2.4) - 0.055);
const light = (c) => { const [r, g, b] = rgb(c).map(linear); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
export function contrast(a, b) { const x = light(a), y = light(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); }
/** Dark or white text, whichever reads better on a colour. Black is for the few colours where neither is enough. */
export const textOn = (c) => (contrast(c, "#ffffff") >= 4.5 && contrast(c, "#ffffff") >= contrast(c, "#06141f") ? "#ffffff" : contrast(c, "#06141f") >= 4.5 ? "#06141f" : "#000000");
const mix = (a, b, part) => { const x = rgb(a), y = rgb(b); return toHex(x.map((v, i) => v * part + y[i] * (1 - part))); };
/** Moves a colour towards black or white until it stands out enough from every background. */
function clear(colour, backgrounds, ratio) {
  const to = light(backgrounds[0]) > 0.18 ? "#000000" : "#ffffff";
  for (let p = 1; p > 0; p -= 0.04) { const c = mix(colour, to, p); if (backgrounds.every((b) => contrast(c, b) >= ratio)) return c; }
  return to;
}
// OKLCH keeps the lightness even from one hue to the next, so one set of numbers suits every club.
function hueOf(c) {
  const [r, g, b] = rgb(c).map(linear), l = Math.cbrt(0.4122 * r + 0.5363 * g + 0.0815 * b), m = Math.cbrt(0.2119 * r + 0.6807 * g + 0.1074 * b), s = Math.cbrt(0.0883 * r + 0.2817 * g + 0.63 * b);
  const A = 1.978 * l - 2.4286 * m + 0.4506 * s, B = 0.0259 * l + 0.7828 * m - 0.8087 * s;
  return { chroma: Math.hypot(A, B), hue: Math.atan2(B, A) };
}
function shade(L, chroma, hue) {
  const a = chroma * Math.cos(hue), b = chroma * Math.sin(hue), l = (L + 0.3963 * a + 0.2158 * b) ** 3, m = (L - 0.1056 * a - 0.0639 * b) ** 3, s = (L - 0.0895 * a - 1.2915 * b) ** 3;
  return toHex([4.0767 * l - 3.3077 * m + 0.231 * s, -1.2684 * l + 2.6098 * m - 0.3413 * s, -0.0042 * l - 0.7034 * m + 1.7076 * s].map((x) => gamma(Math.max(0, x))));
}
const STANDARD = { deep: "#071b2c", mid: "#0f3550", panel: "#0d2b41", line: "#2b5169", foam: "#eaf6f6", dim: "#b4cbd4", code: "#04101b" };
const SHADES = {
  dark: { deep: [0.215, 0.04], mid: [0.315, 0.055], panel: [0.275, 0.045], line: [0.42, 0.05], foam: [0.965, 0.01], dim: [0.83, 0.025], code: [0.17, 0.03] },
  light: { deep: [0.988, 0.004], mid: [0.94, 0.02], panel: [0.958, 0.013], line: [0.86, 0.022], foam: [0.25, 0.035], dim: [0.45, 0.035], code: [0.935, 0.012] },
};

/** The class, attributes and colours for a club, ready to go on <body>. */
export function look(site) {
  const s = settings(site), { brand_colour: brand, accent_colour: accent, appearance } = s, { chroma, hue } = hueOf(brand);
  const c = appearance === "dark" && brand === DEFAULTS.brand_colour ? STANDARD : Object.fromEntries(Object.entries(SHADES[appearance]).map(([k, [L, max]]) => [k, shade(L, Math.min(max, chroma), hue)]));
  const page = [c.deep, c.mid, c.panel], on = textOn(brand);
  // A photo sits under the club's colour. The colour moves away from the text until the words read over any photo.
  const worst = on === "#ffffff" ? "#ffffff" : "#000000", away = on === "#ffffff" ? "#000000" : "#ffffff";
  let veil = brand; for (let p = 1; p >= 0 && contrast(mix(veil, worst, 0.8), on) < 4.5; p -= 0.04) veil = mix(brand, away, p);
  // Links and markers use the button colour. If it is too faint on the page, the club's colour is next.
  const strong = (ratio) => [accent, brand].find((x) => page.every((b) => contrast(x, b) >= ratio)) ?? clear(accent, page, ratio);
  const vars = { ...c, brand, "on-brand": on, veil, "club-accent": accent, "on-accent": textOn(accent), glow: strong(4.5), mark: strong(3), "brand-mark": clear(brand, [c.deep], 3),
    // A button that is close to the colour behind it gets an edge.
    edge: contrast(accent, c.deep) >= 3 ? accent : strong(3), "edge-on-brand": contrast(accent, brand) >= 3 ? accent : on };
  return { ...s, vars, style: Object.entries(vars).map(([k, v]) => `--${k}:${v}`).join(";") };
}
