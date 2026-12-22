// All paths use the same 24 px grid so toolbar and navigation controls align.
const paths = {
  mouse: '<rect x="5" y="2" width="14" height="20" rx="7"/><path d="M5 10h14M12 2v8"/>',
  json: '<path d="M9 3H7a2 2 0 0 0-2 2v3c0 2-1 3-3 4 2 1 3 2 3 4v3a2 2 0 0 0 2 2h2m6-18h2a2 2 0 0 1 2 2v3c0 2 1 3 3 4-2 1-3 2-3 4v3a2 2 0 0 1-2 2h-2"/>',
  date: '<rect x="3" y="5" width="18" height="16" rx="3"/><path d="M7 3v4m10-4v4M3 10h18m-13 5h3"/>',
  jwt: '<rect x="4" y="10" width="16" height="11" rx="3"/><path d="M8 10V7a4 4 0 0 1 8 0v3m-4 5v2"/>',
  uuid: '<path d="M5 12a7 7 0 0 1 14 0m-17 0a10 10 0 0 1 20 0M8 17c1-2 0-4 1-6a3.3 3.3 0 0 1 6 1c0 4 .5 6 2 8M5 15c0 1-.5 2-1 3m8-5c0 4-1 6-2.5 8m9-6c0 1.8.6 3 1.4 4"/>',
  hash: '<path d="M10 3 6 21M18 3l-4 18M4 9h16M3 15h16"/>',
  url: '<path d="m10 13 4-4m-5 6-2 2a3.5 3.5 0 0 1-5-5l4-4a3.5 3.5 0 0 1 5 0m2 7a3.5 3.5 0 0 0 5 0l4-4a3.5 3.5 0 0 0-5-5l-2 2" transform="translate(0 0.5)"/>',
  base64: '<path d="m6 7-5 5 5 5m12-10 5 5-5 5m-5-14-3 18"/>',
  scan: '<path d="M8 3H4a1 1 0 0 0-1 1v4m13-5h4a1 1 0 0 1 1 1v4M3 16v4a1 1 0 0 0 1 1h4m8 0h4a1 1 0 0 0 1-1v-4"/><rect x="7" y="7" width="10" height="10" rx="1"/>',
  grid: '<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>',
  star: '<path d="m12 3 2.7 5.6 6.3.9-4.5 4.4 1.1 6.1L12 17l-5.6 3 1.1-6.1L3 9.5l6.3-.9z"/>',
  search: '<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 4.5 4.5"/>',
  sliders: '<path d="M3 6h6m4 0h8M3 12h12m4 0h2M3 18h2m4 0h12"/><circle cx="11" cy="6" r="2"/><circle cx="17" cy="12" r="2"/><circle cx="7" cy="18" r="2"/>',
  shield: '<path d="m12 2.5 8 3v6.2c0 4.5-3.4 7.6-8 9.8-4.6-2.2-8-5.3-8-9.8V5.5z"/><path d="m8.5 12 2.3 2.4 4.6-5"/>',
  panel: '<rect x="3" y="4.5" width="18" height="15" rx="2"/><path d="M9 5v14"/>',
  right: '<path d="m9 5 7 7-7 7"/>',
  down: '<path d="m6 9 6 6 6-6"/>',
  wand: '<path d="m3 21 13-13 3 3L6 24z" transform="translate(1 -3)"/><path d="m12 8 3 3M5 3v4M3 5h4m12-3v4m-2-2h4m-2 11v4m-2-2h4"/>',
  compact: '<path d="M4 8h16M4 16h16m-11-14 3 3 3-3m-6 20 3-3 3 3"/>',
  check: '<path d="m5 12 4.5 4.5L19 7"/>',
  checkCircle: '<circle cx="12" cy="12" r="9"/><path d="m8 12 2.6 2.6L16 9"/>',
  file: '<path d="M6 3h8l4 4v14H6zM14 3v5h4M9 12h6m-6 4h4"/>',
  output: '<path d="m4 6 5 5-5 5m8 1h7"/>',
  eraser: '<path d="m5 15 8-11a2 2 0 0 1 3-.4l4 3a2 2 0 0 1 .4 3L12 20H9l-4-3a1.5 1.5 0 0 1 0-2zm4-5 7 5m-4 5h9"/>',
  copy: '<rect x="8" y="8" width="12" height="13" rx="2"/><path d="M16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3"/>',
  wrap: '<path d="M3 6h18M3 11h14a4 4 0 1 1 0 8h-4m2.5-3L12 19l3.5 3M3 16h4"/>',
  keyboard: '<rect x="2" y="5" width="20" height="14" rx="2"/><path d="M6 9h.1m3.9 0h.1m3.9 0h.1m3.9 0h.1M6 12h.1m3.9 0h.1m3.9 0h.1m3.9 0h.1M8 15h8"/>',
  close: '<path d="m6 6 12 12M18 6 6 18"/>',
  alert: '<circle cx="12" cy="12" r="9"/><path d="M12 7v6m0 3h.01"/>',
  clipboard: '<path d="M9 5H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2h-3"/><rect x="9" y="2" width="6" height="5" rx="1"/>',
  bracesFile: '<path d="M6 3h8l4 4v14H6zM14 3v5h4"/>',
  snippets: '<path d="M13 3 5 14h6l-1 7 9-12h-7l1-6Z"/>',
  package: '<path d="m12 2 9 5v10l-9 5-9-5V7zM3 7l9 5 9-5m-9 5v10m-5-17 10 5"/>'
};

export function icon(name, size = 18) {
  return `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths[name] || paths.package}</svg>`;
}
