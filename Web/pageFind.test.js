import test from 'node:test'
import assert from 'node:assert/strict'
import { Editor } from '@tiptap/core'
import { EditorState } from '@tiptap/pm/state'
import { markdownExtensions } from './markdown.js'
import { findTextMatches, PageFind, pageFindKey, pageFindOverlay, restoreFindFocus } from './pageFind.js'

function createState(content) {
  const editor = new Editor({ element: null, extensions: [...markdownExtensions, PageFind], content, contentType: 'markdown' })
  const state = EditorState.create({ doc: editor.state.doc, plugins: editor.extensionManager.plugins })
  editor.destroy()
  return state
}

test('the find command toggles the find bar, including in replace mode', () => {
  const opened = pageFindOverlay('', 'find')
  assert.equal(opened, 'find')
  assert.equal(pageFindOverlay(opened, 'find'), '')
  assert.equal(pageFindOverlay('replace', 'find'), '')
  assert.equal(pageFindOverlay('search', 'find'), 'find')
})

test('find and replace still opens or switches to replace mode', () => {
  assert.equal(pageFindOverlay('', 'replace'), 'replace')
  assert.equal(pageFindOverlay('find', 'replace'), 'replace')
  assert.equal(pageFindOverlay('replace', 'replace'), 'replace')
})

test('find matches literal text case-insensitively across inline formatting with correct document offsets', () => {
  const { doc } = createState('İ A**B**? ab?\n\na\n\nb?')
  const matches = findTextMatches(doc, 'ab?')
  assert.deepEqual(matches, [{ from: 3, to: 6 }, { from: 7, to: 10 }])
  assert.deepEqual(matches.map(({ from, to }) => doc.textBetween(from, to)), ['AB?', 'ab?'])
})

test('a search passage spanning heading lines selects the original text and hard break', () => {
  const { doc } = createState('## **First line**<br>Second line<br><!-- ernest:align center -->')
  const matches = findTextMatches(doc, 'First line Second line')
  assert.deepEqual(matches, [{ from: 1, to: doc.firstChild.nodeSize - 2 }])
  assert.equal(doc.textBetween(matches[0].from, matches[0].to, '', '\n'), 'First line\nSecond line')
  assert.deepEqual(findTextMatches(doc, 'First lineSecond line'), [])
})

test('find decorates every match, wraps navigation both ways, and clears without editing the document', () => {
  let state = createState('Sun moon sun\n\nSUN')
  const doc = state.doc, selection = state.selection
  const run = action => { state = state.apply(state.tr.setMeta(pageFindKey, action)); return pageFindKey.getState(state) }
  const classes = ({ decorations }) => decorations.find().map(({ type }) => type.attrs.class)
  assert.deepEqual(classes(run('sun')), ['find-match find-match-active', 'find-match', 'find-match'])
  const last = run(-1)
  assert.equal(last.index, 2)
  assert.deepEqual(classes(last), ['find-match', 'find-match', 'find-match find-match-active'])
  assert.equal(run(1).index, 0)
  assert.equal(run(1).index, 1)
  assert.equal(run('moon').index, 0)
  assert.deepEqual(classes(run('')), [])
  assert.equal(pageFindKey.getState(state).index, -1)
  assert.equal(state.doc, doc)
  assert.equal(state.selection, selection)
})

test('missing matches have no active range, and highlights update after document edits', () => {
  let state = createState('Moon')
  state = state.apply(state.tr.setMeta(pageFindKey, 'sun'))
  const none = pageFindKey.getState(state)
  assert.equal(none.index, -1)
  assert.deepEqual(none.ranges, [])
  assert.deepEqual(none.decorations.find(), [])
  state = state.apply(state.tr.setMeta(pageFindKey, -1))
  assert.equal(pageFindKey.getState(state).index, -1)
  state = state.apply(state.tr.insertText('Sun ', 1))
  const found = pageFindKey.getState(state)
  assert.deepEqual(found.ranges, [{ from: 1, to: 4 }])
  assert.equal(found.index, 0)
  state = state.apply(state.tr.delete(1, 5))
  assert.equal(pageFindKey.getState(state).index, -1)
  assert.deepEqual(pageFindKey.getState(state).decorations.find(), [])
})

test('dismissing find selects the active match only when focus is outside the editor', () => {
  const state = createState('Sun moon sun')
  const first = state.apply(state.tr.setMeta(pageFindKey, 'sun'))
  const active = first.apply(first.tr.setMeta(pageFindKey, 1))
  const calls = []
  const editor = {
    state: active,
    view: { hasFocus: () => false },
    commands: {
      setTextSelection: range => calls.push(range),
      focus: () => calls.push('focus'),
    },
  }

  restoreFindFocus(editor)
  assert.deepEqual(calls.splice(0), [{ from: 10, to: 13 }, 'focus'])

  editor.view.hasFocus = () => true
  restoreFindFocus(editor)
  assert.deepEqual(calls.splice(0), ['focus'])

  editor.view.hasFocus = () => false
  editor.state = state.apply(state.tr.setMeta(pageFindKey, 'star'))
  restoreFindFocus(editor)
  assert.deepEqual(calls, ['focus'])
})
