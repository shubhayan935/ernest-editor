import test from 'node:test'
import assert from 'node:assert/strict'
import { Mapping, StepMap } from '@tiptap/pm/transform'
import { canvasConnectionDrop, deleteCanvasSelection, isPageOrChild, layoutCanvas, mapCommentRange, menuPosition, pageBreadcrumbs, parentOf, removePageFromTrail, reorderTabs, slashMenuPosition, splitSearch, tabCycleTarget, todoDropPage } from './model.js'

test('bracket hints are separate from search words', () => {
  assert.deepEqual(splitSearch('[discussion] apple'), { query: 'apple', hint: 'discussion' })
  assert.deepEqual(splitSearch('a [half'), { query: 'a [half', hint: '' })
})

test('tab cycling follows tab order and wraps in both directions', () => {
  const tabs = ['a', 'b', 'c']
  assert.equal(tabCycleTarget(tabs, 'b', -1), 'a')
  assert.equal(tabCycleTarget(tabs, 'b', 1), 'c')
  assert.equal(tabCycleTarget(tabs, 'a', -1), 'c')
  assert.equal(tabCycleTarget(tabs, 'c', 1), 'a')
  assert.equal(tabCycleTarget([], '', 1), undefined)
})

test('a nested document points to its parent page', () => {
  assert.equal(parentOf('Drafts/Essays/Walking.md'), 'Drafts/Essays.md')
  assert.equal(parentOf('Drafts.md'), '')
})

test('breadcrumbs end with the nested page’s live title and omit root pages', () => {
  assert.deepEqual(pageBreadcrumbs('', ''), [])
  assert.deepEqual(pageBreadcrumbs('Drafts.md', 'Drafts'), [])
  assert.deepEqual(pageBreadcrumbs('Drafts/Essays/Walking.md', 'Walking outside'), [
    { id: 'Drafts.md', name: 'Drafts' },
    { id: 'Drafts/Essays.md', name: 'Essays' },
    { id: 'Drafts/Essays/Walking.md', name: 'Walking outside' },
  ])
  assert.deepEqual(pageBreadcrumbs('Drafts/Walking.md', '').at(-1), { id: 'Drafts/Walking.md', name: 'Untitled' })
  assert.deepEqual(pageBreadcrumbs('Draft Notes/Essays/Walking Outside.md', 'Walking/Outside', [
    { id: 'Draft Notes.md', title: 'Draft:Notes' },
  ]), [
    { id: 'Draft Notes.md', name: 'Draft:Notes' },
    { id: 'Draft Notes/Essays.md', name: 'Essays' },
    { id: 'Draft Notes/Essays/Walking Outside.md', name: 'Walking/Outside' },
  ])
})


test('sidebar drops change TODO membership only when coming from the opposite section', () => {
  const pages = [{ id: 'A.md', todo: false }, { id: 'B.md', todo: true }]
  assert.equal(todoDropPage(pages, { id: 'A.md', fromTodo: false }, true), 'A.md')
  assert.equal(todoDropPage(pages, { id: 'B.md', fromTodo: true }, false), 'B.md')
  assert.equal(todoDropPage(pages, { id: 'B.md', fromTodo: false }, false), undefined)
  assert.equal(todoDropPage(pages, { id: 'B.md', fromTodo: false }, true), undefined)
  assert.equal(todoDropPage(pages, { id: 'B.md', fromTodo: true }, true), undefined)
  assert.equal(todoDropPage(pages, { id: 'Missing.md', fromTodo: false }, true), undefined)
  assert.equal(todoDropPage(pages, null, true), undefined)
})


test('deleting a page affects its own tabs and descendants, not similar names', () => {
  const tabs = ['Draft.md', 'Draft/Part.md', 'Draft/Part/Notes.md', 'Drafts.md', 'Drafts/Part.md']
  assert.deepEqual(tabs.filter(id => isPageOrChild(id, 'Draft.md')), tabs.slice(0, 3))
})

test('deleting a page keeps the exact visit or falls back to a surviving neighbor', () => {
  const trail = ['A.md', 'B.md', 'A.md', 'B/Child.md', 'C.md']
  assert.deepEqual(removePageFromTrail(trail, 0, 'B.md'), { trail: ['A.md', 'A.md', 'C.md'], index: 0 })
  assert.deepEqual(removePageFromTrail(trail, 2, 'B.md'), { trail: ['A.md', 'A.md', 'C.md'], index: 1 })
  assert.deepEqual(removePageFromTrail(trail, 2, 'A.md'), { trail: ['B.md', 'B/Child.md', 'C.md'], index: 0 })
  assert.deepEqual(removePageFromTrail(trail, 0, 'A.md'), { trail: ['B.md', 'B/Child.md', 'C.md'], index: 0 })
  assert.deepEqual(removePageFromTrail(['A.md'], 0, 'A.md'), { trail: [], index: -1 })
})

test('context menus open at the click and flip away from window edges', () => {
  assert.deepEqual(menuPosition({ x: 50, y: 80 }, 170, 220, 560, 430), { left: 50, top: 80, origin: '0px 0px' })
  assert.deepEqual(menuPosition({ x: 540, y: 400 }, 170, 220, 560, 430), { left: 370, top: 180, origin: '170px 220px' })
  assert.deepEqual(menuPosition({ x: 1, y: 2 }, 170, 220, 560, 430), { left: 8, top: 8, origin: '0px 0px' })
})

test('slash menus open below when the rendered results fit and otherwise flip above', () => {
  const line = { left: 125, top: 325, bottom: 345 }
  assert.deepEqual(slashMenuPosition(line, line, 326, 60, 560, 430), { left: 125, top: 353, maxHeight: 60 })
  assert.deepEqual(slashMenuPosition(line, line, 326, 286, 560, 430), { left: 125, top: 31, maxHeight: 286 })
})

test('slash menus stay outside a wrapped query and clamp to the viewport edges', () => {
  const start = { left: 510, top: 155, bottom: 175 }
  const caret = { left: 80, top: 180, bottom: 200 }
  assert.deepEqual(slashMenuPosition(start, caret, 326, 286, 560, 430), { left: 222, top: 208, maxHeight: 210 })
  assert.deepEqual(slashMenuPosition({ ...start, left: 5 }, caret, 326, 286, 560, 345), { left: 12, top: 12, maxHeight: 135 })
})

test('draft anchors follow text edits without absorbing boundary insertions or replacements', () => {
  const map = (...steps) => ({ mapping: new Mapping(steps.map(step => new StepMap(step))) })
  const anchor = { from: 3, to: 8 }
  assert.deepEqual(mapCommentRange(anchor, [map([1, 0, 2]), map([5, 0, 1], [11, 0, 2])]), { from: 6, to: 11 })
  assert.equal(mapCommentRange(anchor, [map([3, 5, 2])]), null)
})

test('tabs move only once the drag crosses the target midpoint in its direction', () => {
  const tabs = ['a', 'b', 'c']
  assert.equal(reorderTabs(tabs, 'a', 'b', false), tabs)
  assert.deepEqual(reorderTabs(tabs, 'a', 'b', true), ['b', 'a', 'c'])
  assert.equal(reorderTabs(tabs, 'c', 'a', true), tabs)
  assert.deepEqual(reorderTabs(tabs, 'c', 'a', false), ['c', 'a', 'b'])
  assert.equal(reorderTabs(tabs, 'x', 'b', true), tabs)
})

test('canvas deletion removes selected boxes and their connections together', () => {
  const nodes = [{ id: 'a', selected: true }, { id: 'b' }, { id: 'c' }]
  const edges = [{ source: 'a', target: 'b' }, { source: 'b', target: 'c', selected: true }, { source: 'c', target: 'b' }]
  assert.deepEqual(deleteCanvasSelection(nodes, edges), { nodes: nodes.slice(1), edges: edges.slice(2) })
})

test('a source arrow released on empty canvas retains its handle and release coordinates', () => {
  const pane = { ownerDocument: { elementFromPoint: (x, y) => x === 17 && y === 24 ? pane : null } }
  const pointer = { clientX: 17, clientY: 24 }
  const state = { isValid: null, fromHandle: { type: 'source', nodeId: 'a', id: 'out' } }
  const drop = { point: { x: 17, y: 24 }, connection: { source: 'a', sourceHandle: 'out' } }
  assert.deepEqual(canvasConnectionDrop({ type: 'mouseup', ...pointer }, state, pane), drop)
  assert.deepEqual(canvasConnectionDrop({ type: 'touchend', changedTouches: [pointer] }, state, pane), drop)
})

test('canvas does not create a box on a completed, canceled or non-pane drop', () => {
  const pane = { ownerDocument: { elementFromPoint: x => x === 1 ? pane : x === 2 ? {} : null } }
  const event = { type: 'mouseup', clientX: 1, clientY: 2 }
  const state = { isValid: false, fromHandle: { type: 'source', nodeId: 'a' } }
  assert.equal(canvasConnectionDrop(event, { ...state, isValid: true }, pane), undefined)
  assert.equal(canvasConnectionDrop(event, { ...state, fromHandle: { type: 'target' } }, pane), undefined)
  assert.equal(canvasConnectionDrop(event, { ...state, fromHandle: null }, pane), undefined)
  assert.equal(canvasConnectionDrop({ ...event, type: 'mousemove' }, state, pane), undefined)
  assert.equal(canvasConnectionDrop({ type: 'touchend', changedTouches: [] }, state, pane), undefined)
  assert.equal(canvasConnectionDrop({ ...event, clientX: 2 }, state, pane), undefined)
  assert.equal(canvasConnectionDrop({ ...event, clientX: 3 }, state, pane), undefined)
  assert.equal(canvasConnectionDrop(event, state, null), undefined)
})

test('diagram layout keeps boxes distinct and connected children to the right', () => {
  const nodes = [{ id: 'a', width: 280 }, { id: 'b' }, { id: 'c' }, { id: 'd' }]
  const arranged = layoutCanvas(nodes, [{ source: 'a', target: 'b' }, { source: 'a', target: 'c' }])
  const [a, b, c, d] = nodes.map(node => arranged.find(item => item.id === node.id).position)
  assert.ok(b.x > a.x + 280)
  assert.equal(b.x, c.x)
  assert.ok(c.y > b.y)
  assert.ok(d.y > a.y)
})
