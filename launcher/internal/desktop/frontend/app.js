import { Call } from '/wails/runtime.js';

const bridge = 'github.com/kiva-9/dsh-manager/launcher/internal/desktop.Bridge';
const byId = (id) => document.getElementById(id);
const status = byId('service-status');
const channel = byId('channel');
const channelLabel = byId('channel-label');
const candidateInfo = byId('candidate-info');
const historyList = byId('history');
const dialog = byId('confirm-dialog');
const actionButtons = [...document.querySelectorAll('button[data-action]')];

const channels = new Map([
  ['latest', 'Latest（默认）'],
  ['alpha', 'Alpha'],
  ['next', 'Next'],
]);

const actions = {
  primary: { label: '打开 DSH Web', progress: '正在打开 DSH Web…' },
  restart: { label: '重启 DSH Web', progress: '正在重启 DSH Web…' },
  stop: { label: '停止 DSH Web', progress: '正在停止 DSH Web…' },
  check: { label: '检查更新', progress: '正在检查更新…' },
  apply: { label: '应用更新', progress: '正在应用更新…' },
  channel: { label: '切换更新渠道', progress: '正在保存更新渠道…' },
  rollback: { label: '回退版本', progress: '正在回退版本…' },
  quit: { label: '退出管理器', progress: '正在退出管理器…' },
  showMain: { label: '打开管理窗口', progress: '正在打开管理窗口…' },
  hideTray: { label: '关闭托盘面板', progress: '正在关闭托盘面板…' },
};

let snapshot = null;
let snapshotError = '';
let actionError = null;
let pending = null;
let windowAction = '';
let awaitingSnapshot = false;
let refreshNumber = 0;
let refreshTimer;
let historyRows = [];
let confirmation = null;

function setText(element, value) {
  if (element.textContent !== value) element.textContent = value;
}

function errorMessage(error) {
  const message = typeof error === 'string' ? error : error?.message;
  return typeof message === 'string' && message.trim() ? message.trim() : '请稍后重试。';
}

function isWindowAction(action) {
  return action === 'showMain' || action === 'hideTray';
}

function canDispatch(action, target) {
  if (isWindowAction(action)) return !windowAction;
  if (!snapshot || snapshotError || snapshot.Busy || pending || awaitingSnapshot) return false;
  switch (action) {
    case 'restart':
    case 'stop':
      return snapshot.Running;
    case 'apply':
      return Boolean(target) && target === snapshot.Candidate;
    case 'rollback':
      return Boolean(target) && target !== snapshot.Selected && snapshot.History?.includes(target);
    case 'channel':
      return channels.has(target) && target !== snapshot.Channel;
    default:
      return true;
  }
}

function primaryLabel() {
  if (!snapshot || snapshot.Running) return '打开 DSH Web';
  return snapshot.Selected ? '启动 DSH Web' : '安装并打开 DSH Web';
}

function renderHistory() {
  if (!historyList) return;
  const versions = [...new Set((snapshot?.History ?? []).filter((version) => version.trim()))].slice(0, 3);
  if (versions.length !== historyRows.length || versions.some((version, index) => version !== historyRows[index].version)) {
    if (historyList.contains(document.activeElement)) byId('history-title').focus({ preventScroll: true });
    historyRows = versions.map((version) => {
      const row = byId('history-row').content.firstElementChild.cloneNode(true);
      const button = row.querySelector('button');
      setText(row.querySelector('code'), version);
      button.dataset.target = version;
      button.setAttribute('aria-label', `回退到 ${version}`);
      return { version, row, button, state: row.querySelector('.history-state') };
    });
    historyList.replaceChildren(...historyRows.map(({ row }) => row));
  }
  const empty = byId('history-empty');
  empty.hidden = versions.length > 0;
  setText(empty, snapshot ? '暂无历史版本' : '—');
  for (const { version, state, button } of historyRows) {
    const installed = version === snapshot.Selected;
    const running = snapshot.Running && version === snapshot.Active;
    setText(state, installed ? '已安装' : running ? '运行中' : '');
    state.hidden = !installed && !running;
    button.disabled = !canDispatch('rollback', version);
  }
}

function renderFeedback() {
  const operation = pending?.action || windowAction;
  const remoteActivity = snapshotError || awaitingSnapshot ? '' : snapshot?.Activity;
  const busy = !snapshotError && !awaitingSnapshot && snapshot?.Busy;
  const activity = remoteActivity || (operation ? actions[operation].progress : '') || (busy ? '正在处理…' : '');
  const errors = [];
  if (actionError) errors.push(actionError.text);
  if (snapshotError) {
    const context = snapshot ? '无法刷新状态，当前显示上次读取的信息。' : '无法读取管理器状态。';
    errors.push(`${context}\n${snapshotError}`);
  }
  const detail = snapshot?.Detail || '';
  byId('spinner').hidden = !(operation || busy || (!snapshot && !snapshotError));
  setText(byId('activity'), activity);
  setText(byId('detail'), detail === actionError?.message ? '' : detail);
  setText(byId('feedback-error'), errors.join('\n'));
}

function canFocus(element) {
  return element?.isConnected && !element.disabled && !element.closest('[hidden]');
}

function render() {
  const focused = document.activeElement;
  let state = 'inactive';
  let label = '尚未安装';
  if (snapshotError) {
    state = 'error';
    label = '状态不可用';
  } else if (!snapshot) {
    state = 'waiting';
    label = '正在读取状态…';
  } else if (snapshot.Running) {
    state = 'running';
    label = '运行中';
  } else if (snapshot.Selected) {
    label = '已停止';
  }
  if (status.dataset.state !== state) status.dataset.state = state;
  setText(byId('status-label'), label);
  setText(byId('primary'), primaryLabel());
  setText(byId('address'), snapshot?.Address || '—');
  setText(byId('selected'), snapshot?.Selected || '—');
  setText(byId('active'), snapshot?.Active || (snapshot?.Running ? '未确认' : '—'));
  setText(byId('candidate'), snapshot?.Candidate || '—');

  if (channel) {
    const key = pending?.action === 'channel' ? pending.target : snapshot?.Channel;
    const value = channels.has(key) ? key : '';
    if (channel.value !== value) channel.value = value;
    channel.disabled = !canDispatch('check');
  }
  if (channelLabel) {
    const key = snapshot?.Channel;
    setText(channelLabel, channels.get(key) || key || '—');
    const prepared = Boolean(snapshot?.Candidate);
    candidateInfo.hidden = !prepared;
    byId('apply').hidden = !prepared;
    byId('check').hidden = prepared;
  }

  for (const button of actionButtons) {
    const { action } = button.dataset;
    button.disabled = !canDispatch(action, action === 'apply' ? snapshot?.Candidate : undefined);
  }
  renderHistory();
  renderFeedback();

  if (focused && document.activeElement !== byId('history-title') && !canFocus(focused)) {
    status.focus({ preventScroll: true });
  }
}

function scheduleRefresh(delay) {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refresh, delay);
}

async function refresh() {
  clearTimeout(refreshTimer);
  const number = ++refreshNumber;
  try {
    const value = await Call.ByName(`${bridge}.Snapshot`);
    if (number !== refreshNumber) return;
    if (typeof value?.Active !== 'string' || typeof value.Running !== 'boolean' || typeof value.Busy !== 'boolean') {
      throw new Error('管理器返回的状态无效。');
    }
    snapshot = value;
    snapshotError = '';
  } catch (error) {
    if (number !== refreshNumber) return;
    snapshotError = errorMessage(error);
  }
  awaitingSnapshot = false;
  render();
  scheduleRefresh(document.hidden ? 8000 : pending || snapshot?.Busy ? 500 : 1500);
}

async function dispatch(action, target, expectedActive) {
  const windowCommand = isWindowAction(action);
  const label = action === 'primary' ? primaryLabel() : actions[action].label;
  if (windowCommand) windowAction = action;
  else pending = { action, target };
  actionError = null;
  render();
  try {
    const request = Call.ByName(`${bridge}.Dispatch`, action, target, expectedActive);
    if (!windowCommand) void refresh();
    await request;
  } catch (error) {
    const message = errorMessage(error);
    actionError = { message, text: `${label}失败：${message}` };
  } finally {
    if (windowCommand) {
      windowAction = '';
      render();
    } else {
      pending = null;
      awaitingSnapshot = true;
      render();
      void refresh();
    }
  }
}

function confirmationMessage(action, target) {
  const save = '请先在 DSH Web 中保存工作。';
  switch (action) {
    case 'restart':
      return `重启会暂时中断 DSH Web。${save}`;
    case 'stop':
      return `停止服务后，已打开的 DSH Web 页面将无法连接，直到服务再次启动。${save}`;
    case 'apply':
    case 'rollback': {
      const impact = snapshot.Running ? `切换版本会暂时中断 DSH Web。${save}` : '切换后将启动此版本的 DSH Web。';
      return `将切换到 ${target}。\n\n${impact}`;
    }
    case 'quit':
      return snapshot.Running ? `退出管理器将停止它正在管理的 DSH Web。${save}` : '退出 DSH 管理器并关闭托盘控制。';
    default:
      return '';
  }
}

function requestAction(action, target, trigger) {
  if (!canDispatch(action, target)) return;
  const message = confirmationMessage(action, target);
  if (!message) {
    void dispatch(action, target, snapshot?.Active ?? '');
    return;
  }
  confirmation = { action, target, trigger, active: snapshot.Active, running: snapshot.Running };
  setText(byId('confirm-title'), `确认${actions[action].label}`);
  setText(byId('confirm-message'), message);
  setText(byId('confirm-action'), actions[action].label);
  dialog.returnValue = '';
  dialog.showModal();
}

document.addEventListener('click', (event) => {
  const trigger = event.target.closest('button[data-action]');
  if (!trigger || trigger.disabled) return;
  const { action, target = '' } = trigger.dataset;
  requestAction(action, action === 'apply' ? snapshot?.Candidate : target, trigger);
});

channel?.addEventListener('change', () => requestAction('channel', channel.value, channel));

dialog.querySelector('form').addEventListener('submit', (event) => {
  if (event.submitter?.value !== 'confirm') return;
  event.preventDefault();
  const { action, target, active, running } = confirmation;
  const expectedActive = snapshot?.Active;
  dialog.close('confirm');
  if (active !== expectedActive || running !== snapshot?.Running || !canDispatch(action, target)) {
    actionError = { text: 'DSH Web 状态已变化。请核对当前状态后重试。' };
    render();
    void refresh();
    return;
  }
  void dispatch(action, target, expectedActive);
});

dialog.addEventListener('close', () => {
  if (dialog.open) return;
  const trigger = confirmation?.trigger;
  confirmation = null;
  if (trigger && document.activeElement === document.body) {
    (canFocus(trigger) ? trigger : status).focus({ preventScroll: true });
  }
});

document.addEventListener('visibilitychange', () => scheduleRefresh(document.hidden ? 8000 : 0));
window.addEventListener('focus', () => {
  if (!document.hidden) scheduleRefresh(0);
});

render();
void refresh();
