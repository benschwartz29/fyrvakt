// Copies the agent setup prompt. Lives in its own file so the page works under a strict CSP.
const button = document.getElementById('copy-prompt');
const status = document.getElementById('copy-status');
button?.addEventListener('click', async () => {
  const text = document.getElementById('setup-prompt').textContent;
  try {
    await navigator.clipboard.writeText(text);
    status.textContent = 'Copied. Paste it into your agent.';
  } catch {
    const range = document.createRange();
    range.selectNodeContents(document.getElementById('setup-prompt'));
    const sel = getSelection(); sel.removeAllRanges(); sel.addRange(range);
    status.textContent = 'Selected. Press ⌘C to copy.';
  }
});
