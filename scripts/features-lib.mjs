// The page of features as words: what a journey says, set as HTML. No file is read here (scripts/features-page.mjs does).

export const escape = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
/** A title without the spec's numbers at its end; what it quotes from the screen is set as the screen's own words. */
export const words = (title) =>
  escape(title.replace(/ \[[A-Z]{2,5}-\d{2}(?:, [A-Z]{2,5}-\d{2})*\]$/, "")).replace(/(?<![\w])'([^']+)'(?!\w)/g, '<b class="ui">$1</b>');
export const clock = (ms) => `${Math.floor(ms / 60000)}:${String(Math.floor(ms / 1000) % 60).padStart(2, "0")}`;
export const plain = (title) => title.replace(/ \[[^\]]*\]$/, "");

/** The journeys, if all of them passed: there is no page of a build that fails. */
export function passed(journeys) {
  const bad = journeys.filter((j) => !j.passed || j.steps.some((s) => !s.passed));
  if (journeys.length === 0 || bad.length > 0) throw new Error(journeys.length === 0 ? "no journey was run" : `did not pass: ${bad.map((j) => j.name).join(", ")}`);
  return journeys;
}

/** `figure`: what stands for a picture of a step; nothing when there is none. */
function section(journey, index, figure) {
  const step = (s, i) => {
    const shots = (s.checkpoints ?? []).map((c) => figure(journey, s, c, index === 0 && i < 4)).filter(Boolean);
    const pictures = shots.join("");
    return `<li class="${shots.length > 0 ? `seen n${shots.length}` : "told"}">${pictures ? `<div class="shots">${pictures}</div>` : ""}<p><time>${clock(s.startMs)}</time>${words(s.title)}</p></li>`;
  };
  return `<section id="${journey.name}">
<header><h2>${words(journey.title)}</h2><p>${words(journey.story)}</p></header>
<ol>${journey.steps.map(step).join("\n")}</ol>
</section>`;
}

export function page(journeys, run, figure) {
  const steps = journeys.reduce((n, j) => n + j.steps.length, 0);
  const seconds = journeys.reduce((n, j) => n + j.seconds, 0);
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>MailVault features</title>
<meta name="claude:search" content="An illustrated tour of MailVault, a private mail app for iPhone, iPad and Mac: reading and tidying mail, working offline, writing, searching, junk and invitations. Each feature is shown with screenshots that the app's own tests took on made-up mail, in the order they happened. Also: feature guide, product tour, user journeys.">
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Bricolage+Grotesque:wght@500;700&amp;family=Public+Sans:wght@400;600&amp;display=swap">
<style>
/* A run of the app laid out as it happened: each journey a row of screens, each step under its own with the time it began. */
:root {
  --ground: #f1f4f9; --surface: #ffffff; --ink: #1a2340; --muted: #566180; --line: #d3daea; --accent: #2b57d6;
  --display: "Bricolage Grotesque", "Avenir Next", "Segoe UI", sans-serif; --body: "Public Sans", -apple-system, "Segoe UI", sans-serif;
  color-scheme: light;
}
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) {
  --ground: #10162b; --surface: #1a2242; --ink: #e8ecf8; --muted: #a1acce; --line: #2d3763; --accent: #94aeff; color-scheme: dark; } }
:root[data-theme="dark"] { --ground: #10162b; --surface: #1a2242; --ink: #e8ecf8; --muted: #a1acce; --line: #2d3763; --accent: #94aeff; color-scheme: dark; }
* { box-sizing: border-box; }
body { margin: 0; background: var(--ground); color: var(--ink); font: 17px/1.5 var(--body); }
main, .top { max-width: 1240px; margin: 0 auto; padding: 0 clamp(16px, 4vw, 48px); }
.top { padding-block: clamp(40px, 8vw, 88px) 32px; }
h1, h2 { font-family: var(--display); text-wrap: balance; letter-spacing: -0.015em; line-height: 1.08; margin: 0; }
h1 { font-size: clamp(2.3rem, 6vw, 4rem); font-weight: 700; max-width: 15ch; }
.top > p { max-width: 62ch; margin: 20px 0 0; font-size: 1.12rem; }
.run { color: var(--muted); font-size: 0.95rem !important; font-variant-numeric: tabular-nums; }
nav { display: flex; flex-wrap: wrap; gap: 8px 22px; margin-top: 28px; }
a { color: var(--accent); text-underline-offset: 0.2em; text-decoration-thickness: 1px; }
section { border-top: 1px solid var(--line); padding: clamp(36px, 6vw, 64px) 0; scroll-margin-top: 12px; }
h2 { font-size: clamp(1.6rem, 3.4vw, 2.3rem); font-weight: 700; }
section > header p { max-width: 64ch; color: var(--muted); margin: 12px 0 0; }
ol { list-style: none; margin: 32px 0 0; padding: 0; display: grid; grid-template-columns: repeat(auto-fill, minmax(min(100%, 232px), 1fr)); gap: 36px 28px; }
li { min-width: 0; }
li p { margin: 14px 0 0; font-size: 0.97rem; }
li.n2 { grid-column: span 2; }
li.told { align-self: start; border-top: 3px solid var(--accent); }
time { display: block; color: var(--muted); font-size: 0.82rem; font-variant-numeric: tabular-nums; }
.ui { font-weight: 600; }
.shots { display: flex; gap: 14px; }
.shot { all: unset; cursor: zoom-in; display: block; flex: 1; min-width: 0; border: 1px solid var(--line); border-radius: 22px; overflow: hidden; background: var(--surface); }
.shot.pad { border-radius: 12px; }
.shot:focus-visible, a:focus-visible, dialog button:focus-visible { outline: 3px solid var(--accent); outline-offset: 3px; }
.shot img { display: block; width: 100%; height: auto; }
section:has(.pad) ol { grid-template-columns: repeat(auto-fit, minmax(min(100%, 330px), 1fr)); }
dialog { border: 0; padding: 0; background: none; max-width: 96vw; max-height: 96dvh; }
dialog::backdrop { background: rgb(8 12 28 / 0.82); }
dialog img { display: block; max-width: 94vw; max-height: 88dvh; width: auto; height: auto; border-radius: 18px; }
dialog button { display: block; margin: 12px auto 0; font: 600 1rem var(--body); color: #fff; background: none; border: 1px solid #ffffff80; border-radius: 99px; padding: 8px 20px; cursor: pointer; }
footer { border-top: 1px solid var(--line); color: var(--muted); padding: 28px 0 56px; max-width: 64ch; font-size: 0.95rem; }
@media (max-width: 520px) { ol { grid-template-columns: 1fr 1fr; gap: 28px 14px; } li.told { grid-column: span 2; } li p { font-size: 0.9rem; } section:has(.pad) ol { grid-template-columns: 1fr; } section:has(.pad) li.told { grid-column: auto; } .shot { border-radius: 16px; } }
</style>
</head>
<body>
<div class="top">
<h1>Mail that only you can open</h1>
<p>MailVault keeps all your mail in one place and locks it before it is stored, so the server that holds it cannot read it. Your iPhone, iPad and Mac can. This is what it does, shown by the app itself.</p>
<p class="run">${journeys.length} journeys, ${steps} steps, all passed in ${Math.round(seconds / 60)} minutes of use. ${escape(run)}</p>
<nav aria-label="Journeys">${journeys.map((j) => `<a href="#${j.name}">${escape(j.title)}</a>`).join("")}</nav>
</div>
<main>
${journeys.map((j, i) => section(j, i, figure)).join("\n")}
<footer>Every picture was taken while the app was tested, with a vault made for that run. Alex and all of the mail are made up. The time over each step is when it began.</footer>
</main>
<dialog id="large" aria-label="The screen, larger"><img alt=""><button type="button">Close</button></dialog>
<script>
const large = document.getElementById("large"), picture = large.querySelector("img");
document.addEventListener("click", (e) => {
  const shot = e.target.closest(".shot");
  if (shot) { const i = shot.querySelector("img"); picture.src = i.src; picture.alt = i.alt; large.showModal(); }
  else if (large.open) large.close();
});
</script>
</body>
</html>
`;
}
