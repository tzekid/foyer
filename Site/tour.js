const screenLink = document.querySelector('.screen');
const screenImage = screenLink.querySelector('img');
const choices = Array.from(document.querySelectorAll('.choices a'));
const description = document.getElementById('caption');
const dialog = document.querySelector('dialog');
const captions = [
  description.textContent,
  'Browse two full rows of posters. Open a movie and press Back to return to the same spot.',
  'On servers with Trickplay, the preview follows the time on the bar. Press Back to cancel the jump.',
  'Press Down and choose Quality. Keep the original stream or set a lower bitrate for a slower connection.'
];
const descriptions = [
  screenImage.alt,
  'Twelve films in two rows of six, with the focus on Charge in the upper left.',
  'Big Buck Bunny with three preview frames, the selected time and the playhead aligned.',
  'The Quality menu in Big Buck Bunny with Original, Automatic and several bitrate options.'
];
let current = 0;
function choose(index) {
  current = (index + choices.length) % choices.length;
  const item = choices[current];
  for (const link of choices) {
    if (link === item) link.setAttribute('aria-current', 'true');
    else link.removeAttribute('aria-current');
  }
  screenLink.href = item.href;
  screenLink.setAttribute('aria-label', 'Enlarge ' + item.textContent + ' screenshot');
  screenImage.src = item.href;
  screenImage.alt = descriptions[current];
  description.textContent = captions[current];
}
choices.forEach((item, index) => {
  item.addEventListener('click', event => {
    if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    choose(index);
  });
});
for (const arrow of document.querySelectorAll('.arrow')) {
  arrow.hidden = false;
  arrow.addEventListener('click', () => choose(current + (arrow.classList.contains('next') ? 1 : -1)));
}
document.querySelector('.tour').addEventListener('keydown', event => {
  if (event.metaKey || event.ctrlKey || event.altKey) return;
  if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
  event.preventDefault();
  choose(current + (event.key === 'ArrowRight' ? 1 : -1));
  if (choices.includes(event.target)) choices[current].focus({preventScroll:true});
});
let start;
let ignoreTapUntil = 0;
screenLink.addEventListener('touchstart', event => {
  start = event.touches.length === 1 ? event.touches[0] : null;
}, {passive:true});
screenLink.addEventListener('touchend', event => {
  if (!start || event.touches.length) return;
  const end = event.changedTouches[0];
  const dx = end.clientX - start.clientX;
  if (Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(end.clientY - start.clientY) * 1.8) {
    ignoreTapUntil = Date.now() + 400;
    choose(current + (dx < 0 ? 1 : -1));
  }
  start = null;
}, {passive:true});
if (typeof dialog.showModal === 'function') {
  const image = dialog.querySelector('img');
  const viewer = dialog.querySelector('.viewer');
  const scale = dialog.querySelector('.scale');
  const hint = document.getElementById('hint');
  screenLink.setAttribute('aria-haspopup', 'dialog');
  const expand = document.querySelector('.expand');
  expand.hidden = false;
  expand.setAttribute('aria-haspopup', 'dialog');
  expand.addEventListener('click', () => screenLink.click());

  function zoom(enabled) {
    viewer.classList.toggle('magnified', enabled);
    scale.textContent = enabled ? 'Fit screen' : 'Zoom in';
    hint.textContent = enabled ? 'Scroll to explore' : (current + 1) + ' of ' + choices.length;
    viewer.scrollLeft = (viewer.scrollWidth - viewer.clientWidth) / 2;
    viewer.scrollTop = (viewer.scrollHeight - viewer.clientHeight) / 2;
  }
  function show(step) {
    if (step) choose(current + step);
    document.getElementById('screen-name').textContent = choices[current].textContent;
    image.src = screenImage.src;
    image.alt = screenImage.alt;
    zoom(false);
  }
  screenLink.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    if (event.detail && Date.now() < ignoreTapUntil) return;
    show(0);
    dialog.showModal();
  });
  scale.addEventListener('click', () => {
    zoom(!viewer.classList.contains('magnified'));
    if (viewer.classList.contains('magnified')) viewer.focus({preventScroll:true});
  });
  dialog.querySelector('.earlier').addEventListener('click', () => show(-1));
  dialog.querySelector('.later').addEventListener('click', () => show(1));
  dialog.addEventListener('keydown', event => {
    if (viewer.classList.contains('magnified') || event.metaKey || event.altKey || event.ctrlKey) return;
    if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
      event.preventDefault();
      show(event.key === 'ArrowLeft' ? -1 : 1);
    }
  });
  dialog.querySelector('.close').addEventListener('click', () => dialog.close());
  dialog.addEventListener('click', event => {
    if (event.target === dialog) dialog.close();
  });
}
const copy = document.getElementById('copy');
copy.hidden = false;
copy.addEventListener('click', async () => {
  const url = 'https://foyer.plosca.ru/#setup';
  const notice = document.getElementById('status');
  try {
    await navigator.clipboard.writeText(url);
    notice.textContent = 'Setup link copied. Open it on your Mac.';
  } catch {
    const link = document.createElement('a');
    link.href = url;
    link.textContent = url;
    notice.replaceChildren('Copy this link for your Mac', document.createElement('br'), link);
    const selection = window.getSelection();
    selection?.selectAllChildren(link);
  }
});
