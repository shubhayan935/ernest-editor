import test from 'node:test'
import assert from 'node:assert/strict'
import { Editor } from '@tiptap/core'
import { EditorState } from '@tiptap/pm/state'
import { activeOutlineKey, annotationExtensions, canAnchorOutline, changeOutlinePassage, loadAnnotatedMarkdown, outlinePassage } from './annotations.js'
import { markdownExtensions } from './markdown.js'
import { snapshot } from './model.js'
import { clampOutlineWidth, deleteOutlinePoint, editOutlinePoint, fitOutlinePanels, insertOutlinePoint, moveOutlinePoint, outlineWidthLimit } from './outline.js'

const [a, b, c] = ['a', 'b', 'c'].map(id => ({ id, text: id.toUpperCase() }))

test('outline points insert at the end or below a point, edit, and delete without mutating the list', () => {
  assert.deepEqual(insertOutlinePoint([], a), [a])
  const points = [a, c]
  assert.deepEqual(insertOutlinePoint(points, b, a.id), [a, b, c])
  assert.deepEqual(insertOutlinePoint(points, b), [a, c, b])
  assert.deepEqual(editOutlinePoint(points, c.id, ''), [a, { ...c, text: '' }])
  assert.deepEqual(deleteOutlinePoint(points, a.id), [c])
  assert.deepEqual(deleteOutlinePoint([a], a.id), [])
  assert.deepEqual(points, [a, c])
  assert.equal(insertOutlinePoint(points, b, 'missing'), points)
  assert.equal(editOutlinePoint(points, 'missing', 'New'), points)
  assert.equal(deleteOutlinePoint(points, 'missing'), points)
})

test('outline moves to either side of a drop boundary, ignoring no-op or stale drops', () => {
  const all = [a, b, c]
  assert.deepEqual(moveOutlinePoint(all, a.id, c.id, true), [b, c, a])
  assert.deepEqual(moveOutlinePoint(all, c.id, a.id, false), [c, a, b])
  assert.equal(moveOutlinePoint(all, a.id, b.id, false), all)
  assert.equal(moveOutlinePoint(all, a.id, 'missing', true), all)
  assert.equal(moveOutlinePoint(all, c.id, c.id, true), all)
  assert.deepEqual(moveOutlinePoint([], a.id, b.id, false), [])
})

test('outline width reserves draft and comment space and keeps a minimum', () => {
  assert.equal(outlineWidthLimit(1200, 224, true), 392)
  assert.equal(outlineWidthLimit(1200, 224, false), 576)
  assert.equal(outlineWidthLimit(560, 183, true), 200)
  assert.equal(clampOutlineWidth(260, 392), 260)
  assert.equal(clampOutlineWidth(100, 392), 200)
  assert.equal(clampOutlineWidth(800, 392), 392)
})

test('only when all three panels cannot fit, collapse the least recently opened', () => {
  const open = { sidebar: true, comments: true, outline: true }
  assert.equal(fitOutlinePanels(1008, 224, open, ['comments', 'sidebar', 'outline']), null)
  assert.equal(fitOutlinePanels(1007, 224, open, ['comments', 'sidebar', 'outline']), 'comments')
  assert.equal(fitOutlinePanels(900, 224, open, ['outline', 'comments', 'sidebar']), 'outline')
  assert.equal(fitOutlinePanels(900, 224, open, ['sidebar', 'outline', 'comments']), 'sidebar')
  assert.equal(fitOutlinePanels(560, 183, { ...open, outline: false }, []), null)
})

test('panel fitting skips comments while an unsent draft is open', () => {
  const open = { sidebar: true, comments: true, outline: true }
  assert.equal(fitOutlinePanels(900, 224, open, ['comments', 'sidebar', 'outline'], true), 'sidebar')
  assert.equal(fitOutlinePanels(900, 224, open, ['comments', 'outline', 'sidebar'], true), 'outline')
  assert.equal(fitOutlinePanels(900, 224, open, ['comments'], true), 'sidebar')
  assert.equal(fitOutlinePanels(900, 0, { ...open, sidebar: false }, ['comments', 'outline'], true), null)
})

test('passage links coexist with comments and other points, follow text edits, and relink or unlink independently', () => {
  const editor = new Editor({ element: null, extensions: [...markdownExtensions, ...annotationExtensions], content: 'one two three', contentType: 'markdown' })
  let state = EditorState.create({ doc: editor.state.doc, plugins: editor.extensionManager.plugins })
  assert.equal(canAnchorOutline({ state }, { from: 1, to: 1 }), false)
  assert.equal(canAnchorOutline({ state }, { from: 1, to: 99 }), false)
  assert.equal(canAnchorOutline({ state }, { from: 1, to: 4 }), true)
  assert.equal(outlinePassage(state, a.id), null)
  state = state.apply(state.tr.addMark(1, 4, state.schema.marks.comment.create({ thread: 'comment' })))
  state = state.apply(changeOutlinePassage(state, a.id, { from: 1, to: 4 }))
  state = state.apply(changeOutlinePassage(state, b.id, { from: 2, to: 8 }))
  state = state.apply(state.tr.setMeta(activeOutlineKey, a.id))
  assert.equal(activeOutlineKey.getState(state).decorations.find().length > 0, true)
  state = state.apply(state.tr.insertText('0 ', 1))
  assert.deepEqual(outlinePassage(state, a.id), { from: 3, to: 6 })
  state = state.apply(changeOutlinePassage(state, a.id, { from: 11, to: 16 }))
  assert.deepEqual(outlinePassage(state, a.id), { from: 11, to: 16 })
  assert.deepEqual(outlinePassage(state, b.id), { from: 4, to: 10 })
  state = state.apply(changeOutlinePassage(state, a.id, null))
  assert.equal(outlinePassage(state, a.id), null)
  assert.deepEqual(activeOutlineKey.getState(state).decorations.find(), [])
  const saved = snapshot({ state, getMarkdown: () => state.doc.textContent }, [], {}, [a, b])
  assert.deepEqual(saved.outline, [a, b])
  assert.equal(saved.marks.some(mark => mark.type === 'comment'), true)
  const restored = {
    state: EditorState.create({ doc: state.schema.node('doc', null, [state.schema.node('paragraph', null, state.schema.text(saved.text))]) }),
    schema: state.schema,
    commands: { setContent() {} },
    view: { dispatch(tr) { restored.state = restored.state.apply(tr) } },
  }
  loadAnnotatedMarkdown(restored, saved)
  assert.deepEqual(outlinePassage(restored.state, b.id), { from: 4, to: 10 })
  editor.destroy()
})
