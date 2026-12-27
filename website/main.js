/* Fasty website behaviour: theme, speaking lines (B), product demo. No dependencies. */
(() => {
  "use strict";

  const root = document.documentElement;
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  const $ = (sel, el = document) => el.querySelector(sel);
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  /* ---------- Theme: system → light → dark ---------- */
  const themeBtn = $("#theme");
  const ORDER = ["system", "light", "dark"];
  const LABEL = { system: "Theme: system", light: "Theme: light", dark: "Theme: dark" };
  function setTheme(t) {
    root.dataset.theme = t;
    themeBtn.setAttribute("aria-label", LABEL[t] + ". Change theme");
    themeBtn.title = LABEL[t];
    try { t === "system" ? localStorage.removeItem("fasty-theme") : localStorage.setItem("fasty-theme", t); } catch (e) {}
  }
  setTheme(root.dataset.theme || "system");
  themeBtn.addEventListener("click", () => setTheme(ORDER[(ORDER.indexOf(root.dataset.theme) + 1) % ORDER.length]));

  /* ---------- Header border once scrolled ---------- */
  const nav = $(".nav");
  const onScroll = () => nav.classList.toggle("scrolled", window.scrollY > 8);
  window.addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  /* ---------- Gentle reveal of sections ---------- */
  const revealables = document.querySelectorAll(".sec h2, .steps li, .points, .keys, .split .col, .install, .sec .sub, .reqs");
  if ("IntersectionObserver" in window && !reduceMotion.matches) {
    revealables.forEach((el) => el.classList.add("reveal"));
    const io = new IntersectionObserver((entries) => {
      entries.forEach((e) => { if (e.isIntersecting) { e.target.classList.add("in"); io.unobserve(e.target); } });
    }, { rootMargin: "0px 0px -8% 0px" });
    revealables.forEach((el) => io.observe(el));
  }

  /* ---------- Speaking lines (option B): four lines follow the voice, a beat apart ---------- */
  class Speaker {
    constructor(svg) {
      this.svg = svg;
      this.sparks = [...svg.querySelectorAll(".spark")];
      this.delay = [0, 4, 2, 6];          // frames: each line a beat behind the last
      this.gain = [1, 0.86, 0.94, 0.8];
      this.level = 0;
      this.target = 0;
      this.history = new Array(12).fill(0);
      this.speaking = false;
      this.raf = 0;
      this.syllableTimer = 0;
    }
    start() {
      this.speaking = true;
      this.svg.classList.add("is-speaking");
      if (reduceMotion.matches) { this.sparks.forEach((s) => { s.style.opacity = "1"; s.style.transform = "scale(1)"; }); return; }
      this.nextSyllable();
      if (!this.raf) this.loop();
    }
    stop() {
      this.speaking = false;
      this.svg.classList.remove("is-speaking");
      clearTimeout(this.syllableTimer);
      this.target = 0;
      if (reduceMotion.matches) this.sparks.forEach((s) => { s.style.opacity = "0"; s.style.transform = "scale(0.15)"; });
    }
    // A word boundary from a real voice: restart the rhythm on the word.
    kick() { if (this.speaking) { clearTimeout(this.syllableTimer); this.nextSyllable(true); } }
    // Speech-like loudness: syllables, short gaps, the odd pause.
    nextSyllable(onWord = false) {
      if (!this.speaking) return;
      const r = Math.random();
      let amp, dur;
      if (onWord || r < 0.62) { amp = 0.55 + Math.random() * 0.45; dur = 90 + Math.random() * 110; }
      else if (r < 0.9) { amp = 0.22; dur = 40 + Math.random() * 50; }
      else { amp = 0.06; dur = 170 + Math.random() * 120; }
      this.target = amp;
      this.syllableTimer = setTimeout(() => this.nextSyllable(), dur);
    }
    loop() {
      const k = this.target > this.level ? 0.38 : 0.14;   // quick rise, slower fall
      this.level += (this.target - this.level) * k;
      this.history.push(this.level);
      this.history.shift();
      const n = this.history.length - 1;
      this.sparks.forEach((s, i) => {
        const l = this.history[n - this.delay[i]] * this.gain[i];
        s.style.opacity = Math.min(1, l * 1.25).toFixed(3);
        s.style.transform = `scale(${(0.18 + 0.86 * l).toFixed(3)})`;
      });
      const quiet = !this.speaking && this.history.every((v) => v < 0.01);
      if (quiet) { this.raf = 0; this.sparks.forEach((s) => { s.style.opacity = "0"; }); return; }
      this.raf = requestAnimationFrame(() => this.loop());
    }
    // Speak for a while without audio (used for the intro and the demo).
    async play(ms) { this.start(); await sleep(ms); this.stop(); }
  }

  /* ---------- Hero: speak once on arrival, and "Hear Fasty" ---------- */
  const heroSvg = $("#heroMark svg");
  const hero = new Speaker(heroSvg);
  const hearBtn = $("#hear");
  const hearStatus = $("#hearStatus");
  const LINE = "Hi, I'm Fasty. Say it, and it's done.";
  let utter = null;

  if (!reduceMotion.matches) setTimeout(() => hero.play(1700), 700);

  function hearDone() {
    hero.stop();
    utter = null;
    hearBtn.setAttribute("aria-pressed", "false");
    hearBtn.querySelector("span").textContent = "Hear Fasty";
    setTimeout(() => { if (!utter) hearStatus.textContent = ""; }, 1800);
  }
  hearBtn.setAttribute("aria-pressed", "false");
  hearBtn.addEventListener("click", () => {
    if (utter) { window.speechSynthesis && speechSynthesis.cancel(); hearDone(); return; }
    hearStatus.textContent = "“" + LINE + "”";
    hearBtn.setAttribute("aria-pressed", "true");
    hearBtn.querySelector("span").textContent = "Stop";
    if (!("speechSynthesis" in window)) {          // no voice: show the line and the motion anyway
      utter = {};
      hero.play(2200).then(hearDone);
      return;
    }
    const u = new SpeechSynthesisUtterance(LINE);
    utter = u;
    let started = false;
    u.rate = 1.02;
    u.onstart = () => { started = true; hero.start(); };
    u.onboundary = () => hero.kick();
    const fallback = () => { utter = {}; hero.play(2200).then(hearDone); };   // no audio: still show the line and the motion
    u.onend = u.onerror = (e) => {
      if (utter !== u) return;
      if (!started && !(e && (e.error === "canceled" || e.error === "interrupted"))) fallback();
      else hearDone();
    };
    speechSynthesis.cancel();
    speechSynthesis.speak(u);
    // Some browsers never fire onstart (no voices installed): fall back to motion only.
    setTimeout(() => { if (utter === u && !started) { speechSynthesis.cancel(); fallback(); } }, 1500);
  });

  /* ---------- Product demo: Fasty sends an email ---------- */
  const screen = $("#demo");
  const island = $(".island", screen);
  const islState = $("#islState");
  const islText = $("#islText");
  const ring = $("#ring");
  const ringLabel = $("#ringLabel");
  const mail = $(".mail", screen);
  const fTo = $("#fTo"), fSub = $("#fSub"), fAtt = $("#fAtt"), fSend = $("#fSend");
  const toggle = $("#demoToggle");
  const islSpeaker = new Speaker($(".isl-mark", screen));

  let instant = false;       // true when drawing a still frame (reduced motion)
  let runId = 0;
  let paused = false;
  let visible = false;

  const wait = async (ms, id) => {
    if (instant) return;
    let left = ms;
    while (left > 0) {
      await sleep(Math.min(left, 100));
      if (id !== runId) throw new Error("stopped");
      if (!paused && visible) left -= 100;
    }
  };
  async function type(el, text, id, speed = 32) {
    if (instant) { el.textContent = text; return; }
    el.textContent = "";
    for (const ch of text) { el.textContent += ch; await wait(speed, id); }
  }
  function state(html) { islState.innerHTML = html; }
  function point(el, label) {
    const s = screen.getBoundingClientRect(), r = el.getBoundingClientRect();
    const pad = 6;
    Object.assign(ring.style, { left: r.left - s.left - pad + "px", top: r.top - s.top - pad + "px", width: r.width + pad * 2 + "px", height: r.height + pad * 2 + "px" });
    ringLabel.textContent = label;
    ring.classList.add("on");
  }
  function reset() {
    fTo.textContent = ""; fSub.textContent = ""; fAtt.classList.remove("on");
    mail.classList.remove("sent"); fSend.classList.remove("pressed"); fSend.textContent = "Send";
    ring.classList.remove("on"); island.classList.remove("open"); islText.textContent = "";
    state("Ready");
  }
  const work = (n) => `Working <span class="prog">${n} of 4</span>`;

  async function run(id) {
    reset();
    await wait(900, id);
    state("Listening"); island.classList.add("open");
    await type(islText, "Send Martha the deck from Downloads.", id, 34);
    await wait(500, id);
    state("Thinking"); await wait(700, id);
    island.classList.remove("open");
    state(work(1)); point(fTo.parentElement, "type · To");
    await wait(450, id); await type(fTo, "Martha Sharma", id, 45); await wait(350, id);
    state(work(2)); point(fSub.parentElement, "type · Subject");
    await wait(450, id); await type(fSub, "The deck", id, 50); await wait(350, id);
    state(work(3)); point($(".mail-body", screen), "attach · Deck.pdf");
    await wait(500, id); fAtt.classList.add("on"); await wait(700, id);
    state(work(4)); point(fSend, "click · Send");
    if (instant) return;                       // the still frame stops on the last step
    await wait(900, id); fSend.classList.add("pressed"); await wait(160, id);
    ring.classList.remove("on"); mail.classList.add("sent"); fSend.classList.remove("pressed"); fSend.textContent = "Sent ✓";
    state("Done"); islText.textContent = "Sent. Martha has the deck."; island.classList.add("open");
    islSpeaker.start(); await wait(1900, id); islSpeaker.stop();
    await wait(1800, id);
  }
  async function loop() {
    const id = ++runId;
    try { for (;;) await run(id); } catch (e) { /* a newer run took over */ }
  }
  function setPaused(p) {
    paused = p;
    screen.classList.toggle("paused", p);
    toggle.setAttribute("aria-label", p ? "Play the demo" : "Pause the demo");
    if (p) islSpeaker.stop();
  }
  toggle.addEventListener("click", () => {
    if (instant) { instant = false; setPaused(false); loop(); return; }
    setPaused(!paused);
  });

  if (reduceMotion.matches) {
    // No autoplay: show a still frame of Fasty about to click Send. Play is one click away.
    instant = true; visible = true; setPaused(true);
    requestAnimationFrame(() => run(++runId));
  } else {
    visible = true;
    loop();
  }
  if ("IntersectionObserver" in window) {
    new IntersectionObserver(([e]) => { visible = e.isIntersecting; }, { threshold: 0.25 }).observe(screen);
  }
  // Keep the ring on its target if the layout changes.
  window.addEventListener("resize", () => { ring.classList.remove("on"); });
})();
