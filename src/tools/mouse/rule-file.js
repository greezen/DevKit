import { toolName } from './defaults.js';
import { actionLabel, normalizeArgument, presetGroups, simulations } from './actions.js';

export const maxRuleBytes = 4 * 1024 * 1024;
export const maxRules = 1024;

const encoder = new TextEncoder();
const presetIds = new Set(Object.values(presetGroups).flatMap(Object.keys));
const integer = (value, max) => Number.isInteger(value) && value >= 0 && value <= max;
// Match Rust's Unicode scalar limits, including astral characters and invalid lone surrogates.
const text = (value, max) => typeof value === 'string' && value.length <= max * 2 &&
  !/[\0\uD800-\uDFFF]/u.test(value) && Array.from(value).length <= max;

function readAction(raw, simulate) {
  const { kind, value, key, modifiers, label, argument } = raw ?? {};
  if (!text(value, 65536) || (label !== undefined && !text(label, 256)) ||
      (argument !== undefined && !text(argument, 4096)) ||
      ((key !== undefined || kind === 'shortcut') && !integer(key, 127)) ||
      ((modifiers !== undefined || kind === 'shortcut') && !integer(modifiers, 31))) {
    throw new Error('动作参数无效');
  }
  if (simulate !== (kind === 'simulate')) throw new Error('模拟触摸板手势与动作必须配套使用');
  const action = { kind, value, key: key ?? 0, modifiers: modifiers ?? 0 };
  switch (kind) {
    case 'preset': {
      if (!presetIds.has(value)) throw new Error('未知预设动作');
      const normalized = normalizeArgument(value, argument);
      if (normalized) action.argument = normalized;
      break;
    }
    case 'simulate':
      if (!Object.hasOwn(simulations, value)) throw new Error('未知模拟动作');
      break;
    case 'shortcut':
      if (encoder.encode(value).length > 256) throw new Error('快捷键名称过长');
      break;
    case 'script':
      if (!value.trim() || encoder.encode(value).length > 65536) throw new Error('脚本为空或超过 64 KiB');
      break;
    default: throw new Error('未知动作类型');
  }
  action.label = actionLabel(action);
  if (!text(action.label, 256)) throw new Error('动作名称过长');
  return action;
}

function readRule(raw, app, ids) {
  const { id, enabled, button, modifiers, trigger, secondary, path, cursor, note } = raw ?? {};
  if (!text(id, 128) || !id || ids.has(id)) throw new Error('规则 ID 无效或重复');
  ids.add(id);
  if (!text(raw.app, 512) || !text(note, 256) || typeof enabled !== 'boolean' || typeof cursor !== 'boolean') {
    throw new Error('应用、备注或开关无效');
  }
  if (!integer(button, 7) || !integer(secondary, 7) || !integer(modifiers, 31) || (!button && !modifiers)) {
    throw new Error('按键或修饰键无效');
  }
  if (trigger === 'chord') {
    if (secondary === button) throw new Error('组合按键不能相同');
  } else if (trigger === 'wheel' || trigger === 'scroll') {
    if (secondary > 3 || (trigger === 'scroll' && button !== 2)) throw new Error('滚轮设置无效');
  } else if (secondary || !['click', 'hold', 'down', 'up', 'draw', 'simulate'].includes(trigger)) {
    throw new Error('手势类型或组合按键无效');
  }
  if (!Array.isArray(path) || (trigger === 'draw' ? path.length < 2 || path.length > 256 : path.length !== 0) ||
      !path.every(point => Array.isArray(point) && point.length === 2 &&
        point.every(n => Number.isFinite(n) && Math.abs(n) <= 1_000_000))) {
    throw new Error('绘图轨迹无效');
  }
  const action = readAction(raw.action, trigger === 'simulate');
  // Never trust the file's scope, enabled flag, or extra fields, particularly for scripts.
  return { id: crypto.randomUUID(), app, enabled: false, button, modifiers, trigger, secondary, path, cursor, note, action };
}

export function parseRuleFile(source, app) {
  if (!text(app, 512)) throw new Error('请选择目标应用');
  if (typeof source !== 'string' || !source.trim()) throw new Error('规则文件为空');
  if (source.length > maxRuleBytes || encoder.encode(source).length > maxRuleBytes) {
    throw new Error('规则文件不能超过 4 MiB');
  }
  let file;
  try {
    file = JSON.parse(source.replace(/^\uFEFF/, ''));
  } catch {
    throw new Error('规则文件不是有效的 JSON');
  }
  if (file?.format !== 'devkit.mouse.v1' || !Array.isArray(file.rules)) throw new Error(`请选择 DevKit ${toolName}规则文件`);
  if (!file.rules.length || file.rules.length > maxRules) throw new Error(`规则文件应包含 1 至 ${maxRules} 条规则`);
  const ids = new Set();
  return file.rules.map((raw, index) => {
    try {
      return readRule(raw, app, ids);
    } catch (error) {
      throw new Error(`第 ${index + 1} 条规则无法导入，${error.message}`);
    }
  });
}
