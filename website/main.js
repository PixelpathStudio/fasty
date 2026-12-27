// Fasty website. No libraries, nothing loaded from other sites.
const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));

/* ---- Fasty, from brand/fasty.svg and brand/moods ---- */
const BODY = "M158 24 H206 Q182 62 168 96 H208 Q162 160 118 216 Q126 170 140 132 H96 Q124 72 158 24 Z";
const TILT = { ready: 0, listening: -4, thinking: -3, working: 10, asking: 0, driving: -9, done: 4 };
const cap = (x1, x2, y, h = 18) => [x1, x2].map((x) => `<rect x="${x}" y="${y}" width="9" height="${h}" rx="4.5"/>`).join("");
const EYES = {
  ready: cap(143, 163, 54), listening: cap(143, 163, 50), thinking: cap(139, 159, 50), working: cap(149, 169, 56), driving: cap(138, 158, 60),
  asking: '<rect x="143" y="57" width="9" height="15" rx="4.5"/><rect x="163" y="49" width="9" height="22" rx="4.5"/>',
  done: '<path d="M141 64Q147.5 55 154 64M161 64Q167.5 55 174 64" fill="none" stroke-width="3.6" stroke-linecap="round"/>',
};
const line = 'fill="none" stroke="#8E939C" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"';
const SIGNALS = {
  listening: `<path d="M224 56A16 16 0 0 1 224 88" ${line}/><path d="M238 44A30 30 0 0 1 238 100" ${line} opacity=".55"/>`,
  thinking: '<g class="on" fill="#8E939C"><circle cx="214" cy="48" r="4"/><circle cx="229" cy="35" r="5"/><circle cx="246" cy="21" r="6.5"/></g>',
  working: '<g class="on speed" fill="none" stroke="url(#gSpeed)" stroke-width="5" stroke-linecap="round"><path d="M28 104H72"/><path d="M40 128H80"/><path d="M54 152H88"/></g>',
  asking: '<path d="M226 42Q226 30 237 30Q248 30 248 41Q248 49 237 52V58" fill="none" stroke="#F0661A" stroke-width="4" stroke-linecap="round"/><circle cx="237" cy="68" r="3.2" fill="#F0661A"/>',
  driving: '<path d="M42 140V182L52 173L59 189L66 186L59 170H72Z" fill="#fff" stroke="#16181D" stroke-width="2.6" stroke-linejoin="round"/>',
  done: `<path d="M224 50L234 61L252 38" ${line}/>`,
};
const SPARKS = ["M222 30L238 16", "M236 64L258 58", "M78 182L60 196", "M70 146L48 150"];
function draw(el) {
  const dark = el.classList.contains("dark"), flat = dark || el.closest(".logo"), eye = dark ? "#111214" : flat ? "#fff" : "#E9EBEF";
  const fill = dark ? "#fff" : flat ? "#16181D" : "url(#gBody)";
  el.innerHTML = `<svg viewBox="${flat && !("echo" in el.dataset) ? "51 19 202 202" : "38 6 228 228"}" aria-hidden="true">
    ${"echo" in el.dataset ? `<path d="${BODY}" transform="translate(-16 8)" fill="url(#gFlash)" stroke="url(#gFlash)" stroke-width="10" stroke-linejoin="round" opacity=".9"/>` : ""}
    <g class="sp" fill="none">${"sparks" in el.dataset ? SPARKS.map((d) => `<path pathLength="1" d="${d}"/>`).join("") : ""}</g>
    <g class="sg">${flat ? "" : Object.entries(SIGNALS).map(([m, s]) => `<g data-m="${m}">${s}</g>`).join("")}</g>
    <g class="bd">${flat ? "" : `<path d="${BODY}" fill="none" stroke="url(#gRim)" stroke-width="13" stroke-linejoin="round"/>`}
      <path d="${BODY}" fill="${fill}" stroke="${fill}" stroke-width="${flat ? 12 : 10}" stroke-linejoin="round"/>
      ${flat ? "" : '<path d="M150 42Q128 70 116 100" stroke="#D3D7DE" stroke-opacity=".4" stroke-width="4" stroke-linecap="round" fill="none"/>'}
      <g class="ey" fill="${eye}" stroke="none"><g ${flat ? 'transform="translate(157 63) scale(1.45) translate(-157 -63)" class="on"' : 'class="on"'}>${Object.entries(EYES).map(([m, s]) => `<g data-m="${m}" ${m === "done" ? `stroke="${eye}"` : ""}>${s}</g>`).join("")}</g></g></g></svg>`;
  mood(el, el.dataset.mood || "ready");
}
function mood(el, m) {
  if (el.dataset.now === m) return;
  el.dataset.now = m; el.style.setProperty("--tilt", (TILT[m] || 0) + "deg");
  $$("[data-m]", el).forEach((g) => { g.classList.toggle("on", g.dataset.m === m); g.classList.toggle("blink", g.dataset.m === m && m !== "done" && !!g.closest(".ey")); });
}
$$(".bolt").forEach(draw);

/* ---- GitHub numbers, written by update-stats.py ---- */
const st = window.FASTY_STATS;
if (st) {
  const n = (v) => v.toLocaleString("en-GB"), max = Math.max(...st.days.map((d) => d[1]), 1);
  $(".gh-commits").textContent = `${n(st.commits)} commits`; $(".gh-word").hidden = true;
  $(".gh-bars").innerHTML = st.days.slice(-10).map((d) => `<i style="height:${Math.max(12, d[1] / max * 100)}%"></i>`).join("");
  if (st.stars) { const s = $(".gh-stars"); s.hidden = false; s.textContent = `★ ${n(st.stars)}`; $("#starsBox").hidden = false; $("#stars").textContent = n(st.stars); }
  $("#commits").textContent = n(st.commits);
  $("#since").textContent = "since " + new Date(st.since + "T12:00").toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric" });
  $("#bars").innerHTML = st.days.map((d, i) => `<i style="--h:${Math.max(.03, d[1] / max)};--i:${i}" title="${d[0]}: ${d[1]} commits"></i>`).join("");
  new IntersectionObserver((es, o) => es.forEach((e) => { if (e.isIntersecting) { e.target.classList.add("in"); o.disconnect(); } }), { threshold: .3 }).observe($("#bars"));
}

/* ---- Hero: Fasty watches the pointer, hears a request, answers ---- */
const hero = $(".hero"), big = $("#heroBolt"), you = $("#heroYou"), it = $("#heroIt");
const LINES = [["“Send Martha the deck.”", "Shall I send it?", "asking"], ["“What’s on my calendar tomorrow?”", "Let me look.", "working"], ["“Total my last three invoices.”", "On it.", "working"], ["“Put these notes in a table.”", "Done.", "done"]];
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
let voice = 0, talking = false;
function sparks(t) {
  if (!voice) return;
  $$(".sp path", big).forEach((p, i) => p.style.setProperty("--v", clamp(voice * (.45 + .55 * Math.sin(t / 85 - i * 1.1) * Math.sin(t / 210 + i)))));
  requestAnimationFrame(sparks);
}
const speakOn = () => { voice = 1; requestAnimationFrame(sparks); };
const speakOff = () => { voice = 0; $$(".sp path", big).forEach((p) => p.style.setProperty("--v", 0)); };
async function chat() {
  for (let i = 0; ; i = (i + 1) % LINES.length) {
    while (talking || document.hidden || scrollY > innerHeight) await wait(500);
    const [q, a, m] = LINES[i];
    it.classList.remove("show"); you.textContent = q; you.classList.add("show"); mood(big, "listening"); await wait(1900);
    if (talking) continue;
    mood(big, m); it.textContent = a; it.classList.add("show"); speakOn(); await wait(1100); if (!talking) speakOff(); await wait(1700);
    if (talking) continue;
    you.classList.remove("show"); it.classList.remove("show"); mood(big, "ready"); await wait(1300);
  }
}
if (calm) { you.textContent = LINES[0][0]; it.textContent = LINES[0][1]; you.classList.add("show"); it.classList.add("show"); mood(big, "asking"); } else setTimeout(chat, 900);
big.addEventListener("click", () => {
  const text = "Hi, I’m Fasty. Say what you want done.";
  talking = true; you.classList.remove("show"); it.textContent = text; it.classList.add("show"); $("#heroLive").textContent = text; mood(big, "ready"); speakOn();
  const end = () => { if (!talking) return; talking = false; speakOff(); setTimeout(() => it.classList.remove("show"), 900); };
  if ("speechSynthesis" in window) { speechSynthesis.cancel(); const u = new SpeechSynthesisUtterance(text); u.lang = "en-GB"; u.onend = u.onerror = end; speechSynthesis.speak(u); setTimeout(end, 6000); } else setTimeout(end, 2600);
});
if (!calm) addEventListener("pointermove", (e) => {
  hero.style.setProperty("--mx", (e.clientX / innerWidth * 2 - 1).toFixed(3)); hero.style.setProperty("--my", (e.clientY / innerHeight * 2 - 1).toFixed(3));
  const r = big.getBoundingClientRect(), dx = e.clientX - (r.left + r.width / 2), dy = e.clientY - (r.top + r.height * .25), d = Math.hypot(dx, dy) || 1, k = Math.min(1, d / 260);
  $(".ey", big).style.transform = `translate(${(dx / d * 5 * k).toFixed(1)}px,${(dy / d * 5 * k).toFixed(1)}px)`;
}, { passive: true });

/* ---- Demo: the scroll plays one request ---- */
const demo = $("#demo"), mac = $("#mac"), say = $("#macSay"), puck = $(".puck", mac), pb = $(".bolt", puck), beats = $$("#beats li"), dots = $$("#dots i");
const REQUEST = "“Send Martha the deck from Downloads.”", STEPS = [["listening", "hear"], ["thinking", "work"], ["working", "work"], ["asking", "ask"], ["done", ""]];
const typed = (s, k) => s.slice(0, Math.round(s.length * clamp(k)));
let last = "";
function playDemo(p) {
  const x = Math.min(4.999, p * 5), s = Math.floor(x), k = x - s;
  $(".panel", demo).style.setProperty("--p", p.toFixed(4));
  beats.forEach((b, i) => { b.classList.toggle("on", i === s); b.classList.toggle("past", i < s); }); dots.forEach((d, i) => d.classList.toggle("on", i === s));
  mac.dataset.step = s; mood(pb, STEPS[s][0]); puck.dataset.ring = STEPS[s][1];
  const w = s > 2 ? 1 : s < 2 ? 0 : k;
  $("#mTo").textContent = typed("Martha", w / .22); $("#mSub").textContent = typed("Deck", (w - .27) / .15);
  $("#mBody").textContent = typed("Hi Martha, here’s the deck.", (w - .45) / .25); $("#mAtt").classList.toggle("show", w > .8);
  const aim = s === 2 ? (w < .25 ? 0 : w < .45 ? 1 : 2) : s === 3 ? 3 : -1;
  $$("[data-t]", mac).forEach((e, i) => e.classList.toggle("aim", i === aim));
  const t = s === 0 ? typed(REQUEST, k * 1.5 + .12) : s === 1 ? "Reading Mail" : s === 2 ? (w > .72 ? "Attaching Deck.pdf" : "Writing to Martha") : s === 3 ? 'Send this to Martha?<span class="q"><i>Send</i><i>Not yet</i></span>' : "Sent to Martha.";
  if (t !== last) say.innerHTML = last = t;
}

/* ---- How it works: pull the layers apart ---- */
const how = $("#how"), scene = $("#scene"), layers = $$("#layers li");
function playHow(p) {
  const e = clamp((p - .08) / .72); scene.style.setProperty("--e", e.toFixed(4));
  const at = e < .3 ? 2 : e < .68 ? 1 : 0;
  layers.forEach((l, i) => { l.classList.toggle("on", i >= at); l.classList.toggle("cur", i === at); });
}

/* ---- Scroll ---- */
const progress = (el) => { const r = el.getBoundingClientRect(); return clamp(-r.top / (r.height - innerHeight)); };
const get = $("#get"), nav = $("#nav"); let queued = false;
function frame() {
  queued = false; nav.classList.toggle("solid", scrollY > 24);
  if (!calm) { hero.style.setProperty("--s", clamp(scrollY / innerHeight).toFixed(4)); const g = get.getBoundingClientRect(); get.style.setProperty("--g", clamp((innerHeight - g.top) / (innerHeight * .9)).toFixed(3)); }
  playDemo(progress(demo)); playHow(progress(how));
}
const ask = () => { if (!queued) { queued = true; requestAnimationFrame(frame); } };
addEventListener("scroll", ask, { passive: true }); addEventListener("resize", ask); frame();

/* ---- Control: your pointer pauses Fasty, and it waits for your word ---- */
const ROWS = [["Vendor", "Date", "Amount"], ["Northline", "2 Dec", "£420.00"], ["Pine & Co", "9 Dec", "£86.50"], ["Lumen Ltd", "16 Dec", "£214.00"], ["Total", "", "£720.50"]];
const cells = $("#cells"), box = $("#try"), tb = $("#tryBolt"), tsay = $("#trySay"); let at = calm ? 99 : 4;
cells.innerHTML = ROWS.flatMap((r, y) => r.map((v, x) => `<span class="${y ? "" : "h"} ${x === 2 ? "n" : ""} ${y === 4 ? "t" : ""}" data-v="${v}">${y ? "" : v}</span>`)).join("");
const cs = $$("span", cells), work = cs.map((c, i) => i).filter((i) => i > 2 && cs[i].dataset.v);
function paint() { work.forEach((c, i) => { cs[c].textContent = i < at ? cs[c].dataset.v : ""; cs[c].classList.toggle("aim", i === at); }); }
paint();
const paused = () => box.dataset.paused === "true";
setInterval(() => {
  if (calm || paused() || document.hidden) return;
  if (++at === work.length) { mood(tb, "done"); tsay.textContent = "£720.50 in total."; }
  if (at > work.length + 4) { at = 0; mood(tb, "working"); tsay.textContent = "Adding up your invoices"; }
  paint();
}, 620);
const pause = (e) => { if (paused() || at >= work.length || e.target.closest("#tryGo")) return; box.dataset.paused = "true"; mood(tb, "driving"); tsay.textContent = "You’re driving. Say what’s next."; };
box.addEventListener("pointermove", pause); box.addEventListener("pointerdown", pause);
let grace = 0;
$("#tryGo").addEventListener("click", () => { box.dataset.paused = "false"; mood(tb, "working"); tsay.textContent = "Adding up your invoices"; box.removeEventListener("pointermove", pause); clearTimeout(grace); grace = setTimeout(() => box.addEventListener("pointermove", pause), 1800); });
