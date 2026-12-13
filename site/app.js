'use strict';

// Everything on the site is readable without JavaScript. This only copies the setup prompt
// and marks the topic you jumped to.
const status = document.getElementById('copy-status');
let timer;
for (const button of document.querySelectorAll('[data-copy]')) {
  const target = document.getElementById(button.dataset.copy);
  if (!target) continue;
  button.hidden = false;
  button.addEventListener('click', async () => {
    clearTimeout(timer);
    try {
      await navigator.clipboard.writeText(target.textContent.trim());
      status.textContent = 'Copied. Paste it into your agent.';
    } catch {
      const selection = window.getSelection();
      if (selection) {
        const range = document.createRange();
        range.selectNodeContents(target);
        selection.removeAllRanges();
        selection.addRange(range);
        status.textContent = 'Text selected. Press ⌘C or Ctrl+C to copy.';
      } else {
        status.textContent = 'Copy unavailable. Select the prompt and copy it manually.';
      }
    }
    timer = setTimeout(() => { status.textContent = ''; }, 5000);
  });
}

const filters = document.querySelectorAll('.filters a');
function markFilter() {
  for (const link of filters) link.setAttribute('aria-current', String(link.hash === location.hash));
}
if (filters.length) {
  markFilter();
  window.addEventListener('hashchange', markFilter);
}
