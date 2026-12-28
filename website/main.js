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
let dots = [];
function showStats(st) {
  // Oldest first; each commit lifts the line by one. When there are more than GitHub sends at once, the line starts at the beginning and joins the ones we have.
  const log = [...st.log].sort((a, b) => a[1] < b[1] ? -1 : 1), all = st.commits, begin = Date.parse(all > log.length ? st.since : log[0][1]), span = Math.max(st.at - begin, 1);
  dots = log.map(([title, at], i) => ({ title, at, x: clamp((Date.parse(at) - begin) / span) * 100, y: 100 - (all - log.length + i + 1) / all * 100 }));
  const join = all > log.length ? `L${dots[0].x} ${dots[0].y}` : "", line = `M0 100${join}${dots.map((d) => `H${d.x}V${d.y}`).join("")}H100`;
  $(".gh-commits").textContent = all === 1 ? "1 commit" : `${num(all)} commits`; $(".gh-line path").setAttribute("d", line);
  $("#commits").textContent = num(all); $("#since").textContent = `${all === 1 ? "commit" : "commits"} since ${day(begin)}`;
  $("#starsBox").hidden = !st.stars; $("#stars").textContent = num(st.stars || 0);
  $("#plot").innerHTML = `<svg viewBox="0 0 100 100" preserveAspectRatio="none"><defs><linearGradient id="gfill" x2="0" y2="1"><stop stop-color="#C9DBF2"/><stop offset="1" stop-color="#C9DBF2" stop-opacity=".15"/></linearGradient></defs><path class="area" d="${line}V100Z"/><path d="${line}"/></svg>`
    + dots.map((d, i) => i === dots.length - 1 || dots.length <= 40 ? `<i data-i="${i}" class="${i === dots.length - 1 ? "new" : ""}" style="--x:${d.x};--y:${d.y}"></i>` : "").join("");
  $("#tip").hidden = true;
  $("#days").innerHTML = `<span>${day(begin)}</span><span>${new Date(st.at).toDateString() === new Date().toDateString() ? "Today" : day(st.at)}</span>`;
  $("#log").replaceChildren(...log.slice(-4).reverse().map(([title, at, sha]) => {
    const li = document.createElement("li"), a = document.createElement(sha ? "a" : "div"), b = document.createElement("b"), t = document.createElement("time");
    if (sha) { a.href = `https://github.com/${REPO}/commit/${sha}`; a.target = "_blank"; a.rel = "noopener"; }
    b.textContent = title; t.textContent = ago(at); t.dateTime = at; a.append(b, t); li.append(a); return li;
  }));
  const state = $("#ghState"); state.classList.toggle("live", !!st.live); state.textContent = st.live ? "Live from GitHub" : `Counted on ${day(st.at)}`;
}
// Pointing anywhere on the graph names the nearest commit.
$("#graph").addEventListener("pointermove", (e) => {
  const r = $("#plot").getBoundingClientRect(), px = (d) => Math.hypot(d.x / 100 * r.width - e.clientX + r.left, d.y / 100 * r.height - e.clientY + r.top), d = dots.reduce((a, b) => px(b) < px(a) ? b : a, dots[0]), tip = $("#tip"); if (!d) return;
  tip.hidden = false; tip.style.setProperty("--x", d.x); tip.style.setProperty("--y", d.y); $("span", tip).textContent = d.title; $("time", tip).textContent = new Date(d.at).toLocaleString("en-GB", { day: "numeric", month: "long", hour: "2-digit", minute: "2-digit" });
  $$("i", $("#plot")).forEach((i) => i.classList.toggle("on", dots[i.dataset.i] === d));
});
$("#graph").addEventListener("pointerleave", () => { $("#tip").hidden = true; $$("i.on", $("#plot")).forEach((i) => i.classList.remove("on")); });
async function fetchStats(repo = REPO) {
  const api = async (path) => { const r = await fetch(`https://api.github.com/repos/${repo}${path}`, { headers: { accept: "application/vnd.github+json" } }); if (!r.ok) throw r.status; return r; };
  const [info, one, recent] = await Promise.all([api("").then((r) => r.json()), api("/commits?per_page=1"), api("/commits?per_page=100").then((r) => r.json())]);
  const pages = +(one.headers.get("link")?.match(/[?&]page=(\d+)>; rel="last"/)?.[1] || 0);
  return { live: true, at: Date.now(), commits: Math.max(pages, recent.length), stars: info.stargazers_count, since: info.created_at, log: recent.map((c) => [c.commit.message.split("\n")[0], c.commit.committer.date, c.sha]) };
}
let got = 0;
async function live() {
  if (document.hidden || Date.now() - got < EVERY) return;
  got = Date.now();
  try { const st = await fetchStats(); showStats(st); try { localStorage.fastyStats = JSON.stringify(st); } catch {} } catch { /* offline or over GitHub's hourly limit: what is on the page stays */ }
}
let kept; try { kept = JSON.parse(localStorage.fastyStats); } catch {}
if (kept?.live && kept.log && Date.now() - kept.at < 864e5) { showStats(kept); if (Date.now() - kept.at < EVERY) got = kept.at; } else if (window.FASTY_STATS) showStats(FASTY_STATS);
live(); setInterval(live, 30e3); document.addEventListener("visibilitychange", live);
new IntersectionObserver((es, o) => es.forEach((e) => { if (e.isIntersecting) { e.target.classList.add("in"); o.disconnect(); } }), { threshold: .3 }).observe($("#graph"));

/* ---- Hero: Fasty watches the pointer, hears a request, answers ---- */
const hero = $(".hero"), big = $("#heroBolt"), bub = $("#heroSay");
const LINES = [["“Send the November update to our investors.”", "Sent to all 14.", "done"], ["“What’s on my calendar tomorrow?”", "Two things. The first is at 11:30.", "ready"], ["“What did we spend on software last month?”", "$5,214, mostly hosting.", "ready"], ["“Turn this message into a ticket.”", "Filed, with the steps.", "done"]];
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
const ride = $("#ride"), stage = $("#stage"), phone = matchMedia("(max-width:640px)"); let riding = false, P = 0, act2 = false; // riding: the two sections share one laptop; P: how far it has travelled; act2: the third section's windows are up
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
  if (!demoOn()) { running = false; return; }
  T += Math.min(.1, (now - then) / 1000); then = now; if (T >= CH[4]) T = 0;
  render(T); requestAnimationFrame(tick);
}
const demoOn = () => seen && !held && !document.hidden && (!riding || P < .3);
const go = () => { if (!running && demoOn()) { running = true; then = performance.now(); requestAnimationFrame(tick); } };
const hold = (v) => { held = v; go(); };
steps.forEach((b, i) => b.addEventListener("click", () => { T = calm ? [7, 24.8, 26, 46][i] : CH[i] + .01; render(T); if (!calm) hold(false); }));
new IntersectionObserver((es) => es.forEach((e) => { seen = e.isIntersecting; go(); }), { threshold: .35 }).observe($("#mb .lid"));
document.addEventListener("visibilitychange", go);
let fitted = 0;
const fit = () => { const w = $(".screen").clientWidth; if (w === fitted) return; fitted = w; desk.style.setProperty("--z", w / desk.offsetWidth); };
new ResizeObserver(fit).observe($(".screen")); fit(); hold(calm); render(calm ? 24.8 : 0);

/* ---- What it does: four jobs, one after another, for as long as you look ---- */
const how = $("#how"), layers = $$("#layers li"), jobs = $$(".job"), mdesk = $("#mdesk"), TURN = 7.5; let job = -1, jt = 0, jthen = 0, jseen = false, jrun = false;
let hp = $("#hPuck"), hsay = $("#hSay"), happ = $("#hApp");
const room = () => { const b = $("#macs"), w = b.clientWidth, h = b.clientHeight, base = phone.matches ? 600 : 1000, z = phone.matches ? w / base : Math.max(Math.min(w / base, h / 850), w / 1240); return { w, h, z, x: (w / z - base) / 2 }; };
const fitHow = () => { const { w, h, z, x } = room(); mdesk.style.setProperty("--z", z); $("#jobs").style.setProperty("--x", `${x}px`); mdesk.style.setProperty("--x", `${x}px`); mdesk.style.width = `${w / z}px`; mdesk.style.height = `${h / z}px`; };
new ResizeObserver(fitHow).observe($("#macs"));
function showJob(n, t) {
  if (n !== job) { job = n; layers.forEach((l, i) => l.classList.toggle("cur", i === n)); jobs.forEach((w, i) => { w.classList.toggle("cur", i === n); w.classList.toggle("past", i === (n + jobs.length - 1) % jobs.length); }); put(happ, jobs[n].dataset.app); }
  layers[n].style.setProperty("--v", clamp(t / TURN));
  const busy = t < 2.9; put(hsay, busy ? jobs[n].dataset.do : jobs[n].dataset.say); hp.dataset.ring = busy ? "work" : ""; mood($(".bolt", hp), busy ? "working" : "done");
}
function turn(now) {
  if (!jobsOn()) { jrun = false; return; }
  jt += Math.min(.1, (now - jthen) / 1000); jthen = now; let n = job; if (jt >= TURN) { jt = 0; n = (job + 1) % jobs.length; }
  showJob(n, jt); requestAnimationFrame(turn);
}
const jobsOn = () => jseen && !document.hidden && (!riding || act2);
const goHow = () => { if (!calm && !jrun && jobsOn()) { jrun = true; jthen = performance.now(); requestAnimationFrame(turn); } };
new IntersectionObserver((es) => { jseen = es.at(-1).isIntersecting; goHow(); }, { threshold: .3 }).observe($(".mac"));
document.addEventListener("visibilitychange", goHow);
layers.forEach((l, i) => l.firstChild.addEventListener("click", () => { jt = calm ? TURN : 0; showJob(i, jt); }));
showJob(0, calm ? TURN : 0);

/* ---- The ride: scrolling carries the laptop from the middle of section two to its place in section three. It always faces front and keeps its shape: it only moves, and grows evenly.
   Both places are measured from the page. With Reduce Motion, or on a very low window, each section keeps its own picture. ---- */
const mb = $("#mb"), scr = $("#mb .screen"), wins = $("#wins"), tall = matchMedia("(min-height:600px)"), jobBox = $("#jobs"), dock = $("#dock"), mdeskIsland = $(".island", mdesk);
const REST = .06, MOVE = 1.2, STAY = .3, ease = (k) => k * k * k * (k * (k * 6 - 15) + 10), part = (p, a, b) => clamp((p - a) / (b - a));
let way = null, shown = -1, goal = 0, lastNow = 0, gliding = false;
const rideTop = () => ride.getBoundingClientRect().top + scrollY, stops = { demo: () => rideTop(), how: () => rideTop() + Math.ceil(way.H * (REST + MOVE)) + 2 };
function measure() {
  const on = !calm && tall.matches;
  if (on !== riding || !way) {
    riding = on; ride.classList.toggle("on", on); act2 = false;
    if (on) { $("#desk").insertBefore(jobBox, $("#dock")); [hp, hsay, happ] = [puck, say, $("#mApp")]; jobs.forEach((w) => w.classList.remove("cur", "past")); }
    else { mdeskIsland.after(jobBox); [hp, hsay, happ] = [$("#hPuck"), $("#hSay"), $("#hApp")]; [mb, wins, dock].forEach((e) => { e.style.transform = e.style.opacity = ""; }); $$(".step, .how-text").forEach((e) => { e.style.cssText = ""; }); job = -1; showJob(0, jt); }
  }
  $(".how").style.setProperty("--from", `${$(".steps.l").offsetLeft}px`); // section three's words start a little further in than section two's
  if (!on) { way = {}; fitHow(); return; }
  mb.style.transform = "none"; fitted = 0; fit(); fitHow();
  const at = (e) => { const r = e.getBoundingClientRect(), s = stage.getBoundingClientRect(); return { x: r.left - s.left, y: r.top - s.top, w: r.width, h: r.height }; };
  const m = at(mb), a = at(scr), b = at($("#macs")), H = stage.clientHeight, W = stage.clientWidth, za = a.w / desk.offsetWidth, base = phone.matches ? 600 : 1000;
  // It ends in the page's lower right corner: the screen runs off both edges, so its base is not in the picture.
  const under = b.x < W / 4, s = a.y + a.h - m.y, first = under ? b.y - (a.y - m.y) : m.y, edge = H + 6; // under: the words stand above the laptop, not beside it. s: from its top to the end of the screen. first: the highest it may stand
  const z = Math.max(Math.min(za * (edge - first) / s, b.w / (phone.matches ? 520 : 860)), b.w / (phone.matches ? base : 1240)), k = z / za, top = Math.max(first, edge - s * k);
  const f = Math.min(1, (desk.offsetHeight - 216) / 660, phone.matches ? 1 : b.w / z / base); // section three's windows, fitted to what shows of the screen
  way = { H, k, x: b.x - m.x - k * (a.x - m.x), y: top - m.y };
  jobBox.style.setProperty("--x", `${(b.w / z - base * f) / 2}px`); jobBox.style.setProperty("--f", f);
  ride.style.setProperty("--len", `${Math.round(H * (1 + REST + MOVE + STAY))}px`);
  goal = P = where(); shown = -1; pose(P);
}
const where = () => clamp((scrollY - rideTop() - way.H * REST) / (way.H * MOVE));
function pose(p) {
  if (p === shown) return; shown = p;
  const w = way, e = ease(p), k = 1 + (w.k - 1) * e, on = p > 0 && p < 1;
  ride.classList.toggle("moving", on);
  mb.style.transform = p ? `translate(${w.x * e}px,${w.y * e}px) scale(${k})` : "none";
const away = part(p, .3, .55); dock.style.transform = away ? `translate(-50%, ${110 * away}px)` : ""; // the Dock hides, as it does on a Mac, and leaves its room to the windows
  const out = part(p, .2, .48), text = part(p, .58, .88), gone = part(p, .02, .26);
  wins.style.opacity = 1 - out; wins.style.transform = out ? `scale(${1 - .05 * out})` : "";
  steps.forEach((b, i) => { b.style.opacity = 1 - gone; b.style.transform = gone ? `translateX(${(i < 2 ? -1 : 1) * 48 * gone}px)` : ""; b.style.visibility = gone === 1 ? "hidden" : ""; });
  const ht = $(".how-text"), te = 1 - (1 - text) ** 3; ht.style.opacity = te; ht.style.transform = text < 1 ? `translateY(${(1 - te) * 44}px)` : ""; ht.style.visibility = text ? "" : "hidden";
  if (!act2 && p >= .3 && (say.textContent || puck.dataset.ring)) { say.className = "say"; put(say, ""); puck.dataset.ring = ""; mood(pb, "ready"); }
  if (!act2 && p > .56) { act2 = true; jt = 0; job = -1; say.className = "say one show"; showJob(0, 0); goHow(); }
  else if (act2 && p < .5) { act2 = false; job = -1; jobs.forEach((j) => j.classList.remove("cur", "past")); say.className = "say"; put(say, ""); puck.dataset.ring = ""; mood(pb, "ready"); }
  if (p < .3) { if (!running) render(T); go(); }
}
function glide(now) {
  const dt = Math.min(64, now - lastNow || 16); lastNow = now; P += (goal - P) * (1 - Math.exp(-dt / 85)); if (Math.abs(goal - P) < .0006) P = goal;
  pose(P); if (P !== goal) requestAnimationFrame(glide); else gliding = false;
}
addEventListener("scroll", () => { if (!riding) return; goal = where(); if (goal !== P && !gliding) { gliding = true; lastNow = performance.now(); requestAnimationFrame(glide); } }, { passive: true });
const start = () => { measure(); if (riding && stops[location.hash.slice(1)]) { scrollTo(0, stops[location.hash.slice(1)]()); goal = P = where(); pose(P); } };
new ResizeObserver(() => measure()).observe(stage); start(); document.fonts?.ready.then(measure); addEventListener("load", start);


/* ---- Scroll ---- */
const get = $("#get"), nav = $("#nav"), tabs = $$("nav a", nav).map((a) => [a, $(a.hash)]); let queued = false;
let lastY = scrollY, still = 0;
addEventListener("scroll", () => {
  const y = Math.max(0, scrollY), by = y - lastY; clearTimeout(still); still = setTimeout(() => nav.classList.remove("away"), 650);
  if (y < 80 || by < -4) nav.classList.remove("away"); else if (by > 4) nav.classList.add("away"); else return;
  lastY = y;
}, { passive: true });
function frame() {
  queued = false; nav.classList.toggle("ruled", scrollY > 24);
  if (!calm) { hero.style.setProperty("--s", clamp(scrollY / innerHeight).toFixed(4)); const g = get.getBoundingClientRect(); get.style.setProperty("--g", clamp((innerHeight - g.top) / (innerHeight * .9)).toFixed(3)); }
  const mid = innerHeight * .4; tabs.forEach(([a, sec]) => { const own = !riding || !stops[sec.id], r = (own ? sec : ride).getBoundingClientRect(); a.toggleAttribute("aria-current", r.top <= mid && r.bottom > mid && (own || (sec.id === "how") === (where() > .5))); });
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
  travel(() => Math.round(riding && stops[sec.id] ? stops[sec.id]() : sec.getBoundingClientRect().top + scrollY - up)); sec.tabIndex = -1; sec.focus({ preventScroll: true });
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
