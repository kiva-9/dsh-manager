import { Call } from '/wails/runtime.js';
import { bindLogs } from './logs.js';

const bridge = 'github.com/kiva-9/dsh-manager/launcher/internal/desktop.Bridge';
const byId = (id) => document.getElementById(id);
const status = byId('service-status');
const channel = byId('channel');
const channelLabel = byId('channel-label');
const candidateInfo = byId('candidate-info');
const historyList = byId('history');
const historyLimit = byId('history-limit');
const dialog = byId('confirm-dialog');
const managerFeedback = byId('manager-feedback');
const copyButton = document.querySelector('[data-action="copyAddress"]');
const actionButtons = [...document.querySelectorAll('button[data-action]')];

const channels = new Map([
  ['latest', 'Latest（默认）'],
  ['alpha', 'Alpha'],
  ['next', 'Next'],
]);

const managerChannels = new Map([
  ['stable', '正式'],
  ['preview', '预览'],
  ['dev', '开发版'],
]);

const actions = {
  primary: { label: '打开 DSH Web', progress: '正在打开 DSH Web…' },
  restart: { label: '重启 DSH Web', progress: '正在重启 DSH Web…' },
  retrySave: { label: '重试保存', progress: '正在保存 DSH 版本…' },
  stop: { label: '停止 DSH Web', progress: '正在停止 DSH Web…' },
  check: { label: '检查更新', progress: '正在检查更新…' },
  apply: { label: '应用更新', progress: '正在应用更新…' },
  channel: { label: '切换更新渠道', progress: '正在保存更新渠道…' },
  historyLimit: { label: '调整历史保留数量', progress: '正在保存历史保留数量…' },
  rollback: { label: '回退版本', progress: '正在回退版本…' },
  quit: { label: '退出管理器', progress: '正在退出管理器…' },
  showMain: { label: '打开管理窗口', progress: '正在打开管理窗口…' },
  hideTray: { label: '关闭速览', progress: '正在关闭速览…' },
  copyAddress: { label: '复制本机地址' },
  managerCheck: { manager: 'check', label: '检查更新', progress: '正在检查启动器更新…' },
  managerDownload: { manager: 'download', label: '下载更新', progress: '正在下载启动器更新…' },
  managerRestart: { manager: 'restart', label: '安装并重启', progress: '正在安装更新并重启启动器…' },
  managerReleases: { manager: 'releases', label: '查看 GitHub Releases', progress: '正在打开 GitHub Releases…' },
};

let snapshot = null;
let snapshotError = '';
let actionError = null;
let managerStatus = null;
let managerStatusError = '';
let managerActionError = null;
let pending = null;
let windowAction = '';
let awaitingSnapshot = false;
let refreshNumber = 0;
let refreshInFlight = null;
let refreshAgain = false;
let refreshTimer;
let copyTimer;
let historyRows = [];
let confirmation = null;

function setText(element, value) {
  if (element.textContent !== value) element.textContent = value;
}

function errorMessage(error) {
  const message = typeof error === 'string' ? error : error?.message;
  return typeof message === 'string' && message.trim() ? message.trim() : '请稍后重试。';
}

function isLocalAction(action) {
  return action === 'showMain' || action === 'hideTray' || action === 'copyAddress';
}

function managerBusy() {
  return !managerStatusError && managerStatus?.Busy;
}

function canDispatchManager(action, target) {
  if (!managerFeedback || managerBusy()) return false;
  if (action === 'managerReleases') return true;
  if (!managerStatus?.Enabled || managerStatusError || snapshot?.Busy) return false;
  if (action === 'managerCheck') return !managerStatus.Ready;
  if (!target || target !== managerStatus.Candidate) return false;
  if (action === 'managerDownload') return !managerStatus.Ready;
  return managerStatus.Ready && Boolean(snapshot) && !snapshotError;
}

function canDispatch(action, target) {
  if (action === 'copyAddress') return !windowAction && Boolean(snapshot?.Address) && !snapshotError;
  if (isLocalAction(action)) return !windowAction;
  if (pending || awaitingSnapshot) return false;
  if (actions[action]?.manager) return canDispatchManager(action, target);
  if (!snapshot || snapshotError || snapshot.Busy || managerBusy()) return false;
  switch (action) {
    case 'primary':
      return !snapshot.Running || Boolean(snapshot.Active);
    case 'restart':
      return snapshot.Running && Boolean(snapshot.Active || snapshot.Selected);
    case 'stop':
      return snapshot.Running;
    case 'retrySave':
      return Boolean(target) && target === snapshot.PendingSave;
    case 'apply':
      return Boolean(target) && target === snapshot.Candidate;
    case 'rollback':
      return Boolean(target) && target !== snapshot.Selected && snapshot.History?.includes(target);
    case 'channel':
      return channels.has(target) && target !== snapshot.Channel;
    case 'historyLimit': {
      const limit = Number(target);
      return Number.isInteger(limit) && limit >= 1 && limit <= snapshot.MaxHistoryLimit && limit !== snapshot.HistoryLimit;
    }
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
  if (snapshot && historyLimit.options.length !== snapshot.MaxHistoryLimit + 1) {
    const options = Array.from({ length: snapshot.MaxHistoryLimit }, (_, index) => {
      const count = index + 1;
      return new Option(`${count} 个`, String(count));
    });
    historyLimit.replaceChildren(historyLimit.options[0], ...options);
  }
  const choice = pending ?? (dialog.open ? confirmation : null);
  const limit = choice?.action === 'historyLimit' ? choice.target : String(snapshot?.HistoryLimit ?? '');
  if (historyLimit.value !== limit) historyLimit.value = limit;
  historyLimit.disabled = !canDispatch('check');
  const versions = snapshot?.History ?? [];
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
  setText(byId('history-message'), snapshot ? '暂无可回退的版本' : snapshotError ? '暂时无法读取历史版本' : '正在读取历史版本…');
  for (const { version, state, button } of historyRows) {
    const installed = version === snapshot.Selected;
    const running = snapshot.Running && version === snapshot.Active;
    setText(state, installed ? '已安装' : running ? '运行中' : '');
    state.hidden = !installed && !running;
    button.disabled = !canDispatch('rollback', version);
  }
}

function renderFeedback() {
  const localAction = pending?.action;
  const operation = (actions[localAction]?.manager ? '' : actions[localAction]?.progress) || actions[windowAction]?.progress;
  const remoteActivity = snapshotError || awaitingSnapshot ? '' : snapshot?.Activity;
  const busy = !snapshotError && !awaitingSnapshot && snapshot?.Busy;
  const activity = remoteActivity || operation || (busy ? '正在处理…' : '');
  const errors = [];
  if (actionError) errors.push(actionError.text);
  if (snapshotError) {
    const context = snapshot ? '无法刷新状态，当前显示上次读取的信息。' : '无法读取管理器状态。';
    errors.push(`${context}\n${snapshotError}`);
  }
  const detail = snapshot?.Detail || '';
  const shownDetail = detail === actionError?.message ? '' : detail;
  const spinning = Boolean(operation || busy || (!snapshot && !snapshotError));
  const pendingSave = snapshot?.PendingSave || '';
  byId('service-feedback').hidden = !(spinning || activity || shownDetail || errors.length || pendingSave);
  byId('pending-save').hidden = !pendingSave;
  setText(byId('pending-save-note'), pendingSave ? '版本 ' + pendingSave + ' 尚未保存' : '');
  byId('spinner').hidden = !spinning;
  setText(byId('activity'), activity);
  setText(byId('detail'), shownDetail);
  setText(byId('feedback-error'), errors.join('\n'));
}

function renderManager() {
  if (!managerFeedback) return;
  const operation = actions[pending?.action];
  const progress = operation?.manager ? operation.progress : '';
  const busy = managerBusy();
  const remoteMessage = managerStatus?.Message;
  const sameError = managerActionError?.message && managerActionError.message === remoteMessage;
  const errors = [];
  if (managerActionError) errors.push(sameError ? remoteMessage : managerActionError.text);
  if (managerStatusError) errors.push(`无法读取启动器更新状态：${managerStatusError}`);

  let message = '正在读取启动器更新状态…';
  if (progress) {
    message = progress;
  } else if (managerStatusError) {
    message = managerStatus ? '当前显示上次读取的信息。' : '';
  } else if (managerStatus) {
    message = (!sameError && remoteMessage) || (
      !managerStatus.Enabled ? '开发版或未签名的构建不支持应用内更新。' :
      busy ? '正在处理启动器更新…' :
      managerStatus.Ready ? '下载完成，可以安装并重启启动器。' :
      managerStatus.Candidate ? '发现可用更新，可以下载。' : ''
    );
    if (managerStatus.Ready && !busy && (!snapshot || snapshotError || snapshot.Busy)) {
      message += ' DSH Web 状态就绪后即可安装。';
    }
  }

  setText(byId('manager-version'), managerStatus?.Version || '—');
  setText(byId('manager-channel'), managerChannels.get(managerStatus?.Channel) || '—');
  setText(byId('manager-candidate'), managerStatus?.Candidate || '—');
  setText(byId('manager-message'), message);
  setText(byId('manager-error'), errors.join('\n'));
  byId('manager-spinner').hidden = !(progress || busy);
  byId('manager-check').hidden = !managerStatus?.Enabled || managerStatus.Ready;
  byId('manager-download').hidden = !managerStatus?.Candidate || managerStatus.Ready;
  byId('manager-restart').hidden = !managerStatus?.Ready;
}

function canFocus(element) {
  return element?.isConnected && !element.disabled && !element.closest('[hidden]');
}

function fallbackFocus(element) {
  const fallback = element?.closest('#manager-update') ? managerFeedback : status;
  fallback.focus({ preventScroll: true });
}

function actionTarget(action, fallback = '') {
  if (action === 'managerDownload' || action === 'managerRestart') return managerStatus?.Candidate || '';
  if (action === 'retrySave') return snapshot?.PendingSave || '';
  return action === 'apply' ? snapshot?.Candidate || '' : fallback;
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
    state = snapshot.Active ? 'running' : 'error';
    label = snapshot.Active ? '运行中' : '未就绪';
  } else if (snapshot.Selected) {
    label = '已停止';
  }
  if (status.dataset.state !== state) status.dataset.state = state;
  setText(byId('status-label'), label);
  setText(byId('primary-label'), primaryLabel());
  setText(byId('address'), snapshot?.Address || '—');
  setText(byId('selected'), snapshot?.Selected || '—');
  setText(byId('active'), snapshot?.Active || (snapshot?.Running ? '未确认' : '—'));
  setText(byId('candidate'), snapshot?.Candidate || '—');
  const prepared = Boolean(snapshot?.Candidate);
  byId('apply').hidden = !prepared;

  if (channel) {
    const key = pending?.action === 'channel' ? pending.target : snapshot?.Channel;
    const value = channels.has(key) ? key : '';
    if (channel.value !== value) channel.value = value;
    channel.disabled = !canDispatch('check');
    byId('candidate').closest('.candidate-field').classList.toggle('has-candidate', prepared);
  }
  if (channelLabel) {
    const key = snapshot?.Channel;
    setText(channelLabel, channels.get(key) || key || '—');
    candidateInfo.hidden = !prepared;
    byId('check').hidden = prepared;
  }

  for (const button of actionButtons) {
    const { action } = button.dataset;
    button.disabled = !canDispatch(action, actionTarget(action));
  }
  renderHistory();
  renderFeedback();
  renderManager();

  if (focused && document.activeElement !== byId('history-title') && !canFocus(focused)) {
    fallbackFocus(focused);
  }
}

function scheduleRefresh(delay) {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refresh, delay);
}

async function readSnapshot() {
  const value = await Call.ByName(`${bridge}.Snapshot`);
  if (typeof value?.Active !== 'string' || typeof value.Running !== 'boolean' || typeof value.Busy !== 'boolean' ||
      typeof value.PendingSave !== 'string' ||
      !Number.isInteger(value.HistoryLimit) || !Number.isInteger(value.MaxHistoryLimit) ||
      value.HistoryLimit < 1 || value.HistoryLimit > value.MaxHistoryLimit) {
    throw new Error('管理器返回的状态无效。');
  }
  return value;
}

async function readManagerStatus() {
  const value = await Call.ByName(`${bridge}.ManagerStatus`);
  if (!['Version', 'Channel', 'Candidate', 'Message', 'Phase'].every((key) => typeof value?.[key] === 'string') ||
      !['Enabled', 'Busy', 'Ready'].every((key) => typeof value[key] === 'boolean')) {
    throw new Error('启动器返回的更新状态无效。');
  }
  return value;
}

async function refreshState() {
  const number = refreshNumber;
  const [service, manager] = await Promise.allSettled([
    readSnapshot(),
    managerFeedback && !actions[pending?.action]?.manager ? readManagerStatus() : null,
  ]);
  // A read started before an operation boundary is not authoritative afterward.
  if (number !== refreshNumber) return;
  if (service.status === 'fulfilled') {
    snapshot = service.value;
    snapshotError = '';
  } else {
    snapshotError = errorMessage(service.reason);
  }
  if (manager.status === 'rejected') {
    managerStatusError = errorMessage(manager.reason);
  } else if (manager.value) {
    managerStatus = manager.value;
    managerStatusError = '';
  }
  awaitingSnapshot = false;
  render();
}

function refresh() {
  clearTimeout(refreshTimer);
  if (refreshInFlight) {
    refreshAgain = true;
    return;
  }
  refreshInFlight = refreshState().finally(() => {
    refreshInFlight = null;
    const busy = pending || snapshot?.Busy || managerBusy();
    scheduleRefresh(refreshAgain ? 0 : document.hidden ? 8000 : busy ? 500 : 1500);
    refreshAgain = false;
  });
}

function showCopiedAddress() {
  clearTimeout(copyTimer);
  copyButton.dataset.copied = '';
  copyButton.title = '已复制本机地址';
  setText(byId('copy-feedback'), '已复制本机地址');
  copyTimer = setTimeout(() => {
    delete copyButton.dataset.copied;
    copyButton.title = '复制本机地址';
    setText(byId('copy-feedback'), '');
  }, 1800);
}

async function dispatch(action, target, expectedActive, expectedRunning) {
  const windowCommand = isLocalAction(action);
  const { manager, label } = actions[action];
  const actionLabel = action === 'primary' ? primaryLabel() : label;
  if (windowCommand) windowAction = action;
  else pending = { action, target };
  if (manager) managerActionError = null;
  else actionError = null;
  render();
  try {
    if (manager) {
      // Let any already-started status read finish, then revalidate the displayed target.
      // New polls skip ManagerStatus until this command settles.
      await refreshInFlight;
      if (!canDispatchManager(action, target) ||
          (manager === 'restart' && (snapshot.Active !== expectedActive || snapshot.Running !== expectedRunning))) {
        throw new Error('更新或 DSH Web 状态已变化，请核对后重试。');
      }
      await Call.ByName(`${bridge}.ManagerAction`, manager, target, manager === 'restart' ? expectedActive : '');
    } else {
      if (!windowCommand) refreshNumber++;
      const request = Call.ByName(`${bridge}.Dispatch`, action, target, expectedActive);
      if (!windowCommand) refresh();
      await request;
      if (action === 'copyAddress') showCopiedAddress();
    }
  } catch (error) {
    const message = errorMessage(error);
    const text = `${actionLabel}失败：${message}`;
    if (manager) managerActionError = { message, text };
    else actionError = { message, text };
  } finally {
    if (windowCommand) {
      windowAction = '';
      render();
    } else {
      pending = null;
      awaitingSnapshot = true;
      refreshNumber++;
      render();
      refresh();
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
    case 'historyLimit':
      return (snapshot.History?.length ?? 0) > Number(target)
        ? `将保留最近 ${target} 个可回退版本。较旧的条目会移出回退列表。`
        : '';
    case 'quit':
      return snapshot.Running ? `退出管理器将停止它正在管理的 DSH Web。${save}` : '退出 DSH 管理器并关闭托盘控制。';
    case 'managerRestart': {
      const impact = snapshot.Running ? `正在运行的官方 DSH Web 将停止。${save}` : '请先保存工作。';
      return `将安装启动器 ${target} 并重启启动器。\n\n${impact}不会更改 DSH Web 的版本或数据。`;
    }
    default:
      return '';
  }
}

function requestAction(action, target, trigger) {
  if (dialog.open || !canDispatch(action, target)) return;
  const message = confirmationMessage(action, target);
  if (!message) {
    void dispatch(action, target, snapshot?.Active ?? '');
    return;
  }
  confirmation = { action, target, trigger, active: snapshot.Active, running: snapshot.Running };
  setText(byId('confirm-title'), `确认${actions[action].label}`);
  setText(byId('confirm-message'), message);
  const confirmAction = byId('confirm-action');
  setText(confirmAction, actions[action].label);
  confirmAction.classList.toggle('danger', action === 'stop' || action === 'quit');
  dialog.returnValue = '';
  dialog.showModal();
}

document.addEventListener('click', (event) => {
  const trigger = event.target.closest('button[data-action]');
  if (!trigger || trigger.disabled) return;
  const { action, target } = trigger.dataset;
  requestAction(action, actionTarget(action, target), trigger);
});

channel?.addEventListener('change', () => requestAction('channel', channel.value, channel));
historyLimit?.addEventListener('change', () => {
  requestAction('historyLimit', historyLimit.value, historyLimit);
  renderHistory();
});

dialog.querySelector('form').addEventListener('submit', (event) => {
  if (event.submitter?.value !== 'confirm') return;
  event.preventDefault();
  if (!confirmation || !dialog.open) return;
  const { action, target, active, running } = confirmation;
  const expectedActive = snapshot?.Active;
  dialog.close('confirm');
  if (active !== expectedActive || running !== snapshot?.Running || !canDispatch(action, target)) {
    if (action === 'managerRestart') {
      managerActionError = { text: '更新或 DSH Web 状态已变化，请核对后重试。' };
    } else {
      actionError = { text: 'DSH Web 状态已变化。请核对当前状态后重试。' };
    }
    render();
    refresh();
    return;
  }
  void dispatch(action, target, expectedActive, running);
});

dialog.addEventListener('close', () => {
  if (dialog.open) return;
  const historyChanged = confirmation?.action === 'historyLimit';
  const trigger = confirmation?.trigger;
  confirmation = null;
  if (historyChanged) renderHistory();
  if (trigger && document.activeElement === document.body) {
    if (canFocus(trigger)) trigger.focus({ preventScroll: true });
    else fallbackFocus(trigger);
  }
});

document.addEventListener('visibilitychange', () => scheduleRefresh(document.hidden ? 8000 : 0));
window.addEventListener('focus', () => {
  if (!document.hidden) scheduleRefresh(0);
});

render();
refresh();
if (byId('logs')) bindLogs((method, ...args) => Call.ByName(`${bridge}.${method}`, ...args));
