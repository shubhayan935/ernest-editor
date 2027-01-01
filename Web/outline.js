export const outlineMinWidth = 200
export const outlineDefaultWidth = 260
export const outlineCommentSpace = 184
const draftWidth = 400

export function fitOutlinePanels(width, leftWidth, open, order, composingComment = false) {
  if (!open.sidebar || !open.comments || !open.outline ||
      width >= leftWidth + draftWidth + outlineCommentSpace + outlineMinWidth) return null
  return order.find(panel => open[panel] && !(composingComment && panel === 'comments')) ??
    (composingComment ? 'sidebar' : 'comments')
}

export function outlineWidthLimit(width, leftWidth, comments) {
  return Math.max(outlineMinWidth, width - leftWidth - draftWidth - (comments ? outlineCommentSpace : 0))
}

export function clampOutlineWidth(width, max) {
  return Math.min(Math.max(outlineMinWidth, width), max)
}

export function insertOutlinePoint(points, point, after) {
  const index = after == null ? points.length : points.findIndex(item => item.id === after) + 1
  return index === 0 && after != null ? points : points.toSpliced(index, 0, point)
}

export function editOutlinePoint(points, id, text) {
  const index = points.findIndex(item => item.id === id)
  if (index < 0 || points[index].text === text) return points
  return points.with(index, { ...points[index], text })
}

export function deleteOutlinePoint(points, id) {
  const index = points.findIndex(item => item.id === id)
  return index < 0 ? points : points.toSpliced(index, 1)
}

export function moveOutlinePoint(points, id, target, after) {
  const from = points.findIndex(item => item.id === id)
  const to = points.findIndex(item => item.id === target)
  if (from < 0 || to < 0 || from === to) return points
  const index = to + Number(after) - Number(from < to)
  if (from === index) return points
  return points.toSpliced(from, 1).toSpliced(index, 0, points[from])
}
