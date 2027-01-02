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
/** The short mark cut out of each class's sail, so colour never says the class alone. Drawn from Saira Black (OFL), so no font has to load. */
const CLASS_MARKS = {
  IOM: "M4.2 20.6V12.7L2.7 13.3V11.2L4.9 10.1H6.6V20.6ZM8 20.6V10.1H11.5L12.6 16.9H12.7L13.8 10.1H17.2V20.6H15V13.2H14.9L13.6 20.6H11.6L10.3 13.2H10.2V20.6Z",
  "10R": "M5.8 20.6V12.7L4.3 13.3V11.2L6.4 10.1H8.2V20.6ZM12.6 20.7Q11.7 20.7 11.1 20.6Q10.5 20.4 10.1 20Q9.8 19.6 9.6 19Q9.5 18.4 9.5 17.5Q9.4 16.6 9.4 15.4Q9.4 14.1 9.5 13.2Q9.5 12.3 9.6 11.7Q9.8 11.1 10.1 10.7Q10.5 10.3 11.1 10.1Q11.7 10 12.6 10Q13.5 10 14.1 10.1Q14.7 10.3 15 10.7Q15.4 11.1 15.5 11.7Q15.7 12.3 15.7 13.2Q15.7 14.1 15.7 15.4Q15.7 16.6 15.7 17.5Q15.7 18.4 15.5 19Q15.4 19.6 15 20Q14.7 20.4 14.1 20.6Q13.5 20.7 12.6 20.7ZM12.6 18.7Q12.8 18.7 12.9 18.7Q13.1 18.6 13.2 18.5Q13.3 18.3 13.3 18Q13.3 17.6 13.3 17Q13.4 16.3 13.4 15.4Q13.4 14.4 13.3 13.7Q13.3 13.1 13.3 12.7Q13.3 12.4 13.2 12.2Q13.1 12.1 12.9 12Q12.8 12 12.6 12Q12.4 12 12.2 12Q12.1 12.1 12 12.2Q11.9 12.4 11.9 12.7Q11.8 13.1 11.8 13.7Q11.8 14.4 11.8 15.4Q11.8 16.3 11.8 17Q11.8 17.6 11.9 18Q11.9 18.3 12 18.5Q12.1 18.6 12.2 18.7Q12.4 18.7 12.6 18.7Z",
  A: "M4.7 20.6 7.8 10.1H12.2L15.3 20.6H12.1L11.6 18.8H8.3L7.8 20.6ZM8.8 16.6H11.1L10 12.7H9.9Z",
  RM: "M4 20.6V10.1H8.3L10 15.6H10.1L11.7 10.1H16V20.6H13V14.3H12.8L11 20.6H8.9L7.1 14.3H7V20.6Z",
  DF65: "M6.6 20.7Q5.7 20.7 5.1 20.6Q4.5 20.4 4.1 20Q3.8 19.6 3.6 18.8Q3.5 18.5 3.4 18Q3.4 17.5 3.3 16.8Q3.3 16.1 3.3 15.3Q3.3 14.5 3.3 13.9Q3.4 13.2 3.5 12.7Q3.5 12.2 3.6 11.9Q3.9 11.2 4.3 10.8Q4.7 10.3 5.3 10.2Q5.9 10 6.8 10Q7.2 10 7.6 10Q8 10.1 8.4 10.1Q8.9 10.2 9.3 10.3V12.1Q8.9 12.1 8.5 12Q8.1 12 7.8 12Q7.5 12 7.3 12Q6.7 12 6.4 12.1Q6.1 12.1 5.9 12.4Q5.8 12.7 5.7 13.2Q5.7 13.8 5.7 14.6H5.8Q5.9 14.4 6.1 14.3Q6.3 14.1 6.6 14Q6.9 13.9 7.4 13.9Q7.9 13.9 8.4 14Q8.8 14.1 9.1 14.5Q9.4 14.8 9.5 15.4Q9.7 16 9.7 17.1Q9.7 18.1 9.5 18.8Q9.4 19.5 9 19.9Q8.7 20.4 8.1 20.5Q7.5 20.7 6.6 20.7ZM6.5 18.8Q6.8 18.8 7 18.7Q7.2 18.7 7.2 18.5Q7.3 18.3 7.3 18.1Q7.4 17.8 7.4 17.3Q7.4 16.9 7.3 16.6Q7.3 16.3 7.2 16.2Q7.1 16 7 15.9Q6.8 15.9 6.5 15.9Q6.2 15.9 6.1 15.9Q5.9 16 5.8 16.1Q5.7 16.3 5.7 16.6Q5.7 16.8 5.7 17.2Q5.7 17.7 5.7 18Q5.7 18.3 5.8 18.4Q5.9 18.6 6.1 18.7Q6.2 18.8 6.5 18.8ZM13.5 20.7Q13.1 20.7 12.6 20.7Q12.1 20.6 11.7 20.6Q11.2 20.5 10.8 20.4V18.6Q11.2 18.6 11.6 18.7Q12 18.7 12.3 18.7Q12.6 18.7 12.9 18.7Q13.4 18.7 13.6 18.7Q13.9 18.6 14 18.5Q14.2 18.3 14.2 18.1Q14.3 17.8 14.3 17.3Q14.3 16.8 14.2 16.6Q14.2 16.3 14 16.1Q13.9 16 13.6 15.9Q13.3 15.9 12.9 15.9Q12.6 15.9 12.2 15.9Q11.9 15.9 11.6 15.9Q11.2 16 10.9 16V10.1H16.2V12.1H13V14Q13.2 14 13.4 14Q13.6 13.9 13.8 13.9Q14 13.9 14.2 13.9Q14.9 13.9 15.4 14.1Q15.9 14.3 16.2 14.7Q16.4 15.1 16.6 15.7Q16.7 16.3 16.7 17.1Q16.7 18.1 16.5 18.8Q16.4 19.5 16 19.9Q15.7 20.3 15.1 20.5Q14.4 20.7 13.5 20.7Z",
  DF95: "M6.1 20.7Q5.7 20.7 5.3 20.7Q4.9 20.6 4.5 20.6Q4 20.5 3.7 20.4V18.6Q4 18.6 4.4 18.7Q4.8 18.7 5.1 18.7Q5.4 18.7 5.7 18.7Q6.2 18.7 6.6 18.6Q6.9 18.5 7 18.2Q7.2 17.9 7.2 17.4Q7.2 16.9 7.2 16.1H7.1Q7 16.3 6.8 16.4Q6.6 16.6 6.3 16.7Q6 16.8 5.6 16.8Q5 16.8 4.6 16.7Q4.2 16.6 3.9 16.3Q3.6 15.9 3.4 15.3Q3.3 14.7 3.3 13.6Q3.3 12.6 3.4 11.9Q3.6 11.2 3.9 10.8Q4.2 10.4 4.8 10.2Q5.4 10 6.4 10Q7.3 10 7.9 10.1Q8.5 10.3 8.9 10.7Q9.2 11.1 9.3 11.8Q9.5 12.3 9.5 13.2Q9.6 14.1 9.6 15.3Q9.6 16.2 9.6 16.9Q9.5 17.6 9.4 18.1Q9.3 18.6 9.2 19Q9 19.6 8.6 20Q8.2 20.4 7.6 20.6Q7 20.7 6.1 20.7ZM6.4 14.8Q6.7 14.8 6.9 14.8Q7 14.7 7.1 14.5Q7.2 14.4 7.2 14.1Q7.2 13.9 7.2 13.5Q7.2 13 7.2 12.7Q7.2 12.4 7.1 12.2Q7 12 6.8 12Q6.7 11.9 6.4 11.9Q6.1 11.9 6 12Q5.8 12 5.7 12.2Q5.6 12.3 5.6 12.6Q5.6 12.9 5.6 13.4Q5.6 13.8 5.6 14.1Q5.6 14.4 5.7 14.5Q5.8 14.7 5.9 14.8Q6.1 14.8 6.4 14.8ZM13.5 20.7Q13.1 20.7 12.7 20.7Q12.2 20.6 11.7 20.6Q11.2 20.5 10.8 20.4V18.6Q11.3 18.6 11.6 18.7Q12 18.7 12.3 18.7Q12.6 18.7 12.9 18.7Q13.4 18.7 13.7 18.7Q14 18.6 14.1 18.5Q14.2 18.3 14.3 18.1Q14.3 17.8 14.3 17.3Q14.3 16.8 14.3 16.6Q14.2 16.3 14.1 16.1Q13.9 16 13.7 15.9Q13.4 15.9 12.9 15.9Q12.6 15.9 12.3 15.9Q11.9 15.9 11.6 15.9Q11.3 16 10.9 16V10.1H16.3V12.1H13.1V14Q13.2 14 13.4 14Q13.6 13.9 13.8 13.9Q14 13.9 14.2 13.9Q15 13.9 15.4 14.1Q15.9 14.3 16.2 14.7Q16.5 15.1 16.6 15.7Q16.7 16.3 16.7 17.1Q16.7 18.1 16.6 18.8Q16.4 19.5 16.1 19.9Q15.7 20.3 15.1 20.5Q14.5 20.7 13.5 20.7Z",
  RCL: "M6.5 20.6V10.1H9.7V18.2H13.5V20.6Z",
  SOL: "M10.2 20.7Q9.6 20.7 8.9 20.7Q8.1 20.6 7.4 20.6Q6.8 20.5 6.2 20.5V18.3Q6.8 18.3 7.4 18.3Q7.9 18.4 8.4 18.4Q8.9 18.4 9.2 18.4Q9.9 18.4 10.3 18.4Q10.6 18.3 10.7 18.2Q10.8 18.2 10.9 18.1Q10.9 18 10.9 17.8Q10.9 17.7 10.9 17.5Q10.9 17.3 10.9 17.1Q10.9 16.9 10.7 16.9Q10.6 16.8 10.4 16.7Q10.1 16.7 9.7 16.6L7.7 16.4Q7.2 16.3 6.8 16.1Q6.5 15.8 6.3 15.4Q6.1 15 6 14.4Q5.9 13.9 5.9 13.2Q5.9 12.1 6.2 11.5Q6.5 10.9 7.1 10.5Q7.7 10.2 8.4 10.1Q9.1 10 10 10Q10.6 10 11.3 10Q12 10.1 12.6 10.1Q13.2 10.2 13.5 10.3V12.5Q13.2 12.4 12.6 12.4Q12.1 12.3 11.6 12.3Q11 12.3 10.5 12.3Q10.1 12.3 9.8 12.3Q9.5 12.3 9.3 12.4Q9.2 12.5 9.1 12.7Q9.1 12.8 9.1 13.1Q9.1 13.4 9.1 13.6Q9.2 13.7 9.4 13.8Q9.6 13.9 10 13.9L11.8 14.1Q12.2 14.2 12.6 14.3Q12.9 14.4 13.2 14.6Q13.5 14.8 13.7 15.3Q13.9 15.5 13.9 15.8Q14 16 14 16.4Q14.1 16.8 14.1 17.3Q14.1 18.2 13.9 18.8Q13.7 19.5 13.4 19.8Q13 20.2 12.5 20.4Q12 20.6 11.5 20.7Q10.9 20.7 10.2 20.7Z",
  GEN: "M10.5 20.7Q9.3 20.7 8.5 20.6Q7.7 20.4 7.1 20Q6.6 19.7 6.3 19.1Q6 18.5 5.8 17.5Q5.7 16.6 5.7 15.4Q5.7 14.1 5.8 13.2Q6 12.2 6.3 11.6Q6.6 11 7.1 10.7Q7.7 10.3 8.5 10.1Q9.3 10 10.5 10Q11 10 11.7 10Q12.3 10.1 13 10.1Q13.7 10.2 14.2 10.3V12.5Q13.7 12.4 13.2 12.4Q12.7 12.3 12.2 12.3Q11.8 12.3 11.5 12.3Q10.8 12.3 10.3 12.3Q9.8 12.4 9.5 12.5Q9.2 12.6 9 13Q8.9 13.3 8.9 13.9Q8.8 14.5 8.8 15.4Q8.8 16.1 8.8 16.7Q8.9 17.3 9 17.6Q9.1 17.9 9.3 18.1Q9.5 18.3 9.8 18.4Q10.1 18.5 10.6 18.5Q10.7 18.5 10.9 18.5Q11 18.5 11.2 18.4Q11.4 18.4 11.5 18.4V16.5H10.3V14.4H14.3V20.4Q13.7 20.5 13 20.6Q12.4 20.6 11.7 20.7Q11 20.7 10.5 20.7Z",
  EC12: "M6 20.6V12.7L4.5 13.3V11.2L6.6 10.1H8.4V20.6ZM9.6 20.6V19.2Q9.6 18.3 9.6 17.6Q9.7 16.9 9.8 16.5Q9.9 16.1 10.1 15.8Q10.3 15.5 10.8 15.3L12.4 14.4Q12.7 14.2 12.8 14.1Q13 14 13.1 13.7Q13.1 13.5 13.1 13.1Q13.1 12.6 13 12.4Q13 12.1 12.7 12Q12.4 12 11.9 12Q11.6 12 11.3 12Q11 12 10.6 12Q10.2 12.1 9.7 12.1V10.3Q10.1 10.2 10.6 10.1Q11.1 10.1 11.6 10Q12.1 10 12.5 10Q13.3 10 13.9 10.1Q14.5 10.3 14.8 10.6Q15.2 10.9 15.4 11.5Q15.5 12.1 15.5 12.9Q15.5 13.9 15.4 14.4Q15.3 15 15 15.3Q14.7 15.7 14.2 15.9L12.5 16.8Q12.3 16.9 12.2 17Q12 17.1 12 17.4Q12 17.6 12 18V18.6H15.5V20.6Z",
  WW: "M4.8 20.6 2.8 10.1H5.8L7 17.1H7.1L8.5 10.1H11.6L13 17.1H13.2L14.2 10.1H17.2L15.2 20.6H11.3L10.1 14.7H9.9L8.7 20.6Z",
  "1.5M": "M5.5 20.6V13.6L4.4 14.1V12.4L5.9 11.6H7.3V20.6ZM8.5 20.6V18.9H10.3V20.6ZM13.3 20.7Q13 20.7 12.7 20.7Q12.3 20.6 12 20.6Q11.6 20.5 11.3 20.5V19Q11.6 19.1 11.9 19.1Q12.1 19.1 12.3 19.1Q12.5 19.1 12.7 19.1Q13.1 19.1 13.3 19.1Q13.5 19 13.7 18.9Q13.8 18.8 13.8 18.5Q13.8 18.2 13.8 17.8Q13.8 17.3 13.8 17.1Q13.8 16.8 13.7 16.7Q13.5 16.5 13.3 16.5Q13.1 16.4 12.7 16.4Q12.5 16.4 12.3 16.5Q12.1 16.5 11.8 16.5Q11.6 16.5 11.4 16.5V11.6H15.3V13.2H13V14.9Q13.1 14.9 13.3 14.9Q13.4 14.9 13.5 14.9Q13.7 14.9 13.8 14.9Q14.4 14.9 14.7 15Q15.1 15.2 15.3 15.6Q15.5 15.9 15.5 16.4Q15.6 16.9 15.6 17.6Q15.6 18.5 15.5 19.1Q15.4 19.7 15.2 20Q14.9 20.4 14.4 20.5Q14 20.7 13.3 20.7Z",
};
/** The drawing of a class's icon, in a box of 24 by 24. Fill it with fill-rule evenodd. A class with no mark gets a plain sail. */
export const classSail = (code) => `M1 23V1c13 1 21 9 22 22z${CLASS_MARKS[code] ?? ""}`;
/** What a club has until it chooses. The same as the defaults in the database. */
export const DEFAULTS = { theme: "harbour", appearance: "dark", font: "kedebideri", spacing: "compact", icons: "filled", home_layout: "a", brand_colour: "#0f3550", accent_colour: "#5eead4", home_sections: ["events", "results", "membership"], pages: ["events", "join", "about"] };

const hex = (c, or) => (/^#[0-9a-f]{6}$/i.test(c ?? "") ? c.toLowerCase() : or);
const known = (list, v, or) => (list.some(([k]) => k === v) ? v : or);
const knownAll = (list, v, or) => (Array.isArray(v) ? [...new Set(v)].filter((x) => list.some(([k]) => k === x)) : or);
/** A club's settings with anything missing or unknown filled in. */
export const settings = (s) => ({ theme: known(THEMES, s?.theme, DEFAULTS.theme), appearance: known(APPEARANCES, s?.appearance, DEFAULTS.appearance), font: known(FONTS, s?.font, DEFAULTS.font), spacing: known(SPACINGS, s?.spacing, DEFAULTS.spacing), icons: known(ICON_STYLES, s?.icons, DEFAULTS.icons), home_layout: known(LAYOUTS, s?.home_layout, DEFAULTS.home_layout),
  brand_colour: hex(s?.brand_colour, DEFAULTS.brand_colour), accent_colour: hex(s?.accent_colour, DEFAULTS.accent_colour), home_sections: knownAll(SECTIONS, s?.home_sections, DEFAULTS.home_sections), pages: knownAll(PAGES, s?.pages, DEFAULTS.pages) });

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
