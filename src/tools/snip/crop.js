// Convert client coordinates to source pixels, including on scaled or Retina displays.
export function imagePoint(clientX, clientY, bounds, width, height) {
  const clamp = value => Math.max(0, Math.min(1, value));
  return {
    x: Math.round(clamp((clientX - bounds.left) / bounds.width) * width),
    y: Math.round(clamp((clientY - bounds.top) / bounds.height) * height),
  };
}

export function selectionBetween(start, end) {
  return {
    x: Math.min(start.x, end.x), y: Math.min(start.y, end.y),
    width: Math.abs(start.x - end.x), height: Math.abs(start.y - end.y),
  };
}

export async function selectedPng(image, selection) {
  const area = selection || { x: 0, y: 0, width: image.naturalWidth, height: image.naturalHeight };
  const canvas = document.createElement('canvas');
  canvas.width = area.width;
  canvas.height = area.height;
  const context = canvas.getContext('2d');
  if (!context) throw new Error('无法创建图片画布。');
  context.drawImage(image, area.x, area.y, area.width, area.height, 0, 0, area.width, area.height);
  return new Promise((resolve, reject) => {
    canvas.toBlob(blob => blob ? resolve(blob) : reject(new Error('无法导出 PNG 图片。')), 'image/png');
  });
}
