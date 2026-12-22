(async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  document.getElementById('title').value = tab?.title || '';
  try {
    const [{ result }] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: () => window.getSelection()?.toString() || ''
    });
    if (result) document.getElementById('note').value = result;
  } catch {}

  document.getElementById('save').addEventListener('click', async () => {
    const msg = document.getElementById('msg');
    msg.textContent = 'Saving…';
    try {
      const r = await fetch('http://127.0.0.1:7842/api/capture', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          title: document.getElementById('title').value || tab?.title || 'Web Clip',
          url: tab?.url || '',
          text: document.getElementById('note').value || ''
        })
      });
      const j = await r.json();
      msg.textContent = r.ok ? `Saved: ${j.fileName}` : (j.error || 'Failed');
    } catch {
      msg.textContent = 'Start Dowse → Settings → Phone first.';
    }
  });
})();
