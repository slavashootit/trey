// The tray at the bottom of the page. It repeats the rules of the real one: open sections get a dot,
// an app from the drawer stands behind the line while it is open, icons can be carried and removed.
(() => {
  const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const root = document.documentElement, say = document.body.dataset;
  const dock = $('#dock'), tray = $('#tray'), row = $('.apps'), guests = $('.guests'), line = $('.guestrule');
  const drawer = $('#drawer'), grid = $('.grid'), arrow = $('#arrow'), bin = $('#bin'), reset = $('#reset');
  const calm = matchMedia('(prefers-reduced-motion: reduce)');
  const first = { row: $$('li', row), rest: $$('li', grid) };
  const all = Object.fromEntries([...first.row, ...first.rest].map(li => [li.dataset.app, li]));
  let home = { row: first.row.map(li => li.dataset.app), rest: first.rest.map(li => li.dataset.app) };
  let front = 'home', unread = 3, carrying = null, wanted = 52;
  const seen = new Set(['home']);

  // ---- where everything stands
  const glide = change => {
    const items = $$('li', dock), before = new Map(items.map(li => [li, li.getBoundingClientRect()]));
    change();
    if (calm.matches) return;
    for (const li of $$('li', dock)) {
      const a = before.get(li), b = li.getBoundingClientRect();
      if (!a || !a.width || !b.width) { if (b.width && li.animate) li.animate([{ transform: 'scale(.5)', opacity: 0 }, { transform: 'none', opacity: 1 }], { duration: 240, easing: 'cubic-bezier(.2,.9,.25,1)' }); continue; }
      const dx = a.left - b.left, dy = a.top - b.top;
      if (Math.abs(dx) + Math.abs(dy) > 1 && Math.abs(dy) < 60) li.animate([{ transform: `translate(${dx}px,${dy}px)` }, { transform: 'none' }], { duration: 280, easing: 'cubic-bezier(.2,.9,.25,1)' });
    }
  };
  // Room for the trash and one guest is always kept.
  const fits = icon => Math.max(2, Math.floor((innerWidth - 16 - 88) / icon) - 2);
  function draw() {
    const icon = innerWidth < 640 ? Math.min(wanted, 46) : wanted;
    root.style.setProperty('--icon', icon + 'px');
    const max = fits(icon), shown = home.row.slice(0, max), rest = [...home.row.slice(max), ...home.rest];
    const guest = rest.filter(k => k === front);
    const order = (list, ul) => list.forEach((k, i) => { if (ul.children[i] !== all[k]) ul.insertBefore(all[k], ul.children[i] || null); });
    const inside = rest.filter(k => !guest.includes(k));
    order(shown, row); order(guest, guests); order(inside, grid);
    for (const [k, li] of Object.entries(all)) {
      if (![...shown, ...rest].includes(k)) li.remove();
      li.classList.toggle('open', seen.has(k) || k === front);
      li.classList.toggle('front', k === front);
      const a = $('a', li);
      k === front ? a.setAttribute('aria-current', 'true') : a.removeAttribute('aria-current');
    }
    line.hidden = !guest.length;
    $('.empty').hidden = inside.length > 0;
    reset.hidden = home.row.join() === first.row.map(l => l.dataset.app).join() && home.rest.join() === first.rest.map(l => l.dataset.app).join();
    strip();
  }
  const strip = () => root.style.setProperty('--strip', Math.round(innerHeight - tray.getBoundingClientRect().top) + 'px');
  function count(n) {
    unread = n;
    let b = $('.badge', all.unread);
    if (!n) return b && b.remove();
    if (!b) { b = document.createElement('span'); b.className = 'badge'; $('a', all.unread).append(b); }
    b.textContent = n;
  }

  // ---- which section is in front
  const sections = $$('main > section');
  let queued = false, chosen = null;
  function look() {
    queued = false;
    const mid = innerHeight * .22;
    let best = sections[0], gap = Infinity;
    for (const s of sections) {
      const r = s.getBoundingClientRect(), d = r.top <= mid && r.bottom >= mid ? 0 : Math.min(Math.abs(r.top - mid), Math.abs(r.bottom - mid));
      if (d < gap) { gap = d; best = s; }
    }
    if (scrollY + innerHeight > root.scrollHeight - 40) best = sections.at(-1);
    if (chosen) best = chosen;
    root.style.setProperty('--day', Math.min(1, scrollY / Math.max(1, root.scrollHeight - innerHeight)).toFixed(3));
    if (best.id !== front && !carrying) { front = best.id; seen.add(front); glide(draw); }
  }
  addEventListener('scroll', () => { if (!queued) { queued = true; requestAnimationFrame(look); } }, { passive: true });
  // A clicked section is the open one even if the page is too short to bring it to the top. The next scroll by hand decides again.
  const choose = () => { chosen = sections.find(s => '#' + s.id === location.hash) || null; look(); };
  addEventListener('hashchange', choose);
  dock.addEventListener('click', e => { const a = e.target.closest('li a[href^="#"]'); if (a) { chosen = $(a.hash); look(); } });
  for (const t of ['wheel', 'touchmove']) addEventListener(t, () => { chosen = null; }, { passive: true });
  addEventListener('keydown', e => { if (/^(Arrow(Up|Down)|Page|Home|End| )/.test(e.key)) chosen = null; });
  addEventListener('resize', () => { draw(); look(); });

  // ---- drawer
  const toggle = (open, focus) => {
    drawer.hidden = !open;
    arrow.setAttribute('aria-expanded', open);
    if (!open && focus) arrow.focus();
  };
  arrow.onclick = () => toggle(drawer.hidden);
  addEventListener('keydown', e => {
    if (e.key !== 'Escape') return;
    if (carrying) return carrying.stop();
    if (!film.hidden) return play(false);
    if (!drawer.hidden) toggle(false, true);
  });
  addEventListener('pointerdown', e => { if (!drawer.hidden && !dock.contains(e.target)) toggle(false); });
  dock.addEventListener('click', e => { if (e.target.closest('li a')) toggle(false); });
  reset.onclick = () => { home = { row: first.row.map(l => l.dataset.app), rest: first.rest.map(l => l.dataset.app) }; glide(draw); arrow.focus(); };

  // ---- carrying things with the pointer
  const over = (el, x, y, pad = 0) => { const r = el.getBoundingClientRect(); return r.width && x >= r.left - pad && x <= r.right + pad && y >= r.top - pad && y <= r.bottom + pad; };
  function carry(e, source, picture, side, move, drop) {
    if (e.button || (e.pointerType === 'touch' && source.closest('.dock'))) return;   // a finger scrolls and taps
    const x0 = e.clientX, y0 = e.clientY;
    let ghost = null;
    const go = ev => {
      const x = ev.clientX, y = ev.clientY;
      if (!ghost) {
        if (Math.hypot(x - x0, y - y0) < 10) return;
        ghost = document.createElement('div');
        ghost.className = 'ghost';
        ghost.dataset.away = say.remove;
        ghost.style.width = side + 'px';
        ghost.append(picture.cloneNode(true));
        document.body.append(ghost);
        carrying = { stop: () => end(null) };
      }
      ghost.style.transform = `translate(${x - side / 2}px,${y - side / 2}px)`;
      move(x, y, ghost);
    };
    const end = ev => {
      removeEventListener('pointermove', go); removeEventListener('pointerup', end); removeEventListener('pointercancel', cancel);
      if (!ghost) return;
      ghost.remove();
      carrying = null;
      // The click that follows a drag must not open a section.
      const eat = c => { c.preventDefault(); c.stopPropagation(); };
      addEventListener('click', eat, { capture: true, once: true });
      setTimeout(() => removeEventListener('click', eat, { capture: true }), 60);
      drop(ev && ev.clientX, ev && ev.clientY, !!ev);
    };
    const cancel = () => end(null);
    addEventListener('pointermove', go); addEventListener('pointerup', end); addEventListener('pointercancel', cancel);
  }
  dock.addEventListener('dragstart', e => e.preventDefault());
  dock.addEventListener('pointerdown', e => {
    const li = e.target.closest('li');
    if (!li) return;
    const app = li.dataset.app, before = structuredClone(home);
    let away = false;
    const place = (tier, i) => {
      home.row = home.row.filter(k => k !== app); home.rest = home.rest.filter(k => k !== app);
      if (tier) home[tier].splice(i, 0, app);
    };
    const same = next => next.row.join() === home.row.join() && next.rest.join() === home.rest.join();
    carry(e, li, $('svg', li), Math.min($('svg', li).getBoundingClientRect().width * 1.12, 80), (x, y, ghost) => {
      li.classList.add('carried');
      const old = structuredClone(home), size = parseFloat(getComputedStyle(root).getPropertyValue('--icon'));
      away = false;
      if (!drawer.hidden && over(drawer, x, y)) {
        if (!home.rest.includes(app)) glide(() => { place('rest', home.rest.length); draw(); });
      } else if (over(row, x, y, 26)) {
        const r = row.getBoundingClientRect(), i = Math.max(0, Math.min(Math.floor((x - r.left) / size), home.row.filter(k => k !== app).length));
        place('row', i);
        if (same(old)) home = old; else { const next = structuredClone(home); home = old; glide(() => { home = next; draw(); }); }
      } else {
        away = over(bin, x, y, 6) || y < tray.getBoundingClientRect().top - 90;
      }
      ghost.classList.toggle('away', away);
      bin.classList.toggle('hot', over(bin, x, y, 6));
    }, (x, y, ok) => {
      li.classList.remove('carried');
      bin.classList.remove('hot');
      if (!ok) home = before; else if (away) place(null);
      glide(draw);
    });
  });

  // ---- size: the edges and the line pull up and down, as in the app
  const size = $('#size');
  const resize = v => { wanted = Math.round(Math.max(36, Math.min(68, v))); size.value = wanted; draw(); };
  size.oninput = () => resize(+size.value);
  for (const side of ['left', 'right']) { const s = document.createElement('span'); s.className = 'edge'; s.style[side] = 0; tray.append(s); }
  for (const grip of [$('#grip'), ...$$('.edge')]) grip.addEventListener('pointerdown', e => {
    if (e.button) return;
    e.preventDefault();
    const y0 = e.clientY, s0 = wanted, go = ev => resize(s0 + y0 - ev.clientY), end = () => { removeEventListener('pointermove', go); removeEventListener('pointerup', end); removeEventListener('pointercancel', end); };
    addEventListener('pointermove', go); addEventListener('pointerup', end); addEventListener('pointercancel', end);
  });
  $$('[name=look]').forEach(r => { r.onchange = () => { root.classList.remove('glass', 'capsule', 'shelf'); root.classList.add(r.value); strip(); }; if (r.checked) root.classList.add(r.value); });

  // ---- the sections show what they talk about
  const zoom = $('#zoom');
  zoom.onclick = () => {
    const on = $('#windows').classList.toggle('zoomed');
    zoom.setAttribute('aria-pressed', on);
    zoom.textContent = on ? say.wB2 : say.wB;
    $('#windows').scrollIntoView({ block: 'start', behavior: calm.matches ? 'auto' : 'smooth' });
  };
  const mail = $('#mail');
  $('#send').onclick = () => {
    const li = document.createElement('li'), b = document.createElement('b'), s = document.createElement('span');
    b.textContent = say.uNew; s.textContent = say.uNow; li.append(b, s);
    mail.prepend(li);
    if (mail.children.length > 5) mail.lastElementChild.remove();
    count(unread + 1);
  };
  $('#read').onclick = () => { $$('li', mail).forEach(li => li.classList.add('read')); count(0); };

  const file = $('#file'), state = $('#fstate');
  const fate = what => {
    all.files.classList.remove('hot'); bin.classList.remove('hot');
    file.classList.toggle('away', what === 'bin');
    bin.classList.toggle('full', what === 'bin');
    state.textContent = '';
    if (what === 'open') state.textContent = say.fDone;
    if (what === 'bin') { const b = document.createElement('button'); b.type = 'button'; b.className = 'linkish'; b.textContent = say.fGone; b.onclick = () => fate(''); state.append(b); }
  };
  file.addEventListener('pointerdown', e => {
    let target = '';
    carry(e, file, $('svg', file), 110, (x, y, ghost) => {
      target = over(bin, x, y, 8) ? 'bin' : over(all.files, x, y, 8) ? 'open' : '';
      bin.classList.toggle('hot', target === 'bin'); all.files.classList.toggle('hot', target === 'open');
    }, (x, y, ok) => fate(ok ? target : ''));
  });
  $('#openfile').onclick = () => fate('open');
  $('#binfile').onclick = () => fate('bin');

  const film = $('#film');
  function play(on) {
    film.hidden = !on;
    dock.classList.toggle('gone', on);
    $('main').inert = on; dock.inert = on; $('header').inert = on; $('footer').inert = on;
    root.style.overflow = on ? 'hidden' : '';
    (on ? $('#closefilm') : $('#play')).focus();
  }
  $('#play').onclick = () => play(true);
  $('#closefilm').onclick = () => play(false);

  if (innerWidth < 640) wanted = 46;
  size.value = wanted;
  count(3); draw(); choose();
})();
