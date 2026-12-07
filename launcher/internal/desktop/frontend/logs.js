export function bindLogs(call) {
  const panel = document.getElementById('logs');
  const output = document.getElementById('log-output');
  const buttons = [...panel.querySelectorAll('[data-log-source]')];
  const copy = document.getElementById('log-copy');
  const error = document.getElementById('log-error');
  const copyFeedback = document.getElementById('log-copy-feedback');
  let source = 'dsh';
  let visible = false;
  let inFlight = false;
  let timer;
  let copyTimer;
  let text = '';

  function showText(nextText, emptyLabel = '暂无日志') {
    const display = nextText || emptyLabel;
    if (output.textContent !== display) {
      const top = output.scrollTop;
      const following = !text || output.scrollHeight - output.clientHeight - top < 16;
      output.textContent = display;
      output.scrollTop = following ? output.scrollHeight : top;
    }
    text = nextText;
    output.toggleAttribute('data-empty', !text);
    copy.disabled = !text;
  }

  async function refresh() {
    clearTimeout(timer);
    if (!visible || document.hidden || inFlight) return;
    inFlight = true;
    const requested = source;
    try {
      const tail = await call('ReadLog', requested);
      if (source === requested) {
        showText(tail.Text, tail.Error ? '暂时无法读取日志' : '暂无日志');
        error.textContent = tail.Error;
      }
    } catch {
      if (source === requested) {
        showText(text, '暂时无法读取日志');
        error.textContent = '日志读取失败，正在重试。';
      }
    } finally {
      inFlight = false;
      if (visible && !document.hidden) timer = setTimeout(refresh, source === requested ? 1500 : 0);
    }
  }

  function resetCopy() {
    clearTimeout(copyTimer);
    copy.textContent = '复制日志';
    copyFeedback.textContent = '';
  }

  for (const button of buttons) {
    button.addEventListener('click', () => {
      if (source === button.dataset.logSource) return;
      source = button.dataset.logSource;
      for (const entry of buttons) entry.setAttribute('aria-pressed', String(entry === button));
      output.setAttribute('aria-label', `${button.textContent} 日志`);
      resetCopy();
      error.textContent = '';
      showText('', '正在读取日志…');
      void refresh();
    });
  }

  copy.addEventListener('click', async () => {
    const copiedSource = source;
    try {
      await call('CopyLog', text);
      if (source !== copiedSource) return;
      clearTimeout(copyTimer);
      copy.textContent = '已复制';
      copyFeedback.textContent = '已复制当前日志';
      copyTimer = setTimeout(resetCopy, 1800);
    } catch {
      if (source !== copiedSource) return;
      clearTimeout(copyTimer);
      copy.textContent = '重试复制';
      copyFeedback.textContent = '无法复制日志，请手动选择文本。';
      copyTimer = setTimeout(resetCopy, 2400);
    }
  });

  const observer = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    void refresh();
  });
  observer.observe(panel);
  document.addEventListener('visibilitychange', refresh);
}
