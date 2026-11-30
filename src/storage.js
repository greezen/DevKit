export function readIds(key) {
  try {
    const ids = JSON.parse(localStorage.getItem(`devkit.${key}`) || '[]');
    return new Set(Array.isArray(ids) ? ids.filter(id => typeof id === 'string') : []);
  } catch {
    return new Set();
  }
}

export function saveIds(key, ids) {
  try {
    localStorage.setItem(`devkit.${key}`, JSON.stringify([...ids]));
  } catch {
    // Settings still work for the current session when storage is unavailable.
  }
}
