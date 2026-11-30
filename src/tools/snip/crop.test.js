import assert from 'node:assert/strict';
import test from 'node:test';
import { imagePoint, selectionBetween } from './crop.js';

test('按预览缩放还原原图像素，支持从右下往左上框选', () => {
  const viewport = { left: 20, top: 10, width: 400, height: 250 };
  const start = imagePoint(320, 210, viewport, 1600, 1000);
  const end = imagePoint(120, 60, viewport, 1600, 1000);
  assert.deepEqual(selectionBetween(start, end), { x: 400, y: 200, width: 800, height: 600 });
});

test('拖出图片时，选区止于实际边界', () => {
  const viewport = { left: 8, top: 12, width: 80, height: 50 };
  const start = imagePoint(-100, -10, viewport, 160, 100);
  const end = imagePoint(104, 150, viewport, 160, 100);
  assert.deepEqual(selectionBetween(start, end), { x: 0, y: 0, width: 160, height: 100 });
});
