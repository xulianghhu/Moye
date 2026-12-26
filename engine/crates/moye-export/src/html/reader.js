(() => {
  "use strict";
  const byId = id => document.getElementById(id);
  const stage = byId("stage"), book = byId("book"), toc = byId("toc");
  const seek = byId("seek"), spread = byId("spread"), full = byId("full");
  const butterfly = byId("butterfly"), thread = byId("thread");
  const count = Number(document.body.dataset.pages);
  const cover = Number(document.body.dataset.cover);
  const fonts = Promise.all(Array.from(document.fonts, face => face.load()));
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  let selected = 1, destination, zoom = 1, serial = 0, single = false;
  let wide = spread.offsetWidth > 0, threaded = false;
  let shown, motion, grip, swiped;
  const bound = () => wide && !single && threaded;

  byId("title").textContent = document.title;
  seek.max = count;
  seek.disabled = count === 1;

  const annotations = byId("annotations");
  if (annotations) annotations.onclick = () => {
    const hidden = document.body.classList.toggle("hide-annotations");
    annotations.setAttribute("aria-pressed", !hidden);
    annotations.title = hidden ? "显示评点" : "隐藏评点";
  };

  function notice(message) {
    byId("notice").textContent = message;
    byId("notice").hidden = !message;
  }

  // The cover is independent. A right-bound book also opens on a lone
  // recto, then a verso on the right and the following recto on the left.
  function range(n) {
    const start = cover + 1 + Number(threaded);
    if (!wide || single || n < start) return [n, n];
    const first = n - (n - start) % 2;
    return [first, Math.min(first + 1, count)];
  }

  function pageWidth(pages) {
    const margin = stage.clientWidth < 620 ? 16 : 48;
    return Math.max(1, Math.min(
      (stage.clientWidth - margin) / pages,
      (stage.clientHeight - margin) * 550 / 778
    )) * zoom;
  }

  function fit() {
    const width = pageWidth(shown?.pages.length || 1);
    book.style.setProperty("--width", `${width}px`);
    book.style.setProperty("--height", `${width * 778 / 550}px`);
    stage.classList.toggle("zoomed", zoom > 1);
    byId("scale").textContent = `${Math.round(zoom * 100)}%`;
    byId("smaller").disabled = zoom <= .5;
    byId("larger").disabled = zoom >= 3;
  }

  async function leaf(n, request) {
    const data = byId(`leaf${n}`);
    if (!data) throw new Error(`缺少第 ${n} 页数据。`);
    let svg = data.textContent;
    if (data.type === "application/zlib") {
      if (!window.DecompressionStream) {
        throw new Error("请用支持解压缩流的新版浏览器打开这本书。");
      }
      const bytes = Uint8Array.from(atob(svg), c => c.charCodeAt(0));
      const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream("deflate"));
      svg = await new Response(stream).text();
      if (request !== serial) return;
    }
    const root = new DOMParser().parseFromString(svg, "image/svg+xml").documentElement;
    if (root.localName !== "svg" || root.querySelector("parsererror")) {
      throw new Error(`第 ${n} 页数据不完整。`);
    }
    for (const image of root.querySelectorAll("image")) {
      if (image.dataset.plate) {
        const plate = byId(`plate-${image.dataset.plate}`);
        if (!plate) throw new Error(`缺少第 ${n} 页图版。`);
        image.setAttribute("href", `data:${plate.type};base64,${plate.textContent}`);
      }
      const bitmap = new Image();
      bitmap.src = image.href.baseVal;
      await bitmap.decode();
      if (request !== serial) return;
    }
    const page = document.createElement("div");
    page.id = `p${n}`;
    page.className = "leaf";
    page.append(root);
    return page;
  }

  function locate(id) {
    let target = byId(id);
    if (!target || !book.contains(target)) return notice("未找到书内跳转目标。");
    if (target.localName === "g") target = target.querySelector('text:not([opacity="0"])') || target;
    target.classList.add("target");
    if (zoom > 1) target.scrollIntoView({block: "center", inline: "center"});
  }

  // The left leaf turns onto the right in a forward spread. Its other
  // face is the *right* page of the next spread, not mirrored front ink.
  function paper(current, next, direction, grab) {
    const old = current.pages, pages = next.pages;
    const bounds = book.getBoundingClientRect();
    const forward = direction > 0;
    // Even a book of just two inner pages turns the actual back of its
    // only leaf. The cover and ordinary one-page mode use a blank back.
    const pair = old.length === 2 || pages.length === 2 ||
      (bound() && current.first > cover && next.first > cover);
    const from = pageWidth(old.length), to = pageWidth(pages.length);
    const w = Math.max(from, to), h = w * 778 / 550;
    const left = pair && !forward ? w : 0;
    const element = (parent, name, x, page) => {
      const node = document.createElement("div");
      node.className = name;
      if (x) node.style.left = `${x}px`;
      if (page) node.append(page);
      parent.append(node);
      return node;
    };
    const layer = element(stage, "turn");
    layer.inert = true;
    const desk = element(layer, pair ? "desk pair" : "desk solo");
    desk.style.setProperty("--width", `${w}px`);
    desk.style.setProperty("--height", `${h}px`);
    if (old.length === 2) element(desk, "rest", w - left, old[forward ? 0 : 1]);
    const under = !pair || pages.length === 2
      ? element(desk, "rest under", left, pages[pair && forward ? 1 : 0]) : null;
    const front = element(desk, "front", left, forward ? old.at(-1) : old[0]);
    const flap = element(desk, "flap", left);
    const back = element(flap, "back", 0, pair && (forward ? pages[0] : pages.at(-1)));

    function paint(p) {
      const lift = Math.sin(Math.PI * p);
      const width = from + (to - from) * p;
      // A closed cover and an unpaired last leaf are centred at rest.
      const shift = pair ? direction * ((2 - old.length) * (1 - p) - (2 - pages.length) * p) / 2 : 0;
      const x = (shift - (pair ? 1 : .5)) * width;
      const scale = width / w;
      desk.style.transform = `translate(${x}px, ${-h * scale / 2}px) scale(${scale})`;
      desk.style.setProperty("--lift", lift);
      desk.style.setProperty("--seam", (1 - lift) * ((old.length - 1) * (1 - p) + (pages.length - 1) * p));

      // Both ink faces meet along x = a + slope*y. Pin that line on
      // the desk, foreshorten the raised side, and lift the free corner.
      const stretch = 1 - .22 * lift;
      const tilt = .42 * lift * (2 * grab - 1);
      const edge = y => w * Math.min(1, Math.max(0, 2 * p / (1 + stretch) + tilt * (y - grab)));
      const a = forward ? edge(0) : w - edge(0);
      const b = forward ? edge(1) : w - edge(1);
      const slope = (b - a) / h;
      const rise = .42 * slope;
      const clip = (top, bottom) => {
        const far = forward ? "100%" : "0";
        return `polygon(${top}px 0, ${bottom}px 100%, ${far} 100%, ${far} 0)`;
      };
      front.style.clipPath = clip(a, b);
      back.style.clipPath = clip(w - a, w - b);
      flap.style.transform = `matrix(${stretch},${-rise},${slope * (1 + stretch)},${1 - slope * rise},${a - stretch * (w - a)},${rise * (w - a)})`;
      const ridge = (at, angle, sign) =>
        `translateX(${at}px) rotate(${angle}rad) scaleX(${sign}) translateY(-25%)`;
      if (under) under.style.setProperty("--ridge", ridge(a, -Math.atan(slope), -direction));
      back.style.setProperty("--ridge", ridge(w - a, Math.atan(slope), direction));
      const depth = .029 * w * lift;
      flap.style.filter = `drop-shadow(${direction * depth}px ${depth * .5}px ${depth}px rgb(37 27 12 / ${.4 * lift}))`;
    }
    return {layer, bounds, paint};
  }

  function select(n, jump) {
    const [first, last] = range(n);
    selected = n;
    destination = jump;
    notice("");
    byId("previous").disabled = first === 1;
    byId("next").disabled = last === count;
    seek.value = n;
    byId("folio").value = `${first === last ? first : first + "–" + last} / ${count}`;
  }

  function display(view) {
    if (view !== shown || !book.firstElementChild) {
      const samePage = shown?.n === selected;
      book.replaceChildren(...view.pages);
      book.classList.toggle("pair", view.pages.length === 2);
      book.classList.toggle("solo-start", view.first === cover + 1 && view.last === view.first);
      book.classList.toggle("solo-end", view.first === count && view.first > cover + 1);
      shown = view;
      fit();
      if (!samePage) stage.scrollTop = 0;
      stage.scrollLeft = selected === view.first ? stage.scrollWidth : 0;
    }
    shown.n = selected;
    shown.jump = destination;
    book.querySelector(".target")?.classList.remove("target");
    if (destination) locate(destination.id);
  }

  function finish() {
    if (!motion) return;
    cancelAnimationFrame(motion.frame);
    motion.layer.remove();
    const view = motion.goal ? motion.next : shown;
    motion = null;
    display(view);
  }

  function cancelGrip() {
    if (grip?.dragging) {
      ++serial;
      finish();
    }
    grip = null;
  }

  function settle() {
    cancelGrip();
    finish();
  }

  function glide(goal) {
    const m = motion;
    cancelAnimationFrame(m.frame);
    m.goal = goal;
    const start = performance.now(), from = m.p;
    const duration = 620 * Math.sqrt(Math.abs(goal - from));
    if (duration < 16 || reduced.matches) return finish();
    function tick(now) {
      const t = Math.max(0, (now - start) / duration);
      if (t >= 1) return finish();
      m.p = from + (goal - from) * t * t * (3 - 2 * t);
      m.paint(m.p);
      m.frame = requestAnimationFrame(tick);
    }
    m.frame = requestAnimationFrame(tick);
  }

  async function show(n, jump, {drag, regroup = false} = {}) {
    if (n < 1 || n > count) return;
    if (!drag) cancelGrip();
    const request = ++serial;
    const [first, last] = range(n);
    const same = view => view?.first === first && view.last === last;
    if (motion && (same(shown) || same(motion.next))) {
      select(n, jump);
      return glide(same(motion.next) ? 1 : 0);
    }
    finish();
    if (!drag) select(n, jump);
    if (same(shown)) return display(shown);
    const step = shown?.last + 1 === first ? 1 : shown?.first - 1 === last ? -1 : 0;
    try {
      const indices = first === last ? [first] : [first, last];
      const [, ...pages] = await Promise.all([fonts, ...indices.map(i =>
        shown?.pages[i - shown.first] || leaf(i, request))]);
      if (request !== serial) return;
      const next = {first, last, pages};
      if (regroup || !step || zoom > 1 || reduced.matches) return display(next);
      motion = {...paper(shown, next, step, drag?.grab ?? .86), next, p: drag?.p || 0};
      motion.paint(motion.p);
      if (!drag || grip !== drag) glide(1);
    } catch (error) {
      if (request !== serial) return;
      cancelGrip();
      if (shown) select(shown.n, shown.jump);
      notice(`无法打开第 ${n} 页：${error.message}`);
    }
  }

  function adjacent(step) {
    const [first, last] = range(selected);
    return step > 0 ? last + 1 : first - 1;
  }

  const turn = step => show(adjacent(step));

  function magnify(delta) {
    settle();
    zoom = delta ? Math.min(3, Math.max(.5, zoom + delta)) : 1;
    fit();
    const target = book.querySelector(".target") || byId(`p${selected}`);
    if (target) target.scrollIntoView({block: "nearest", inline: "center"});
  }

  byId("previous").onclick = () => turn(-1);
  byId("next").onclick = () => turn(1);
  byId("smaller").onclick = () => magnify(-.25);
  byId("larger").onclick = () => magnify(.25);
  byId("scale").onclick = () => magnify(0);
  seek.oninput = () => { byId("folio").value = `${seek.value} / ${count}`; };
  seek.onchange = () => show(Number(seek.value));
  function regroup() {
    settle();
    const paired = wide && !single;
    spread.setAttribute("aria-pressed", paired);
    butterfly.disabled = thread.disabled = !paired;
    butterfly.setAttribute("aria-pressed", !threaded);
    thread.setAttribute("aria-pressed", threaded);
    stage.classList.toggle("threaded", bound());
    show(selected, destination, {regroup: true});
  }
  spread.onclick = () => { single = !single; regroup(); };
  butterfly.onclick = () => { threaded = false; regroup(); };
  thread.onclick = () => { threaded = true; regroup(); };
  reduced.addEventListener("change", settle);
  window.addEventListener("resize", () => {
    const available = spread.offsetWidth > 0;
    if (wide !== available) {
      wide = available;
      regroup();
    } else settle();
    fit();
  });

  byId("contents").onclick = () => {
    settle();
    toc.querySelector("[aria-current]")?.removeAttribute("aria-current");
    // Several headings can share a page, or even the same image destination.
    let current = destination?.bookmark;
    if (!current) {
      for (const item of toc.querySelectorAll("a")) {
        const page = parseInt(item.hash.slice(2), 10);
        if (page > selected) break;
        current = item;
        if (page === selected) break;
      }
    }
    current?.setAttribute("aria-current", "page");
    toc.showModal();
    current?.scrollIntoView({block: "nearest"});
  };
  byId("close").onclick = () => toc.close();
  toc.onclick = e => { if (e.target === toc) toc.close(); };
  full.disabled = !document.fullscreenEnabled;
  if (full.disabled) full.title = "当前浏览器不支持全屏";
  full.onclick = async () => {
    try {
      if (document.fullscreenElement) await document.exitFullscreen();
      else await document.documentElement.requestFullscreen();
    } catch {
      notice("浏览器未允许切换全屏。");
    }
  };
  document.addEventListener("fullscreenchange", () => {
    settle();
    notice("");
    full.setAttribute("aria-pressed", !!document.fullscreenElement);
    const label = document.fullscreenElement ? "退出全屏" : "全屏";
    full.setAttribute("aria-label", label);
    full.title = `${label}（F）`;
    fit();
  });

  function edge(x, bounds) {
    const margin = Math.min(56, bounds.width * .12);
    return x < bounds.left + margin ? 1 : x > bounds.right - margin ? -1 : 0;
  }

  stage.onpointerdown = e => {
    cancelGrip();
    if (!e.isPrimary) return;
    swiped = false;
    if (e.button || zoom > 1 || !shown) return;
    const box = motion?.bounds || book.getBoundingClientRect();
    // In a thread-bound spread the rail links run along the free edges.
    // A tap still follows the link; an inward drag must turn the leaf.
    const content = e.target.closest("text") || (!bound() && selected > cover && e.target.closest("a"));
    const step = content ? 0 : edge(e.clientX, box);
    if (e.pointerType === "mouse") {
      if (!step || !window.getSelection().isCollapsed) return;
      e.preventDefault();
    }
    grip = {id: e.pointerId, x: e.clientX, y: e.clientY, edge: step,
      width: box.width / shown.pages.length,
      grab: step ? Math.min(1, Math.max(0, (e.clientY - box.top) / box.height)) : undefined};
  };
  stage.ondragstart = e => { if (grip?.edge) e.preventDefault(); };
  stage.onpointermove = e => {
    if (grip?.id !== e.pointerId) return;
    if (!e.buttons) return cancelGrip();
    const dx = e.clientX - grip.x, dy = e.clientY - grip.y;
    if (!grip.step) {
      if (Math.abs(dx) < 7 || Math.abs(dx) <= Math.abs(dy) * 1.5) return;
      if (!window.getSelection().isCollapsed) return cancelGrip();
      // Drag a margin inwards, or swipe across the text as before.
      swiped = true;
      grip.step = grip.edge || (dx < 0 ? 1 : -1);
      grip.sign = grip.edge || Math.sign(dx);
      grip.n = adjacent(grip.step);
      if (grip.n < 1 || grip.n > count) return cancelGrip();
      stage.setPointerCapture(e.pointerId);
    }
    grip.p = Math.min(1, Math.max(0, dx * grip.sign / (grip.width * 2)));
    if (!grip.dragging) {
      if (reduced.matches || motion || shown.n !== selected) return;
      grip.dragging = true;
      show(grip.n, undefined, {drag: grip});
    } else if (motion) {
      motion.p = grip.p;
      motion.paint(motion.p);
    }
  };
  stage.onpointercancel = cancelGrip;
  // Moving touch capture from an SVG child to the stage also bubbles a loss.
  stage.onlostpointercapture = e => {
    if (e.target === stage && grip?.id === e.pointerId) cancelGrip();
  };
  window.addEventListener("blur", cancelGrip);
  stage.onpointerup = e => {
    if (grip?.id !== e.pointerId) return;
    const drag = grip;
    grip = null;
    if (!drag.step) return;
    const commit = (e.clientX - drag.x) * drag.sign > (drag.edge ? Math.min(85, drag.width / 4) : 40);
    if (!drag.dragging) {
      if (commit) show(drag.n);
    } else {
      if (commit) select(drag.n);
      else ++serial;
      if (motion) glide(commit ? 1 : 0);
    }
  };
  document.addEventListener("click", e => {
    const link = e.target.closest("a");
    if (link) e.preventDefault();
    if (swiped && e.detail && stage.contains(e.target)) return;
    if (link) {
      const href = link.getAttribute("href") || link.getAttribute("xlink:href");
      const match = /^#p(\d+)(?:-[bn]\d+(?:-\d+)?)?$/.exec(href);
      if (!match) return notice("书内链接无效。");
      const bookmark = toc.open ? link : null;
      if (bookmark) toc.close();
      show(Number(match[1]), {id: href.slice(1), bookmark});
    } else if (shown && zoom <= 1 && stage.contains(e.target)
        && !e.target.closest("text") && window.getSelection().isCollapsed) {
      const step = edge(e.clientX, motion?.bounds || book.getBoundingClientRect());
      if (step) turn(step);
    }
  });
  document.addEventListener("keydown", e => {
    if (toc.open || e.altKey || e.ctrlKey || e.metaKey) return;
    switch (e.key) {
      case "ArrowLeft": case "PageDown": turn(1); break;
      case "ArrowRight": case "PageUp": turn(-1); break;
      case "Home": show(1); break;
      case "End": show(count); break;
      case "+": case "=": magnify(.25); break;
      case "-": magnify(-.25); break;
      case "0": magnify(0); break;
      case "f": case "F": full.click(); break;
      default: return;
    }
    e.preventDefault();
  });
  regroup();
})();
