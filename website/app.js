const find = selector => document.querySelector(selector);
const install = find('#install');
const download = find('#get');
if (install.showModal) {
  function chooseSource(source) {
    find('#install-title').textContent = source ? 'Build from source' : 'Install Tana2D';
    find('#steps').hidden = find('#disk').hidden = find('#block').hidden = source;
    find('#build').hidden = find('#source').hidden = !source;
    find('#warning').textContent = source ? 'Requirements' : 'Unnotarized preview';
    find('#switch').textContent = source ? 'Use disk image' : 'Build from source';
  }
  find('#switch').addEventListener('click', event => {
    event.preventDefault();
    chooseSource(find('#source').hidden);
  });
  download.addEventListener('click', event => {
    event.preventDefault();
    chooseSource(false);
    install.showModal();
  });
  install.addEventListener('click', event => {
    if (event.target !== install && !event.target.closest('.close')) return;
    event.preventDefault();
    if (install.open) install.close();
    else location.hash = '';
  });
}

const desktop = find('#desktop');
const windows = document.querySelectorAll('.window');
const scaleLabel = find('#scale');
const zoomIn = find('#in');
const zoomOut = find('#out');
const zoomSteps = [60, 70, 80, 90, 100, 110, 120, 130, 140];
const normal = zoomSteps.indexOf(100);
let level = normal;
let order = 0;
let drag;
let transition;
const pan = { x: 0, y: 0 };
const positions = new Map();
const limit = (n, bound) => Math.max(-bound, Math.min(bound, n));

function paint(animate = false) {
  clearTimeout(transition);
  desktop.classList.toggle('animated', animate);
  if (animate) transition = setTimeout(() => desktop.classList.remove('animated'), 400);
  const scale = zoomSteps[level];
  zoomOut.disabled = level === 0;
  zoomIn.disabled = level === zoomSteps.length - 1;
  scaleLabel.textContent = scale + '%';
  scaleLabel.setAttribute('aria-label', 'Zoom ' + scale + '%, return to actual size');
  desktop.style.setProperty('--zoom', scale / 100);
  desktop.style.setProperty('--pan-x', pan.x + 'px');
  desktop.style.setProperty('--pan-y', pan.y + 'px');
  const moved = !!(pan.x || pan.y || positions.size);
  desktop.classList.toggle('moved', moved);
  desktop.classList.toggle('adjusted', moved || level > normal);
}

function reset() {
  pan.x = pan.y = order = 0;
  positions.clear();
  level = normal;
  paint(true);
  for (const win of windows) win.removeAttribute('style');
}

zoomIn.addEventListener('click', () => { level++; paint(true); });
zoomOut.addEventListener('click', () => { level--; paint(true); });
scaleLabel.addEventListener('click', () => { level = normal; paint(true); });
find('#reset').addEventListener('click', reset);
const tools = find('.tools');
tools.hidden = false;
tools.addEventListener('keydown', event => {
  if (event.ctrlKey || event.metaKey || event.altKey) return;
  const moves = {ArrowLeft:[1,0], ArrowRight:[-1,0], ArrowDown:[0,-1], ArrowUp:[0,1]};
  const step = moves[event.key];
  if (!step) return;
  event.preventDefault();
  pan.x = limit(pan.x + step[0] * 48, desktop.clientWidth);
  pan.y = limit(pan.y + step[1] * 48, desktop.clientHeight);
  paint();
});

desktop.addEventListener('pointerdown', event => {
  if (drag || event.button !== 0 || !event.isPrimary) return;
  const win = event.target.closest('.window');
  const start = win ? positions.get(win) || {x: 0, y: 0} : pan;
  drag = { win, x: start.x, y: start.y, originX: event.clientX, originY: event.clientY, pointer: event.pointerId };
  desktop.setPointerCapture(event.pointerId);
  if (win) {
    win.style.zIndex = ++order;
    win.classList.add('grabbed');
  }
});
desktop.addEventListener('pointermove', event => {
  if (!drag || drag.pointer !== event.pointerId) return;
  const { win, x, y, originX, originY } = drag;
  const factor = win ? 100 / zoomSteps[level] : 1;
  const dx = limit(x + (event.clientX - originX) * factor, desktop.clientWidth);
  const dy = limit(y + (event.clientY - originY) * factor, desktop.clientHeight);
  if (win) {
    win.style.setProperty('--x', dx + 'px');
    win.style.setProperty('--y', dy + 'px');
    positions.set(win, { x: dx, y: dy });
  } else {
    pan.x = dx;
    pan.y = dy;
  }
  paint();
});
desktop.addEventListener('lostpointercapture', event => {
  if (drag?.pointer !== event.pointerId) return;
  drag.win?.classList.remove('grabbed');
  drag = undefined;
});
