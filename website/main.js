// Fasty website. No libraries. The only other site it talks to is GitHub's public API, for the live numbers.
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
    ${"echo" in el.dataset ? `<g class="ec"><path d="${BODY}" transform="translate(-16 8)" fill="url(#gFlash)" stroke="url(#gFlash)" stroke-width="10" stroke-linejoin="round" opacity=".9"/></g>` : ""}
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

/* ---- GitHub: live from its public API every five minutes. Until they arrive, the numbers in stats.js ---- */
const REPO = "PixelpathStudio/fasty", EVERY = 5 * 60e3, num = (v) => v.toLocaleString("en-GB");
const day = (d) => new Date(d).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric" });
const ago = (d) => { const m = Math.max(0, (Date.now() - new Date(d)) / 6e4), f = new Intl.RelativeTimeFormat("en-GB", { numeric: "auto" }); return m < 60 ? f.format(-Math.round(m), "minute") : m < 1440 ? f.format(-Math.round(m / 60), "hour") : f.format(-Math.round(m / 1440), "day"); };
function showStats(st) {
  const max = Math.max(...st.days.map((d) => d[1]), 1);
  $(".gh-commits").textContent = st.commits === 1 ? "1 commit" : `${num(st.commits)} commits`;
  $(".gh-bars").innerHTML = st.days.slice(-10).map((d) => `<i style="height:${Math.max(12, d[1] / max * 100)}%"></i>`).join("");
  $("#commits").textContent = num(st.commits); $("#since").textContent = `commits since ${day(st.since)}`;
  $("#starsBox").hidden = !st.stars; $("#stars").textContent = num(st.stars || 0);
  $("#bars").innerHTML = st.days.map((d, i) => `<i style="--h:${Math.max(.03, d[1] / max)};--i:${i}" title="${day(d[0])}: ${d[1]} commits"></i>`).join("");
  $("#days").innerHTML = `<span>${day(st.days[0][0])}</span><span>${day(st.days.at(-1)[0])}</span>`;
  const state = $("#ghState"); state.classList.toggle("live", !!st.live);
  state.textContent = st.live ? "Live from GitHub" : `Counted on ${day(st.days.at(-1)[0])}`;
  $("#latest").hidden = !st.last; if (st.last) { $("#latest span").textContent = st.last[0]; $("#latest time").textContent = ago(st.last[1]); }
}
async function fetchStats(repo = REPO) {
  const api = async (path) => { const r = await fetch(`https://api.github.com/repos/${repo}${path}`, { headers: { accept: "application/vnd.github+json" } }); if (!r.ok) throw r.status; return r; };
  const from = new Date(Date.now() - 29 * 864e5).toISOString().slice(0, 10);
  const [info, one, recent] = await Promise.all([api("").then((r) => r.json()), api("/commits?per_page=1"), api(`/commits?per_page=100&since=${from}T00:00:00Z`).then((r) => r.json())]);
  const pages = +(one.headers.get("link")?.match(/[?&]page=(\d+)>; rel="last"/)?.[1] || 0), newest = (await one.json())[0], count = {};
  recent.forEach((c) => { const d = c.commit.committer.date.slice(0, 10); count[d] = (count[d] || 0) + 1; });
  const oldest = recent.length === 100 ? recent.at(-1).commit.committer.date.slice(0, 10) : from, days = [];
  for (let t = Date.parse(oldest); t <= Date.now(); t += 864e5) { const d = new Date(t).toISOString().slice(0, 10); days.push([d, count[d] || 0]); }
  return { live: true, repo, at: Date.now(), commits: pages || 1, stars: info.stargazers_count, since: info.created_at, days, last: [newest.commit.message.split("\n")[0], newest.commit.committer.date] };
}
let got = 0;
async function live() {
  if (document.hidden || Date.now() - got < EVERY) return;
  got = Date.now();
  try { const st = await fetchStats(); showStats(st); try { localStorage.fastyStats = JSON.stringify(st); } catch {} } catch { /* offline or over GitHub's hourly limit: what is on the page stays */ }
}
let kept; try { kept = JSON.parse(localStorage.fastyStats); } catch {}
if (kept?.live && Date.now() - kept.at < 864e5) { showStats(kept); if (Date.now() - kept.at < EVERY) got = kept.at; } else if (window.FASTY_STATS) showStats(FASTY_STATS);
live(); setInterval(live, 30e3); document.addEventListener("visibilitychange", live);
new IntersectionObserver((es, o) => es.forEach((e) => { if (e.isIntersecting) { e.target.classList.add("in"); o.disconnect(); } }), { threshold: .3 }).observe($("#bars"));

/* ---- Hero: Fasty watches the pointer, hears a request, answers ---- */
const hero = $(".hero"), big = $("#heroBolt"), bub = $("#heroSay");
const LINES = [["“Send the November update to our investors.”", "Sent to all 14.", "done"], ["“What’s on my calendar tomorrow?”", "Two things. The first is at 11:30.", "ready"], ["“What did we spend on software last month?”", "$5,214, mostly hosting.", "ready"], ["“Turn this email into a ticket.”", "Filed, with the steps.", "done"]];
const speech = (text, mine) => { bub.textContent = text; bub.classList.toggle("it", mine); bub.classList.add("show"); }, hush = () => bub.classList.remove("show");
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
    speech(q, false); mood(big, "listening"); await wait(2300);
    if (talking) continue;
    hush(); mood(big, "working"); await wait(700);
    if (talking) continue;
    speech(a, true); mood(big, m); speakOn(); await wait(1100); if (!talking) speakOff(); await wait(1500);
    if (talking) continue;
    hush(); mood(big, "ready"); await wait(1100);
  }
}
if (calm) speech(LINES[0][0], false); else setTimeout(chat, 900);
big.addEventListener("click", () => {
  const text = "Hi, I’m Fasty. Say what you want done.";
  talking = true; speech(text, true); $("#heroLive").textContent = text; mood(big, "ready"); speakOn();
  const end = () => { if (!talking) return; talking = false; speakOff(); setTimeout(hush, 900); };
  if ("speechSynthesis" in window) { speechSynthesis.cancel(); const u = new SpeechSynthesisUtterance(text); u.lang = "en-GB"; u.onend = u.onerror = end; speechSynthesis.speak(u); setTimeout(end, 6000); } else setTimeout(end, 2600);
});
if (!calm) addEventListener("pointermove", (e) => {
  hero.style.setProperty("--mx", (e.clientX / innerWidth * 2 - 1).toFixed(3)); hero.style.setProperty("--my", (e.clientY / innerHeight * 2 - 1).toFixed(3));
  const r = big.getBoundingClientRect(), dx = e.clientX - (r.left + r.width / 2), dy = e.clientY - (r.top + r.height * .25), d = Math.hypot(dx, dy) || 1, k = Math.min(1, d / 260);
  $(".ey", big).style.transform = `translate(${(dx / d * 5 * k).toFixed(1)}px,${(dy / d * 5 * k).toFixed(1)}px)`;
}, { passive: true });

/* ---- Demo: a timeline that plays by itself. Everything on screen follows from the second `T`, so it can jump and loop ---- */
const demo = $("#demo"), desk = $("#desk"), say = $("#say"), puck = $("#puck"), pb = $(".bolt", puck), cur = $("#cur"), steps = $$(".step");
const CH = [0, 8.6, 25.2, 31.6, 48];
const you = (from, to, text) => ({ from, to, text, you: true, mood: "listening", ring: "hear" });
const act = (from, text, mood = "working", ring = "work") => ({ from, text, mood, ring });
const rest = (from) => ({ from, text: "", mood: "ready", ring: "" });
const SAY = [
  rest(0), you(.5, 3.9, "Block two hours tomorrow morning for the investor deck"), act(4.1, "Adding it to Friday"), act(5.7, "Done. Friday, 9 to 11, before the lawyers.", "done", ""), rest(8.2),
  you(9, 14.2, "Write the November investor update with the numbers from our dashboard, and attach the latest deck"), act(14.4, "Starting the email while the dashboard loads"), act(16.8, "Adding the numbers"), act(21.4, "Attaching the latest deck"), act(23.6, "Your update is ready.", "done", ""),
  { from: 25.2, text: 'Send this to all 14 investors?<span class="q"><i class="y">Send</i><i>Not yet</i></span>', mood: "asking", ring: "ask", card: true }, you(27.3, 28.2, "Yes, send it"), act(28.4, "Sending"), act(29.5, "Sent to all 14.", "done", ""), rest(31.3),
  you(32, 34.6, "Explain the liquidation preference in this term sheet"), act(34.8, "Marking it up"), rest(36.4), act(43.4, "If you sell for $20M, they get $8M, not $4M.", "done", ""), rest(47.6),
];
// [element, class, from, to]
const SHOW = [
  ["#wCal", "open", 1.5, 8.6], ["#block", "in", 4.3, 8.6], ["#block", "aim", 4.3, 5.6],
  ["#wWeb", "open", 11.8, 31.4], ["#load", "go", 12, 16.6], ["#page", "in", 16.6, 31.4], ["#wMail", "open", 9.9, 29.6], ["#wMail", "sent", 29.4, 31.4],
  ["#k1", "aim", 16.8, 17.9], ["#k2", "aim", 18.3, 19.4], ["#k3", "aim", 19.8, 20.8], ["#wFiles", "open", 21.3, 24.6], ["#f1", "aim", 22, 23.2], ["#f1", "pick", 22.4, 24.6], ["#mAtt", "in", 23.2, 31.4],
  ["#mSend", "aim", 25.4, 29.4], ["#mSend", "press", 29.05, 29.3],
  ["#wDoc", "open", 31.6, 48], ["#cv", "in", 34.9, 48], ["#cl", "frame", 35.6, 48], ["#hl1", "in", 36.4, 48], ["#w1", "in", 37.2, 48], ["#ar1", "in", 37.7, 48], ["#ar1h", "in", 38.1, 48], ["#hl2", "in", 38.9, 48], ["#w2", "in", 39.8, 48], ["#ar2", "in", 40.3, 48], ["#ar2h", "in", 40.7, 48], ["#sum", "in", 41.5, 48], ["#ci", "in", 42.7, 48],
  ["[data-app=cal]", "run", 1.4, 8.6], ["[data-app=mail]", "run", 9.8, 31.4], ["[data-app=web]", "run", 11.7, 31.4], ["[data-app=files]", "run", 21.2, 24.6],
];
const TYPE = [["#mTo", "Investors (14)", 12.4, .4], ["#mSub", "November update", 13, .5], ["#m0", "Hi all, a short update on November.", 14.6, 1.2], ["#m1", "Monthly revenue is $84,200, up 12%.", 17.3, .9], ["#m2", "We have 412 customers, 38 of them new.", 18.8, .9], ["#m3", "Runway is 17 months.", 20.3, .6]];
const APP = [[0, "Finder"], [1.5, "Calendar"], [8.6, "Finder"], [9.9, "Mail"], [11.8, "Browser"], [12.4, "Mail"], [21.3, "Finder"], [24.6, "Mail"], [29.6, "Browser"], [31.6, "Preview"]];
const CUR = [[0, "#wFiles"], [4, "#block"], [12.2, "#mTo"], [12.9, "#mSub"], [14.4, "#m0"], [16.7, "#k1"], [17.3, "#m1"], [18.2, "#k2"], [18.8, "#m2"], [19.7, "#k3"], [20.3, "#m3"], [21.8, "#f1"], [23, "#mAtt"], [25.3, "#mSend"], [35.4, "#hl1"], [38.7, "#hl2"], [41.3, "#sum"]];
const lastOf = (list, t, at = (c) => c[0]) => { let i = 0; while (i + 1 < list.length && at(list[i + 1]) <= t) i++; return i; };
const typed = (s, k) => s.slice(0, Math.round(s.length * clamp(k)));
const spot = (sel) => { const r = $(sel).getBoundingClientRect(), d = desk.getBoundingClientRect(), z = d.width / desk.offsetWidth || 1; return [(r.left - d.left + r.width * (sel === "#mSend" ? .6 : sel === "#sum" ? .9 : .34)) / z, (r.top - d.top + r.height * .6) / z]; };
const put = (e, html) => { if (e.shown !== html) { e.shown = html; e.innerHTML = html; } };
const SHOWN = SHOW.map(([s, c, a, b]) => [$(s), c, a, b]), TYPED = TYPE.map(([s, ...r]) => [$(s), ...r]);
function render(t) {
  const c = lastOf(CH.slice(0, 4), t, (v) => v);
  steps.forEach((b, i) => { b.classList.toggle("on", i === c); b.style.setProperty("--v", i === c ? clamp((t - CH[i]) / (CH[i + 1] - CH[i])) : 0); });
  const on = new Map(); SHOWN.forEach(([e, k, a, b]) => { const m = on.get(e) || on.set(e, {}).get(e); m[k] = m[k] || (t >= a && t < b); });
  on.forEach((m, e) => { for (const k in m) e.classList.toggle(k, m[k]); });
  TYPED.forEach(([e, text, from, d]) => put(e, typed(text, (t - from) / d)));
  const s = SAY[lastOf(SAY, t, (v) => v.from)];
  put(say, s.you ? typed(s.text, (t - s.from) / (s.to - s.from)) : s.text);
  say.classList.toggle("show", !!s.text && (!s.you || t > s.from + .08)); say.classList.toggle("you", !!s.you); say.classList.toggle("card", !!s.card);
  if (puck.dataset.ring !== s.ring) puck.dataset.ring = s.ring; mood(pb, s.mood);
  put($("#mApp"), APP[lastOf(APP, t)][1]);
  const i = lastOf(CUR, t), k = clamp((t - CUR[i][0]) / .5), e = k < .5 ? 2 * k * k : 1 - (2 - 2 * k) ** 2 / 2, [x1, y1] = spot(CUR[i][1]), [x0, y0] = i ? spot(CUR[i - 1][1]) : [x1, y1];
  cur.style.transform = `translate(${x0 + (x1 - x0) * e}px,${y0 + (y1 - y0) * e}px)`; 
}
let T = 0, then = 0, seen = false, held = calm, running = false;
function tick(now) {
  if (!seen || held || document.hidden) { running = false; return; }
  T += Math.min(.1, (now - then) / 1000); then = now; if (T >= CH[4]) T = 0;
  render(T); requestAnimationFrame(tick);
}
const go = () => { if (!running && seen && !held && !document.hidden) { running = true; then = performance.now(); requestAnimationFrame(tick); } };
const hold = (v) => { held = v; go(); };
steps.forEach((b, i) => b.addEventListener("click", () => { T = calm ? [7, 24.8, 26, 46][i] : CH[i] + .01; render(T); if (!calm) hold(false); }));
new IntersectionObserver((es) => es.forEach((e) => { seen = e.isIntersecting; go(); }), { threshold: .35 }).observe($("#mb"));
document.addEventListener("visibilitychange", go);
const fit = () => { const w = $(".screen").clientWidth; desk.style.setProperty("--z", w / desk.offsetWidth); };
new ResizeObserver(fit).observe($(".screen")); fit(); hold(calm); render(calm ? 24.8 : 0);

/* ---- What it does: four jobs, one after another, for as long as you look ---- */
const how = $("#how"), layers = $$("#layers li"), jobs = $$(".job"), mdesk = $("#mdesk"), hp = $("#hPuck"), TURN = 7.5; let job = -1, jt = 0, jthen = 0, jseen = false, jrun = false;
const fitHow = () => { const b = $("#macs"), w = b.clientWidth, h = b.clientHeight, phone = w < 640, base = phone ? 600 : 1000, z = phone ? w / base : Math.min(w / base, h / 850); mdesk.style.setProperty("--z", z); mdesk.style.setProperty("--x", `${(w / z - base) / 2}px`); mdesk.style.width = `${w / z}px`; mdesk.style.height = `${h / z}px`; };
new ResizeObserver(fitHow).observe($("#macs"));
function showJob(n, t) {
  if (n !== job) { job = n; layers.forEach((l, i) => l.classList.toggle("cur", i === n)); jobs.forEach((w, i) => { w.classList.toggle("cur", i === n); w.classList.toggle("past", i === (n + jobs.length - 1) % jobs.length); }); $("#hApp").textContent = jobs[n].dataset.app; }
  layers[n].style.setProperty("--v", clamp(t / TURN));
  const busy = t < 2.9; put($("#hSay"), busy ? jobs[n].dataset.do : jobs[n].dataset.say); hp.dataset.ring = busy ? "work" : ""; mood($(".bolt", hp), busy ? "working" : "done");
}
function turn(now) {
  if (!jseen || document.hidden) { jrun = false; return; }
  jt += Math.min(.1, (now - jthen) / 1000); jthen = now; let n = job; if (jt >= TURN) { jt = 0; n = (job + 1) % jobs.length; }
  showJob(n, jt); requestAnimationFrame(turn);
}
const goHow = () => { if (!calm && !jrun && jseen && !document.hidden) { jrun = true; jthen = performance.now(); requestAnimationFrame(turn); } };
new IntersectionObserver((es) => { jseen = es.at(-1).isIntersecting; goHow(); }, { threshold: .3 }).observe($(".mac"));
document.addEventListener("visibilitychange", goHow);
layers.forEach((l, i) => l.firstChild.addEventListener("click", () => { jt = calm ? TURN : 0; showJob(i, jt); }));
showJob(0, calm ? TURN : 0);

/* ---- Scroll ---- */
const get = $("#get"), nav = $("#nav"), tabs = $$("nav a", nav).map((a) => [a, $(a.hash)]); let queued = false;
function frame() {
  queued = false; nav.classList.toggle("ruled", scrollY > 24);
  if (!calm) { hero.style.setProperty("--s", clamp(scrollY / innerHeight).toFixed(4)); const g = get.getBoundingClientRect(); get.style.setProperty("--g", clamp((innerHeight - g.top) / (innerHeight * .9)).toFixed(3)); }
  const mid = innerHeight * .4; tabs.forEach(([a, sec]) => { const r = sec.getBoundingClientRect(); a.toggleAttribute("aria-current", r.top <= mid && r.bottom > mid); });
}
const ask = () => { if (!queued) { queued = true; requestAnimationFrame(frame); } };
addEventListener("scroll", ask, { passive: true }); addEventListener("resize", ask); frame();

/* ---- Links within the page. The browser's own smooth scroll can stall, so this one is ours ---- */
let trip = 0;
function travel(to) {
  const id = ++trip, from = scrollY, t0 = performance.now(), ms = clamp(Math.abs(to() - from) / 3, 350, 900);
  const step = (now) => { if (id !== trip) return; const k = clamp((now - t0) / ms), e = 1 - (1 - k) ** 3; scrollTo(0, from + (to() - from) * e); if (k < 1) requestAnimationFrame(step); };
  if (calm) scrollTo(0, to()); else requestAnimationFrame(step);
}
["wheel", "touchstart", "keydown"].forEach((e) => addEventListener(e, () => trip++, { passive: true }));
document.addEventListener("click", (e) => {
  const a = e.target.closest('a[href^="#"]:not(.skip)'), sec = a && $(a.hash); if (!sec || e.metaKey || e.ctrlKey) return;
  e.preventDefault(); history.pushState(null, "", a.hash);
  const up = { demo: 0, how: 0, top: 0, control: 0, privacy: 90, open: 0 }[sec.id] ?? 0;
  travel(() => Math.round(sec.getBoundingClientRect().top + scrollY - up)); sec.tabIndex = -1; sec.focus({ preventScroll: true });
});

/* ---- Control: your pointer pauses Fasty, and it waits for your word ---- */
const ROWS = [["Vendor", "Date", "Amount"], ["Northline", "2 Dec", "$420.00"], ["Pine & Co", "9 Dec", "$86.50"], ["Lumen Ltd", "16 Dec", "$214.00"], ["Total", "", "$720.50"]];
const MARK = { Northline: "#2456C9", "Pine & Co": "#2B8A3E", "Lumen Ltd": "#B4741B" };
const cells = $("#cells"), box = $("#try"), tb = $("#tryBolt"), tsay = $("#trySay"); let at = calm ? 99 : 4;
cells.innerHTML = ROWS.flatMap((r, y) => r.map((v, x) => `<span class="${y ? "" : "h"} ${x === 2 ? "n" : ""} ${y === 4 ? "t" : ""}" ${x === 0 && MARK[v] ? `data-l="${v[0]}" style="--a:${MARK[v]}"` : ""} data-v="${v}">${y ? "" : v}</span>`)).join("");
const cs = $$("span", cells), work = cs.map((c, i) => i).filter((i) => i > 2 && cs[i].dataset.v);
function paint() { work.forEach((c, i) => { cs[c].textContent = i < at ? cs[c].dataset.v : ""; cs[c].classList.toggle("aim", i === at); }); }
paint();
const paused = () => box.dataset.paused === "true";
setInterval(() => {
  if (calm || paused() || document.hidden) return;
  if (++at === work.length) { mood(tb, "done"); tsay.textContent = "$720.50 in total."; }
  if (at > work.length + 4) { at = 0; mood(tb, "working"); tsay.textContent = "Adding up your invoices"; }
  paint();
}, 620);
const pause = (e) => { if (paused() || at >= work.length || e.target.closest("#tryGo")) return; box.dataset.paused = "true"; mood(tb, "driving"); tsay.textContent = "You’re driving. Say what’s next."; };
box.addEventListener("pointermove", pause); box.addEventListener("pointerdown", pause);
let grace = 0;
$("#tryGo").addEventListener("click", () => { box.dataset.paused = "false"; mood(tb, "working"); tsay.textContent = "Adding up your invoices"; box.removeEventListener("pointermove", pause); clearTimeout(grace); grace = setTimeout(() => box.addEventListener("pointermove", pause), 1800); });
