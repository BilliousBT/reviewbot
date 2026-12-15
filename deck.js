(() => {
  const slides = [...document.querySelectorAll('.slide')];
  const bar = Object.assign(document.createElement('div'), { className: 'progress' });
  const counter = Object.assign(document.createElement('div'), { className: 'counter' });
  document.body.append(bar, counter);
  let i = 0;

  const clamp = n => Math.max(0, Math.min(slides.length - 1, n));

  function show(n, updateHash = true) {
    i = clamp(n);
    slides.forEach((s, k) => s.classList.toggle('active', k === i));
    bar.style.width = ((i + 1) / slides.length * 100) + '%';
    counter.textContent = (i + 1) + ' / ' + slides.length;
    if (updateHash) history.replaceState(null, '', '#' + (i + 1));
    if (document.body.classList.contains('overview')) slides[i].scrollIntoView({ block: 'center' });
  }

  const toggle = cls => document.body.classList.toggle(cls);

  document.addEventListener('keydown', e => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    switch (e.key) {
      case 'ArrowRight': case 'ArrowDown': case 'PageDown': case ' ': case 'Enter':
        e.preventDefault(); show(i + 1); break;
      case 'ArrowLeft': case 'ArrowUp': case 'PageUp': case 'Backspace':
        e.preventDefault(); show(i - 1); break;
      case 'Home': show(0); break;
      case 'End': show(slides.length - 1); break;
      case 'o': case 'Escape': toggle('overview'); show(i); break;
      case 'n': toggle('show-notes'); break;
      case 't': {
        const r = document.documentElement;
        r.dataset.theme = r.dataset.theme === 'light' ? 'dark' : 'light';
        break;
      }
      case 'f':
        document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen();
        break;
    }
  });

  slides.forEach((s, k) => s.addEventListener('click', () => {
    if (document.body.classList.contains('overview')) { toggle('overview'); show(k); }
  }));

  let x0 = null;
  document.addEventListener('touchstart', e => { x0 = e.touches[0].clientX; }, { passive: true });
  document.addEventListener('touchend', e => {
    if (x0 === null) return;
    const dx = e.changedTouches[0].clientX - x0;
    if (Math.abs(dx) > 50) show(i + (dx < 0 ? 1 : -1));
    x0 = null;
  }, { passive: true });

  window.addEventListener('hashchange', () => show((parseInt(location.hash.slice(1), 10) || 1) - 1, false));
  show((parseInt(location.hash.slice(1), 10) || 1) - 1, false);
})();
