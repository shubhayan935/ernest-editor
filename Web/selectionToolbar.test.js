import test from 'node:test'
import assert from 'node:assert/strict'
import { Editor } from '@tiptap/core'
import TaskItem from '@tiptap/extension-task-item'
import TaskList from '@tiptap/extension-task-list'
import { loadAnnotatedMarkdown } from './annotations.js'
import { markdownExtensions } from './markdown.js'
import { convertBlockStyle, isMathBlockSelection, observeSelectionToolbar, selectedBlockStyle, selectedTextCounts } from './selectionToolbar.js'

function createEditor(text) {
  return new Editor({
    element: null,
    extensions: [...markdownExtensions, TaskList, TaskItem.configure({ nested: true })],
    content: { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text }] }] },
  })
}

test('the selection count includes all selected spaces but no unselected text', () => {
  const editor = createEditor('Before One  two After')
  editor.commands.setTextSelection({ from: 17, to: 7 })
  assert.deepEqual(selectedTextCounts(editor.state), { words: 2, characters: 10 })

  editor.commands.setTextSelection({ from: 11, to: 13 })
  assert.deepEqual(selectedTextCounts(editor.state), { words: 0, characters: 2 })
  editor.commands.setTextSelection(11)
  assert.equal(selectedTextCounts(editor.state), null)
  editor.destroy()
})

test('the selection count treats emoji and combining sequences as single characters', () => {
  const text = '👍 👩‍💻 e\u0301'
  const editor = createEditor(text)
  editor.commands.setTextSelection({ from: 1, to: text.length + 1 })
  assert.deepEqual(selectedTextCounts(editor.state), { words: 3, characters: 5 })
  editor.destroy()
})

test('the selection count treats hard breaks and paragraph boundaries as single characters', () => {
  const editor = createEditor('unused')
  const { paragraph, hardBreak } = editor.schema.nodes
  const doc = editor.schema.topNodeType.create(null, [
    paragraph.create(null, editor.schema.text('One')),
    paragraph.create(null, [editor.schema.text('Two'), hardBreak.create(), editor.schema.text('three')]),
  ])
  editor.commands.setContent(doc.toJSON())
  editor.commands.setTextSelection({ from: 2, to: doc.content.size - 1 })
  assert.deepEqual(selectedTextCounts(editor.state), { words: 3, characters: 12 })

  const { selection } = editor.state
  const shorterDoc = editor.schema.topNodeType.create(null, paragraph.create(null, editor.schema.text('Hi')))
  assert.equal(selectedTextCounts({ doc: shorterDoc, selection }), null)
  editor.destroy()
})

test('the selection count includes the plain-text form of inline math', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: 'Before area $x^2$ now After' })
  const { doc } = editor.state
  assert.equal(doc.firstChild.child(1).type.name, 'inlineMath')
  editor.commands.setTextSelection({ from: 1 + 'Before '.length, to: doc.content.size - 1 - ' After'.length })
  assert.deepEqual(selectedTextCounts(editor.state), { words: 3, characters: 14 })
  editor.destroy()
})

test('the toolbar remeasures the same selection when editor layout or viewport changes', () => {
  const layout = [{}, {}, {}]
  const observed = []
  let layoutChange, x = 180
  const viewport = Object.assign(new EventTarget(), {
    innerWidth: 800,
    ResizeObserver: class {
      constructor(callback) { layoutChange = callback }
      observe(element) { observed.push(element) }
      disconnect() { observed.length = 0 }
    },
  })
  const toolbar = { ownerDocument: { defaultView: viewport }, offsetHeight: 33, style: {} }
  const editor = createEditor('Words in a paragraph with at least thirty characters.')
  editor.commands.setTextSelection({ from: 10, to: 30 })
  const editorView = { get state() { return editor.state }, coordsAtPos: pos => ({ left: x + pos, right: x + pos, top: 160 }) }
  const stop = observeSelectionToolbar(editorView, toolbar, layout)
  assert.deepEqual(toolbar.style, { left: '200px', top: '121px', visibility: '' })
  assert.deepEqual(observed, [...layout, toolbar])

  x += 80
  layoutChange()
  assert.equal(toolbar.style.left, '280px')

  viewport.innerWidth = 400
  viewport.dispatchEvent(new Event('resize'))
  assert.equal(toolbar.style.left, '255px')
  toolbar.offsetWidth = 320
  layoutChange()
  assert.equal(toolbar.style.left, '232px')
  toolbar.offsetWidth = 0
  layoutChange()
  stop()
  assert.deepEqual(observed, [])
  x = 140
  viewport.dispatchEvent(new Event('resize'))
  assert.equal(toolbar.style.left, '255px')
  editor.destroy()
})

test('the taller text toolbar stays clear of selections near the top of the editor', () => {
  const viewport = Object.assign(new EventTarget(), {
    innerWidth: 800,
    ResizeObserver: class { observe() {} disconnect() {} },
  })
  const scroller = { getBoundingClientRect: () => ({ top: 52, bottom: 400 }) }
  const toolbar = { ownerDocument: { defaultView: viewport }, offsetHeight: 53, style: {} }
  const editor = createEditor('Words in a paragraph')
  editor.commands.setTextSelection({ from: 1, to: 6 })
  let top = 80
  const editorView = { get state() { return editor.state }, coordsAtPos: () => ({ left: 180, right: 180, top, bottom: top + 24 }) }
  const stop = observeSelectionToolbar(editorView, toolbar, [scroller])
  assert.equal(toolbar.style.top, '110px')
  top = 160
  viewport.dispatchEvent(new Event('resize'))
  assert.equal(toolbar.style.top, '101px')
  stop()
  editor.destroy()
})

test('the toolbar does not measure stale endpoints after restoring a shorter snapshot', () => {
  const editor = createEditor('Words in a paragraph with at least thirty characters.')
  editor.commands.setTextSelection({ from: 10, to: 30 })
  const viewport = Object.assign(new EventTarget(), {
    innerWidth: 800,
    ResizeObserver: class { observe() {} disconnect() {} },
  })
  const toolbar = { ownerDocument: { defaultView: viewport }, style: {} }
  const measured = []
  const editorView = {
    get state() { return editor.state },
    coordsAtPos(pos) {
      measured.push(editor.state.doc.resolve(pos).pos)
      return { left: 180, right: 180, top: 160 }
    },
  }
  const stop = observeSelectionToolbar(editorView, toolbar, [])
  assert.deepEqual(measured, [10, 30])
  loadAnnotatedMarkdown(editor, { text: 'Hi' })
  assert.equal(editor.state.selection.empty, true)
  viewport.dispatchEvent(new Event('resize'))
  assert.equal(toolbar.style.visibility, 'hidden')
  assert.deepEqual(measured, [10, 30])
  stop()
  editor.destroy()
})

test('the block picker converts the whole block while keeping the highlighted text selected', () => {
  const editor = createEditor('An example')
  editor.commands.setTextSelection({ from: 4, to: 11 })
  for (const [id, type] of [
    ['block1', 'heading'], ['block2', 'heading'], ['block3', 'heading'],
    ['block5', 'bulletList'], ['block6', 'orderedList'], ['block4', 'taskList'],
    ['block7', 'blockquote'], ['block8', 'codeBlock'], ['block0', 'paragraph'],
  ]) {
    assert.equal(convertBlockStyle(editor, id, { focus: false }), true)
    assert.equal(editor.state.doc.firstChild.type.name, type)
    assert.equal(selectedBlockStyle(editor.state), id)
    const { doc, selection: { from, to } } = editor.state
    assert.equal(doc.textBetween(from, to), 'example')
    assert.equal(doc.textContent, 'An example')
  }
  assert.equal(convertBlockStyle(editor, 'block0', { focus: false }), false)
  editor.destroy()
})

test('a mixed range can convert to a common style without restyling unselected blocks', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: 'Before\n\n# One\n\nTwo\n\nAfter' })
  editor.commands.setTextSelection({ from: 10, to: 17 })
  assert.equal(selectedBlockStyle(editor.state), null)
  assert.equal(convertBlockStyle(editor, 'block5', { focus: false }), true)
  assert.deepEqual(editor.state.doc.content.content.map(node => [node.type.name, node.textContent]),
    [['paragraph', 'Before'], ['bulletList', 'OneTwo'], ['paragraph', 'After']])
  assert.equal(selectedBlockStyle(editor.state), 'block5')
  editor.destroy()
})

test('math conversion uses the full block as LaTeX instead of replacing only the selected text', () => {
  const editor = createEditor('x^2 + y^2')
  editor.commands.setTextSelection({ from: 5, to: 8 })
  assert.equal(convertBlockStyle(editor, 'mathBlock', { focus: false }), true)
  assert.equal(editor.state.doc.firstChild.type.name, 'mathBlock')
  assert.equal(editor.state.doc.firstChild.attrs.latex, 'x^2 + y^2')
  assert.equal(editor.state.doc.lastChild.type.name, 'paragraph')
  assert.equal(isMathBlockSelection(editor.state.selection), true)
  assert.equal(selectedBlockStyle(editor.state), 'mathBlock')
  editor.destroy()
})

test('converting to math retains the page scroll position across the document update', () => {
  const editor = createEditor('x^2 + y^2')
  const scroller = { scrollTop: 12 }
  editor.commands.setTextSelection({ from: 1, to: 4 })
  editor.on('update', () => { scroller.scrollTop += 29 })
  assert.equal(convertBlockStyle(editor, 'mathBlock', { focus: false, scroller }), true)
  assert.equal(scroller.scrollTop, 12)
  assert.equal(selectedBlockStyle(editor.state), 'mathBlock')
  editor.destroy()
})

test('a selected math block anchors the picker and converts edited LaTeX back to text or code', () => {
  const editor = createEditor('unused')
  const latex = '\\frac{a}{b}\n\nx^2'
  loadAnnotatedMarkdown(editor, { text: 'Before\n\n$$\nold\n$$\n\nAfter' })
  const from = editor.state.doc.firstChild.nodeSize
  editor.commands.setNodeSelection(from)
  editor.view.dispatch(editor.state.tr.setNodeAttribute(from, 'latex', latex))
  assert.equal(selectedBlockStyle(editor.state), 'mathBlock')
  assert.equal(selectedTextCounts(editor.state), null)
  const viewport = Object.assign(new EventTarget(), {
    innerWidth: 800,
    ResizeObserver: class { observe() {} disconnect() {} },
  })
  const toolbar = { ownerDocument: { defaultView: viewport }, style: {} }
  const editorView = {
    get state() { return editor.state },
    nodeDOM(pos) {
      assert.equal(pos, from)
      return { getBoundingClientRect: () => ({ left: 200, right: 600, top: 180, bottom: 240 }) }
    },
  }
  const stop = observeSelectionToolbar(editorView, toolbar, [])
  assert.deepEqual(toolbar.style, { left: '400px', top: '141px', visibility: '' })
  stop()

  assert.equal(convertBlockStyle(editor, 'block0', { focus: false }), true)
  assert.equal(selectedBlockStyle(editor.state), 'block0')
  assert.equal(editor.state.doc.child(1).textBetween(0, editor.state.doc.child(1).content.size, '', '\n'), '\\frac{a}{b}\nx^2')
  assert.equal(convertBlockStyle(editor, 'mathBlock', { focus: false }), true)
  editor.view.dispatch(editor.state.tr.setNodeAttribute(from, 'latex', latex))
  assert.equal(convertBlockStyle(editor, 'block8', { focus: false }), true)
  assert.equal(selectedBlockStyle(editor.state), 'block8')
  assert.equal(editor.state.doc.child(1).textContent, latex)
  assert.equal(editor.state.doc.firstChild.textContent, 'Before')
  assert.equal(editor.state.doc.lastChild.textContent, 'After')
  editor.destroy()
})

test('multiline math conversions retain their content and block style through Markdown save and reload', () => {
  for (const id of ['block0', 'block1', 'block2', 'block3', 'block4', 'block5', 'block6', 'block7', 'block8']) {
    const editor = createEditor('unused')
    loadAnnotatedMarkdown(editor, { text: '$$\n\\frac{a}{b}\n\nx^2\n$$' })
    editor.commands.setNodeSelection(0)
    assert.equal(convertBlockStyle(editor, id, { focus: false }), true)
    const converted = editor.state.doc
    assert.equal(selectedBlockStyle(editor.state), id)
    loadAnnotatedMarkdown(editor, { text: editor.getMarkdown() })
    assert.ok(editor.state.doc.eq(converted), id)
    editor.destroy()
  }
})

test('converting a paragraph to code keeps inline LaTeX even outside the highlight', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: 'Alpha $x^2$ omega\n\nLeave $y$ alone' })
  editor.commands.setTextSelection({ from: 1, to: 6 })
  assert.equal(convertBlockStyle(editor, 'block8', { focus: false }), true)
  assert.equal(editor.state.doc.firstChild.type.name, 'codeBlock')
  assert.equal(editor.state.doc.firstChild.textContent, 'Alpha x^2 omega')
  assert.equal(editor.state.doc.lastChild.child(1).type.name, 'inlineMath')
  editor.destroy()
})

test('a mixed table and paragraph selection keeps inline math in cells that cannot become code', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: '| Math |\n| --- |\n| $x^2$ |\n\nCode $y^2$' })
  const table = editor.state.doc.firstChild
  table.descendants((node, pos) => {
    if (node.type.name === 'inlineMath') editor.commands.setTextSelection({ from: pos + 1, to: editor.state.doc.content.size - 1 })
  })
  assert.equal(convertBlockStyle(editor, 'block8', { focus: false }), true)
  assert.ok(editor.state.doc.firstChild.eq(table))
  assert.equal(editor.state.doc.lastChild.type.name, 'codeBlock')
  assert.equal(editor.state.doc.lastChild.textContent, 'Code y^2')
  editor.destroy()
})

test('turning a nested bullet into text leaves its siblings under the same parent item', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: '- parent\n  - first\n  - selected\n  - last\n- next' })
  editor.state.doc.descendants((node, pos) => {
    if (node.isText && node.text === 'selected') editor.commands.setTextSelection({ from: pos, to: pos + node.nodeSize })
  })
  assert.equal(convertBlockStyle(editor, 'block0', { focus: false }), true)
  const list = editor.state.doc.firstChild
  assert.equal(editor.state.doc.childCount, 1)
  assert.equal(list.childCount, 2)
  assert.deepEqual(list.firstChild.content.content.map(node => [node.type.name, node.textContent]),
    [['paragraph', 'parent'], ['bulletList', 'first'], ['paragraph', 'selected'], ['bulletList', 'last']])
  assert.equal(list.lastChild.textContent, 'next')
  assert.equal(selectedBlockStyle(editor.state), 'block0')
  editor.destroy()
})

test('turning a nested list heading into text converts the lifted heading to a paragraph', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: '- parent\n  - first\n  - selected\n\n    ## heading\n  - last' })
  editor.state.doc.descendants((node, pos) => {
    if (node.type.name === 'heading') editor.commands.setTextSelection({ from: pos + 1, to: pos + node.nodeSize - 1 })
  })
  assert.equal(convertBlockStyle(editor, 'block0', { focus: false }), true)
  const parent = editor.state.doc.firstChild.firstChild
  assert.deepEqual(parent.content.content.map(node => [node.type.name, node.textContent]),
    [['paragraph', 'parent'], ['bulletList', 'firstselected'], ['paragraph', 'heading'], ['bulletList', 'last']])
  assert.equal(selectedBlockStyle(editor.state), 'block0')
  editor.destroy()
})

test('a mixed code conversion preserves existing language attributes and the full selection', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: 'Before\n\n```javascript\nlet x = 1\n```\n\nAfter' })
  editor.commands.setTextSelection({ from: 2, to: editor.state.doc.content.size - 2 })
  assert.equal(convertBlockStyle(editor, 'block8', { focus: false }), true)
  assert.deepEqual(editor.state.doc.content.content.map(node => [node.type.name, node.attrs.language, node.textContent]),
    [['codeBlock', null, 'Before'], ['codeBlock', 'javascript', 'let x = 1'], ['codeBlock', null, 'After']])
  const { doc, selection: { from, to } } = editor.state
  assert.equal(doc.textBetween(from, to, '|'), 'efore|let x = 1|Afte')
  editor.destroy()
})

test('a mixed checklist conversion preserves existing checked states', () => {
  const editor = createEditor('unused')
  loadAnnotatedMarkdown(editor, { text: '- [x] done\n- [ ] pending\n\nplain' })
  editor.commands.setTextSelection({ from: 3, to: editor.state.doc.content.size - 1 })
  assert.equal(convertBlockStyle(editor, 'block4', { focus: false }), true)
  const items = []
  editor.state.doc.descendants(node => {
    if (node.type.name === 'taskItem') items.push([node.attrs.checked, node.textContent])
  })
  assert.deepEqual(items, [[true, 'done'], [false, 'pending'], [false, 'plain']])
  assert.equal(selectedBlockStyle(editor.state), 'block4')
  editor.destroy()
})
