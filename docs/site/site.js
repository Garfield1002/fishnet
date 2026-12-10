/* fishnet docs: interaction layer. No dependencies.
   Content lives in index.html, styles in site.css; this file only builds the
   data-driven diagrams and wires up navigation, popovers and viewers. */
(() => {
"use strict";
const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => Array.from(r.querySelectorAll(s));
const NS = "http://www.w3.org/2000/svg";
const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;
const esc = s => s.replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

function el(tag, attrs = {}, parent, text) {
  const n = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v !== undefined && v !== null) n.setAttribute(k, v);
  if (text !== undefined) n.textContent = text;
  if (parent) parent.appendChild(n);
  return n;
}
const MONO_CH = 6.75;               // average advance of JetBrains Mono at 11.5px
const chipW = (t, pad = 16) => Math.round(t.length * MONO_CH + pad);

/* ------------------------------------------------------------ syntax highlighting */
const TOKEN = /(\{\{[\s\S]*?\}\}|\{%[\s\S]*?%\})|((?:^|(?<=\s))#[^\n]*)|("(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')|(^[ \t]*-?[ \t]*[A-Za-z_][\w.\-]*:(?=\s|$))|\b(if|then|else|elif|fi|case|esac|in|exit|echo|printf|export|cd|for|do|done|while|return|set)\b|(\b\d+(?:\.\d+)?\b)/gm;
const CLS = [null, "tk-v", "tk-c", "tk-s", "tk-k", "tk-k", "tk-n"];
function highlight(code) {
  const lang = code.className || "";
  if (!/\b(yaml|jinja|sh|ini)\b/.test(lang)) return;
  const src = code.textContent;
  let out = "", last = 0;
  for (const m of src.matchAll(TOKEN)) {
    let g = 1; while (m[g] === undefined) g++;
    if (g === 5 && lang.includes("yaml")) continue;      // shell keywords only outside YAML
    if (g === 4 && !/yaml|jinja/.test(lang)) continue;   // keys only in YAML/Jinja
    out += esc(src.slice(last, m.index)) + `<span class="${CLS[g]}">${esc(m[0])}</span>`;
    last = m.index + m[0].length;
  }
  code.innerHTML = out + esc(src.slice(last));
}
$$("pre code").forEach(highlight);

/* ------------------------------------------------------------ copy buttons */
$$(".code .copy").forEach(b => b.addEventListener("click", async () => {
  const t = b.parentElement.querySelector("code").textContent;
  try { await navigator.clipboard.writeText(t); b.textContent = "copied"; }
  catch { b.textContent = "select + copy"; }
  setTimeout(() => (b.textContent = "copy"), 1600);
}));

/* ------------------------------------------------------------ component lookups */
function summaryOf(id) {
  const t = document.getElementById(id);
  if (!t) return null;
  const title = t.querySelector(".comp-head, h3, h2");
  const s = t.dataset.summary || (t.querySelector(".comp-lede, p") || {}).textContent || "";
  return { title: title ? title.textContent.replace(/#$/, "").trim() : id, text: s.trim() };
}
function go(id) {
  const t = document.getElementById(id);
  if (!t) return;
  history.pushState(null, "", "#" + id);
  t.scrollIntoView({ behavior: reduced ? "auto" : "smooth", block: "start" });
  t.classList.add("flash");
  setTimeout(() => t.classList.remove("flash"), 1400);
}

/* ------------------------------------------------------------ popovers */
const pop = $("#pop");
let popTimer;
function showPop(target, id) {
  const s = summaryOf(id);
  if (!s) return;
  pop.innerHTML = `<b>${esc(s.title)}</b>${esc(s.text)}<span class="m">#${esc(id)} · click to open</span>`;
  const r = target.getBoundingClientRect();
  pop.classList.add("show");
  const w = pop.offsetWidth, h = pop.offsetHeight;
  let x = r.left + scrollX + r.width / 2 - w / 2;
  x = Math.max(8 + scrollX, Math.min(x, scrollX + innerWidth - w - 8));
  let y = r.bottom + scrollY + 8;
  if (r.bottom + h + 16 > innerHeight) y = r.top + scrollY - h - 8;
  pop.style.left = x + "px"; pop.style.top = y + "px";
}
function hidePop() { pop.classList.remove("show"); }
function bindRef(node, id) {
  node.addEventListener("mouseenter", () => { clearTimeout(popTimer); popTimer = setTimeout(() => showPop(node, id), 180); });
  node.addEventListener("mouseleave", () => { clearTimeout(popTimer); hidePop(); });
  node.addEventListener("focus", () => showPop(node, id));
  node.addEventListener("blur", hidePop);
}
$$("a.cref").forEach(a => { const id = a.getAttribute("href").slice(1); if (document.getElementById(id)?.dataset.summary) bindRef(a, id); });
function wireRefs(root = document) {
  $$("[data-ref]", root).forEach(g => {
    const id = g.dataset.ref;
    if (g.dataset.bound) return; g.dataset.bound = 1;
    bindRef(g, id);
    g.addEventListener("click", e => { e.preventDefault(); hidePop(); closeDialogs(); go(id); });
    g.addEventListener("keydown", e => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); go(id); } });
  });
}

/* ------------------------------------------------------------ table of contents + position */
const chapters = $$("section.chapter");
const tocList = $("#toc-list");
chapters.forEach(sec => {
  const no = (sec.querySelector("h2 .no") || {}).textContent || "";
  const kicker = (sec.querySelector(".kicker") || {}).textContent || "";
  const li = document.createElement("li");
  li.innerHTML = `<a href="#${sec.id}"><span class="n">${esc(no)}</span><span>${esc(sec.dataset.title)}${kicker ? `<small>${esc(kicker)}</small>` : ""}</span></a>`;
  tocList.appendChild(li);
  const subs = sec.id === "components" ? $$("article.comp", sec) : (["mechanisms", "usage"].includes(sec.id) ? $$("h3[id]", sec) : []);
  subs.forEach(s => {
    const h = s.matches("h3") ? s : s.querySelector(".comp-head");
    const sl = document.createElement("li"); sl.className = "sub";
    sl.innerHTML = `<a href="#${s.id}">${esc(h.textContent.replace(/#$/, "").trim())}</a>`;
    tocList.appendChild(sl);
  });
});
const toc = $("#toc"), whereBtn = $("#where-btn"), where = $(".where"), prog = $(".progress");
let lastFocus = null;
function openToc() { lastFocus = document.activeElement; toc.classList.add("open"); document.body.style.overflow = "hidden"; ($("a", toc) || toc).focus(); }
function closeToc() { toc.classList.remove("open"); document.body.style.overflow = ""; if (lastFocus) lastFocus.focus(); }
whereBtn.addEventListener("click", openToc);
$(".close", toc).addEventListener("click", closeToc);
toc.addEventListener("click", e => { if (e.target.closest("a")) closeToc(); else if (e.target === toc) closeToc(); });
toc.addEventListener("keydown", e => {             // keep focus inside the open menu
  if (e.key !== "Tab") return;
  const f = $$("a, button", toc); const first = f[0], last = f[f.length - 1];
  if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
  else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
});
function onScroll() {
  const h = document.documentElement;
  prog.style.width = (100 * h.scrollTop / Math.max(1, h.scrollHeight - h.clientHeight)) + "%";
  let cur = null;
  for (const s of chapters) if (s.getBoundingClientRect().top < 120) cur = s;
  where.classList.toggle("show", scrollY > innerHeight * 0.6);
  $(".t", whereBtn).textContent = cur ? cur.dataset.title : "Contents";
  $(".n", whereBtn).textContent = cur ? "§" + ($(".no", cur) || {}).textContent : "§";
}
addEventListener("scroll", onScroll, { passive: true }); onScroll();

/* ------------------------------------------------------------ dialogs: lightbox and source viewer */
const lb = $("#lightbox"), sv = $("#srcview");
function closeDialogs() { [lb, sv].forEach(d => d.open && d.close()); }
$$("dialog [data-close]").forEach(b => b.addEventListener("click", () => b.closest("dialog").close()));
$$("dialog").forEach(d => d.addEventListener("click", e => { if (e.target === d) d.close(); }));
$$(".fig[data-zoom]").forEach(f => {
  const b = document.createElement("button");
  b.className = "zoom"; b.type = "button"; b.textContent = "enlarge ⤢";
  b.setAttribute("aria-label", "Enlarge figure");
  b.addEventListener("click", () => {
    const fig = f.closest("figure");
    const svg = f.querySelector("svg").cloneNode(true);
    svg.removeAttribute("id");
    $$("[id]", svg).forEach(n => n.removeAttribute("id"));
    $("#lb-body").replaceChildren(svg);
    $("#lb-title").textContent = (fig.querySelector(".fn") || {}).textContent || "figure";
    lb.showModal();
    wireRefs($("#lb-body"));
  });
  f.appendChild(b);
});

let SOURCES = {};
try { SOURCES = JSON.parse(($("#sources-data") || {}).textContent || "{}"); } catch { SOURCES = {}; }
function repoPath(href) {
  // Links are written relative to docs/site/ so they also work in a checkout.
  const u = new URL(href, "http://x/docs/site/");
  return u.pathname.replace(/^\//, "");
}
$$("a.src").forEach(a => {
  const p = repoPath(a.getAttribute("href"));
  a.title = p;
  if (!(p in SOURCES)) return;                    // unbuilt page: plain link to the file
  a.addEventListener("click", e => {
    e.preventDefault();
    $("#sv-title").textContent = p;
    const body = $("#sv-body");
    body.innerHTML = SOURCES[p].split("\n").map(l => `<span class="ln">${esc(l) || " "}</span>`).join("");
    sv.showModal();
    body.parentElement.scrollTop = 0;
  });
});

/* ------------------------------------------------------------ Fig. 2: layers */
(function layers() {
  const svg = $("#layers"); if (!svg) return;
  const entry = [
    ["make deploy", "deploy.yml", true], ["make check", "deploy.yml --check", true],
    ["make add-node", "add-node.yml", true], ["make verify", "verify.yml", false], ["make discover", "discover.yml", false]];
  const roles = [
    ["common", 1, "c-common", [["/etc/hosts block"], ["chrony if none"]]],
    ["firewall", 1, "c-firewall", [["table inet cluster_fw", "m-firewall"], ["cluster-firewall.service"]]],
    ["sssd", 2, "c-sssd", [["sssd.conf + TLS files", "m-sssd"]]],
    ["users", 3, "c-users", [["UID/GID checks only"]]],
    ["nfs_server", 4, "c-nfs-server", [["cluster.exports"], ["/projects /shared"], ["/shared/{logs,tmp}"]]],
    ["nfs_client", 5, "c-nfs-client", [["fstab NFS mounts"], ["empty-mountpoint guard"]]],
    ["munge", 6, "c-munge", [["munge.key 0400", "m-munge"]]],
    ["slurm", 6, "c-slurm", [["slurm.conf, cgroup.conf"], ["slurmctld | slurmd"], ["TMPDIR", "m-tmpdir"], ["user.slice", "m-budget"], ["cluster-*", "c-cli"]]],
    ["claude_integration", 6, "c-claude", [["managed SKILL.md"], ["managed CLAUDE.md"]]]];
  const top = 44, rowH = 44, xRole = 196, xArt = 372;
  el("text", { class: "hand", x: 8, y: 26 }, svg, "entry points");
  el("text", { class: "hand", x: xRole, y: 26 }, svg, "roles (play #)");
  el("text", { class: "hand", x: xArt, y: 26 }, svg, "what they leave on the hosts");
  // entry points
  entry.forEach(([m, pb, deploys], i) => {
    const y = top + i * 82;
    const g = el("g", { "data-ref": "c-playbooks", tabindex: 0, role: "link", "aria-label": m }, svg);
    el("rect", { class: "box" + (deploys ? " hub" : ""), x: 8, y, width: 150, height: 56, rx: 2 }, g);
    el("text", { class: "lbl s b", x: 18, y: y + 22 }, g, m);
    el("text", { class: "mono", x: 18, y: y + 42 }, g, pb);
    if (deploys) el("path", { class: "wire hub", d: `M158,${y + 28} C176,${y + 28} 170,${top + 4 * rowH} 186,${top + 4 * rowH}`, "marker-end": "url(#ah-hub)" }, svg);
  });
  el("path", { class: "wire hub", d: `M190,${top + 8} V${top + 8 * rowH + 28}` }, svg);
  const rows = [];
  roles.forEach(([name, play, id, arts], i) => {
    const y = top + i * rowH;
    const row = el("g", { class: "dimmable" }, svg);
    const g = el("g", { "data-ref": id, tabindex: 0, role: "link", "aria-label": `role ${name}` }, row);
    const w = chipW(name, 40);
    el("rect", { class: "box rough", x: xRole, y, width: w, height: 30, rx: 2 }, g);
    el("circle", { cx: xRole + 13, cy: y + 15, r: 9, class: "fill-hub", style: "stroke:var(--hub);stroke-width:1.2" }, g);
    el("text", { x: xRole + 13, y: y + 19.5, "text-anchor": "middle", class: "mono", style: "fill:var(--hub);font-weight:600" }, g, String(play));
    el("text", { class: "mono", x: xRole + 28, y: y + 19.5, style: "fill:var(--ink);font-size:12px" }, g, name);
    let x = xArt;
    el("path", { class: "wire m", d: `M${xRole + w},${y + 15} H${x - 4}`, "marker-end": "url(#ah-m)" }, row);
    arts.forEach(([t, ref]) => {
      const aw = chipW(t);
      const ag = el("g", ref ? { "data-ref": ref, tabindex: 0, role: "link", "aria-label": t } : {}, row);
      el("rect", { class: "box " + (ref ? "node" : ""), x, y: y + 3, width: aw, height: 24, rx: 2, style: ref ? "" : "stroke:var(--hair)" }, ag);
      el("text", { class: "mono", x: x + 8, y: y + 19, style: "fill:var(--ink)" }, ag, t);
      x += aw + 8;
    });
    rows.push(row);
    const on = () => rows.forEach(r => r.classList.toggle("dimmed", r !== row));
    const off = () => rows.forEach(r => r.classList.remove("dimmed"));
    row.addEventListener("mouseenter", on); row.addEventListener("mouseleave", off);
    row.addEventListener("focusin", on); row.addEventListener("focusout", off);
  });
  el("text", { class: "lbl s m", x: xArt, y: top + 9 * rowH + 18 }, svg, "chips with a blue outline open a mechanism section; plain chips are described in the role's entry");
})();

/* ------------------------------------------------------------ Fig. 3: sequence */
(function sequence() {
  const svg = $("#seq"); if (!svg) return;
  const lanes = [
    ["you / Claude", 70, "agent"], ["cluster-run", 235, "agent"], ["slurmctld", 415, "hub"],
    ["slurmd", 595, "node"], ["job cgroup", 765, "node"], ["/shared (NFS)", 925, "store"]];
  const L = Object.fromEntries(lanes.map(([n, x], i) => [i, x]));
  const steps = [
    [0, 1, "cluster-run --cpus 4 --mem 8G -- make -j4", "1 · ask", "You (or Claude) type a command, from a directory on shared storage.", "agent"],
    [1, 1, "validate: cwd shared · no local paths · node alive", "2 · validate locally", "Working directory under /home, /projects or /shared; no argument under /tmp, /scratch…; the partition has a responding node. Any failure: exit 125, nothing submitted.", "agent"],
    [1, 2, "execvp srun --cpus-per-task=4 --mem=8G --export=…", "3 · hand over to srun", "The wrapper replaces itself with srun. The environment is an allow-list plus OMP/MKL/OPENBLAS/NUMEXPR_NUM_THREADS=4.", "hub"],
    [2, 2, "cons_tres: lowest Weight with 4 CPUs + 8G free", "4 · schedule", "select/cons_tres with CR_Core_Memory counts cores and memory, after each node's CoreSpecCount and MemSpecLimit reservations.", "hub"],
    [2, 3, "launch request (MUNGE-signed)", "5 · launch", "slurmctld contacts slurmd on the chosen desktop (6818). Both sides verify the MUNGE credential with the shared key.", "node"],
    [3, 4, "cgroup v2: cpuset 4 · memory.max 8G · no swap", "6 · confine", "slurmd creates the job's cgroup: allowed CPUs, a hard memory limit and AllowedSwapSpace=0. Exceeding memory means an OOM kill, not swapping.", "node"],
    [4, 4, "TaskProlog → TMPDIR=/scratch/job/<id>", "7 · private scratch", "As the user: create /scratch/job/<id> 0700, verify ownership, export TMPDIR. Fast local disk, private to this job.", "node"],
    [4, 5, "cd $PWD · read sources · write results", "8 · run on shared files", "The command runs in the same path it was submitted from, now an NFS mount of reef. Results land where you expect them.", "store"],
    [4, 1, "stdout / stderr stream back (srun ports 60001–63000)", "9 · stream output", "srun on the submit host relays the task's output live. With --pty you get a terminal.", "node"],
    [3, 3, "Epilog: rm -rf /scratch/job/<id>", "10 · clean up", "As root, after the job: the job id is validated as numeric, then its scratch directory is removed on the local filesystem only.", "node"],
    [1, 0, "exit code of make (125 = never ran)", "11 · answer", "The exit status is the remote command's. A script or an agent can trust it the same way it would trust a local run.", "agent"]];
  const y0 = 96, dy = 44;
  lanes.forEach(([n, x, c]) => {
    el("rect", { class: `box ${c} fill-${c} rough`, x: x - 62, y: 20, width: 124, height: 40, rx: 3 }, svg);
    el("text", { class: "lbl s b", x, y: 45, "text-anchor": "middle" }, svg, n);
    el("path", { class: "wire m dash", d: `M${x},60 V${y0 + steps.length * dy}` }, svg);
  });
  const acts = steps.map(([a, b, label, , , c], i) => {
    const y = y0 + i * dy + 14;
    const g = el("g", { class: "act" }, svg);
    let d, tx, anchor = "start";
    if (a === b) {
      const x = L[a];
      d = `M${x},${y - 8} h34 v18 h-30`;
      tx = x + 42; if (tx > 760) { tx = x - 8; anchor = "end"; }
    } else {
      const xa = L[a], xb = L[b], dir = Math.sign(xb - xa);
      d = `M${xa + dir * 4},${y} H${xb - dir * 6}`;
      tx = Math.min(xa, xb) + 10;
    }
    const path = el("path", { class: `wire ${c}`, d, "marker-end": `url(#ah-${c})` }, g);
    el("text", { class: "lbl s", x: tx, y: a === b ? y + 4 : y - 7, "text-anchor": anchor, style: "paint-order:stroke;stroke:var(--paper);stroke-width:4px" }, g, label);
    el("text", { class: "mono", x: 8, y: y + 4 }, g, String(i + 1).padStart(2, "0"));
    return { g, path };
  });
  const packet = el("circle", { r: 5.5, class: "packet", opacity: 0 }, svg);
  const pips = $("#seq-pips");
  steps.forEach(() => pips.appendChild(document.createElement("i")));
  let cur = -1, raf, timer;
  function show(i) {
    cur = Math.max(0, Math.min(steps.length - 1, i));
    acts.forEach((a, j) => { a.g.classList.toggle("on", j <= cur); a.g.classList.toggle("now", j === cur); });
    $$("i", pips).forEach((p, j) => { p.className = j < cur ? "on" : j === cur ? "now" : ""; });
    $("#seq-title").textContent = steps[cur][3];
    $("#seq-text").textContent = steps[cur][4];
    cancelAnimationFrame(raf);
    if (reduced) { packet.setAttribute("opacity", 0); return; }
    const p = acts[cur].path, len = p.getTotalLength(), t0 = performance.now();
    packet.setAttribute("opacity", 1);
    const tick = t => {
      const k = Math.min(1, (t - t0) / 900), pt = p.getPointAtLength(len * (1 - Math.pow(1 - k, 3)));
      packet.setAttribute("cx", pt.x); packet.setAttribute("cy", pt.y);
      if (k < 1) raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
  }
  const playBtn = $("#seq-play");
  function stop() { clearInterval(timer); timer = null; playBtn.textContent = "play"; playBtn.setAttribute("aria-pressed", "false"); }
  playBtn.addEventListener("click", () => {
    if (timer) return stop();
    if (cur >= steps.length - 1) show(0);
    playBtn.textContent = "pause"; playBtn.setAttribute("aria-pressed", "true");
    timer = setInterval(() => { if (cur >= steps.length - 1) stop(); else show(cur + 1); }, 2600);
  });
  $("#seq-next").addEventListener("click", () => { stop(); show(cur + 1); });
  $("#seq-prev").addEventListener("click", () => { stop(); show(cur - 1); });
  const fig = $("#fig-seq");
  addEventListener("keydown", e => {
    if (e.target.closest("input, textarea, dialog") || toc.classList.contains("open")) return;
    const r = fig.getBoundingClientRect();
    if (r.top > innerHeight * 0.7 || r.bottom < innerHeight * 0.3) return;
    if (e.key === "ArrowRight") { stop(); show(cur + 1); e.preventDefault(); }
    if (e.key === "ArrowLeft") { stop(); show(cur - 1); e.preventDefault(); }
  });
  if (reduced) { show(steps.length - 1); }            // everything visible at once
  else {
    show(0);
    new IntersectionObserver((es, o) => es.forEach(e => {
      if (e.isIntersecting) { o.disconnect(); if (cur === 0) playBtn.click(); }
    }), { threshold: 0.55 }).observe(fig);
  }
})();

/* ------------------------------------------------------------ Fig. 5: resource budget */
(function budget() {
  const svg = $("#budget"); if (!svg) return;
  const inp = { cores: $("#b-cores"), ram: $("#b-ram"), rc: $("#b-rc"), rm: $("#b-rm") };
  let tpc = 2;
  $$("#b-tpc button").forEach(b => b.addEventListener("click", () => {
    tpc = +b.dataset.v; $$("#b-tpc button").forEach(x => x.setAttribute("aria-pressed", String(x === b))); draw();
  }));
  Object.values(inp).forEach(i => i.addEventListener("input", draw));
  const X = 210, W = 760;
  function draw() {
    const cores = +inp.cores.value, ramG = +inp.ram.value;
    const rc = Math.min(+inp.rc.value, cores - 1), rmG = Math.min(+inp.rm.value, ramG - 2);
    $$("output", $("#fig-budget")).forEach(o => (o.textContent = inp[{ "b-cores": "cores", "b-ram": "ram", "b-rc": "rc", "b-rm": "rm" }[o.htmlFor.value]].value));
    const cpus = cores * tpc, rCpu = rc * tpc, alloc = cpus - rCpu;
    const memMB = ramG * 1024, real = Math.floor(memMB * 0.98), spec = rmG * 1024, amem = real - spec;
    svg.replaceChildren();
    el("text", { class: "hand", x: 8, y: 62 }, svg, "CPUs");
    el("text", { class: "mono", x: 8, y: 82 }, svg, `${cpus} = ${cores} × ${tpc}`);
    const cw = W / cpus;
    for (let i = 0; i < cpus; i++) {
      const res = i >= alloc;
      el("rect", { x: X + i * cw + 1, y: 40, width: Math.max(cw - 2, 1), height: 46, rx: 1,
        style: res ? "fill:url(#hatch);stroke:var(--muted)" : "fill:color-mix(in srgb,var(--node) 30%,var(--paper));stroke:var(--node)" }, svg);
    }
    el("text", { class: "lbl s", x: X, y: 30 }, svg, `Slurm may allocate ${alloc}`);
    el("text", { class: "lbl s m", x: X + W, y: 30, "text-anchor": "end" }, svg, `CoreSpecCount=${rc} → ${rCpu} kept for the desk`);
    el("text", { class: "hand", x: 8, y: 168 }, svg, "memory");
    el("text", { class: "mono", x: 8, y: 188 }, svg, `${ramG} GiB installed`);
    const s = W / memMB, y = 146;
    const wA = amem * s, wS = spec * s, wM = (memMB - real) * s;
    el("rect", { x: X, y, width: wA, height: 46, style: "fill:color-mix(in srgb,var(--node) 30%,var(--paper));stroke:var(--node)" }, svg);
    el("rect", { x: X + wA, y, width: wS, height: 46, style: "fill:url(#hatch);stroke:var(--muted)" }, svg);
    el("rect", { x: X + wA + wS, y, width: Math.max(wM, 2), height: 46, class: "fill-wash", style: "stroke:var(--hair)" }, svg);
    const hi = X + wA + wS * 0.9;
    el("path", { class: "wire trust", d: `M${hi},${y - 6} V${y + 52}` }, svg);
    el("text", { class: "mono", x: hi, y: y + 66, "text-anchor": "middle", style: "fill:var(--trust)" }, svg, "MemoryHigh 90 %");
    el("text", { class: "lbl s", x: X, y: y - 12 }, svg, `Slurm may allocate ${(amem / 1024).toFixed(1)} GiB`);
    el("text", { class: "lbl s m", x: X + W, y: y - 12, "text-anchor": "end" }, svg, `MemSpecLimit=${spec} → user.slice MemoryMax · 2 % margin`);
    el("text", { class: "lbl s", x: X, y: 240 }, svg, `largest single job: --cpus ${alloc} --mem ${Math.floor(amem / 1024)}G`);
    $("#b-line").textContent =
      `NodeName=desktop01 NodeAddr=192.168.1.x CPUs=${cpus} Sockets=1 CoresPerSocket=${cores} ThreadsPerCore=${tpc} ` +
      `RealMemory=${real} CoreSpecCount=${rc} MemSpecLimit=${spec} Weight=10 State=UNKNOWN\n` +
      `# user.slice: MemoryHigh=${Math.floor(spec * 0.9)}M MemoryMax=${spec}M  (RealMemory assumes slurmd -C reports ${memMB} MB)`;
  }
  draw();
})();

/* ------------------------------------------------------------ Fig. 6: before / after */
(function paths() {
  const fig = $("#fig-paths"); if (!fig) return;
  const btns = $$(".seg button", fig);
  function set(v) {
    btns.forEach(b => b.setAttribute("aria-pressed", String(b.dataset.v === v)));
    $$("[data-show]", fig).forEach(g => g.classList.toggle("dimmed", g.dataset.show !== v));
    $$("[data-show]", fig).forEach(g => (g.style.display = g.dataset.show === v ? "" : "none"));
  }
  btns.forEach(b => b.addEventListener("click", () => set(b.dataset.v)));
  set("before");
})();

/* ------------------------------------------------------------ Fig. 7: firewall tracer */
(function firewall() {
  const svg = $("#fw"); if (!svg) return;
  const box = (id, x, y, w, h, lines, cls = "") => {
    const g = el("g", { id: "fw-" + id }, svg);
    el("rect", { class: "box rough " + cls, x, y, width: w, height: h, rx: 3 }, g);
    lines.forEach((t, i) => el("text", { class: i ? "mono" : "lbl s b", x: x + 12, y: y + 22 + i * 17 }, g, t));
    return g;
  };
  const P = box("p", 10, 118, 140, 64, ["packet", "", ""]);
  box("d1", 190, 118, 130, 64, ["iifname lo ?", "loopback"]);
  box("d2", 360, 118, 200, 64, ["saddr ∈ @cluster_hosts ?", "127/8 + inventory IPs"]);
  box("d3", 600, 118, 190, 64, ["tcp dport ∈ Slurm ?", "6817, 6818, 60001–63000"]);
  box("acc", 360, 14, 200, 58, ["accept (in this table)", "other tables still apply"], "node");
  box("drop", 830, 14, 160, 58, ["drop + counter", "packet ends here"], "trust");
  box("pass", 830, 214, 160, 66, ["no verdict here", "host's own rules,", "NFS export list"]);
  const E = {
    e0: ["M150,150 H188"], e1: ["M255,118 C255,60 300,43 358,43", "yes"], e2: ["M320,150 H358", "no"],
    e3: ["M460,118 V74", "yes"], e4: ["M560,150 H598", "no"], e5: ["M695,118 C695,50 760,43 828,43", "yes"],
    e6: ["M695,182 C695,240 760,247 828,247", "no"]};
  const paths = {};
  for (const [k, [d, t]] of Object.entries(E)) {
    paths[k] = el("path", { class: "wire m", d, "marker-end": "url(#ah-m)" }, svg);
    if (t) { const p = paths[k], m = p.getPointAtLength(p.getTotalLength() / 2); el("text", { class: "hand", x: m.x + 6, y: m.y - 4, style: "font-size:17px" }, svg, t); }
  }
  const SRC = { node: ["desktop01", "192.168.1.21"], lan: ["other LAN host", "192.168.1.77"], lo: ["loopback", "127.0.0.1"] };
  const PORT = { 6817: "slurmctld", 6818: "slurmd", 2049: "NFS", 22: "ssh" };
  let src = "node", port = "6817";
  function verdict() {
    const slurm = port === "6817" || port === "6818";
    if (src === "lo") return [["e0", "e1"], "acc", "accepted by cluster_fw", "Loopback is always accepted by this table. The host's other tables still see the packet."];
    if (src === "node") return [["e0", "e2", "e3"], "acc", "accepted by cluster_fw",
      port === "2049" ? "desktop01 is in @cluster_hosts. The NFS server then checks the export list, which includes desktop01's IP: the mount works."
      : port === "22" ? "desktop01 is in @cluster_hosts. ssh is then decided by the host's existing rules, unchanged."
      : `desktop01 is in @cluster_hosts (its cluster_ip), so ${PORT[port]} traffic is accepted here.`];
    if (slurm) return [["e0", "e2", "e4", "e5"], "drop", "dropped", `${PORT[port]} from a host that is not in the inventory: dropped and counted (nft list table inet cluster_fw shows the counter).`];
    if (port === "2049") return [["e0", "e2", "e4", "e6"], "pass", "passes this table, refused by NFS", "cluster_fw has no opinion on NFS. The export list holds only compute-node IPs, so the server denies the mount."];
    return [["e0", "e2", "e4", "e6"], "pass", "passes this table", "Not a Slurm port: decided by the host's existing firewall, exactly as before the cluster existed."];
  }
  function draw() {
    const [route, end, title, text] = verdict();
    const t = $$("text", P);
    t[1].textContent = SRC[src][1]; t[2].textContent = `→ ${port} ${PORT[port]}`;
    for (const [k, p] of Object.entries(paths)) {
      const on = route.includes(k);
      const c = on ? (end === "drop" ? "trust" : end === "acc" ? "node" : "") : "m";
      p.setAttribute("class", `wire ${c}${on ? "" : " dot"}`);
      p.setAttribute("marker-end", `url(#ah${c ? "-" + c : ""})`);
      p.style.strokeWidth = on ? "2.4" : "";
    }
    ["acc", "drop", "pass"].forEach(id => $("#fw-" + id).classList.toggle("dimmed", id !== end));
    $("#fw-title").textContent = title; $("#fw-text").textContent = text;
  }
  const seg = (id, set) => $$(`#${id} button`).forEach(b => b.addEventListener("click", () => {
    $$(`#${id} button`).forEach(x => x.setAttribute("aria-pressed", String(x === b))); set(b.dataset.v); draw();
  }));
  seg("fw-src", v => (src = v)); seg("fw-port", v => (port = v));
  draw();
})();

wireRefs();
addEventListener("keydown", e => {
  if (e.key === "Escape") { if (toc.classList.contains("open")) closeToc(); hidePop(); }
  if ((e.key === "t" || e.key === "T") && !e.target.closest("input, textarea") && !e.metaKey && !e.ctrlKey) {
    if (!document.querySelector("dialog[open]")) { toc.classList.contains("open") ? closeToc() : openToc(); }
  }
});
})();
