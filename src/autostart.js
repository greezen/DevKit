// The login item belongs to the OS. Read it on launch and when returning to the app.
export function initAutostart(input, service, notify) {
  let saving = false;
  let revision = 0;

  async function refresh() {
    const current = ++revision;
    try {
      const enabled = await service.isEnabled();
      if (current !== revision) return;
      input.checked = enabled;
      input.indeterminate = false;
      input.disabled = false;
      return enabled;
    } catch {
      if (current !== revision) return;
      input.indeterminate = true;
      input.disabled = true;
      notify('无法读取登录项，请检查系统设置后切回 DevKit。');
    }
  }

  input.addEventListener('change', async () => {
    const enable = input.checked;
    saving = true;
    revision++;
    input.disabled = true;
    try {
      if (enable) await service.enable();
      else await service.disable();
      const enabled = await refresh();
      if (enabled === undefined) return;
      if (enabled !== enable) notify('登录项未更新，请检查系统设置。');
      else notify(enabled ? '登录后将自动在后台启动' : '已关闭登录时自动启动');
    } catch (error) {
      await refresh();
      notify('无法更改登录项，' + (error?.message || String(error)));
    } finally {
      saving = false;
    }
  });
  window.addEventListener('focus', () => { if (!saving) refresh(); });
  refresh();
}
