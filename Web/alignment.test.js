import test from 'node:test'
import assert from 'node:assert/strict'
import { Editor } from '@tiptap/core'
import TaskList from '@tiptap/extension-task-list'
import { closeHistory, history, redo, undo } from '@tiptap/pm/history'
import { DOMSerializer } from '@tiptap/pm/model'
import { alignments, isImageSelection, selectedTextAlignments } from './alignment.js'
import { externalizeInlineImages, imageDisplayURL, replaceInlineImages } from './imageAssets.js'
import { draggedImageWidth, LocalImage } from './localImage.js'
import { AlignedTaskItem, markdownExtensions } from './markdown.js'
import { hasSelectionToolbar, observeSelectionToolbar } from './selectionToolbar.js'

function createEditor(content) {
  return new Editor({
    element: null,
    extensions: [...markdownExtensions, LocalImage.configure({ allowBase64: true }), TaskList, AlignedTaskItem.configure({ nested: true })],
    content,
    contentType: typeof content === 'string' ? 'markdown' : undefined,
  })
}

function roundTrip(editor, expected = editor.state.doc) {
  const markdown = editor.getMarkdown()
  const reopened = createEditor(markdown)
  assert.deepEqual(reopened.getJSON(), expected.toJSON(), markdown)
  reopened.destroy()
  return markdown
}

test('paragraphs and headings round-trip all four alignments with Markdown inline content', () => {
  const blocks = alignments.flatMap(textAlign => ['paragraph', 'heading'].map(type => ({
    type, attrs: { textAlign: textAlign === 'left' ? null : textAlign, ...(type === 'heading' ? { level: 2 } : {}) },
    content: [{ type: 'text', text: type, marks: [{ type: 'italic' }] }, { type: 'text', text: ' aligned' }],
  })))
  const editor = createEditor({ type: 'doc', content: blocks })
  const markdown = roundTrip(editor)
  assert.match(markdown, /^\*paragraph\* aligned\n\n## \*heading\* aligned\n\n/)
  assert.doesNotMatch(markdown, /ernest:align left/)
  const serializer = DOMSerializer.fromSchema(editor.schema)
  assert.equal(serializer.nodes.heading(editor.state.doc.lastChild)[1].style, 'text-align: justify')
  editor.destroy()
})

test('empty aligned text blocks and aligned text inside lists, tasks, quotes, and tables survive reopening', () => {
  for (const markdown of [
    '&nbsp;<!-- ernest:align center -->\n\n## <!-- ernest:align right -->',
    'line  \n&nbsp;<!-- ernest:align center -->',
    '- Item<!-- ernest:align center -->\n- Next',
    '1. Item<!-- ernest:align right -->',
    '- [ ] Task<!-- ernest:align justify -->',
    '> Quoted<!-- ernest:align right -->',
    '| Header<!-- ernest:align right --> |\n| --- |\n| $x$<!-- ernest:align justify --> |',
  ]) {
    const editor = createEditor(markdown)
    const found = []
    editor.state.doc.descendants(node => {
      if (node.attrs.textAlign && node.attrs.textAlign !== 'left') found.push(node.attrs.textAlign)
    })
    assert.equal(found.length, markdown.match(/ernest:align/g).length, markdown)
    roundTrip(editor)
    editor.destroy()
  }
})

test('headings with hard breaks reopen as one heading with the original alignment', () => {
  const editor = createEditor({ type: 'doc', content: [{
    type: 'heading', attrs: { level: 2, textAlign: 'center' }, content: [
      { type: 'text', text: 'First line', marks: [{ type: 'bold' }] },
      { type: 'hardBreak' },
      { type: 'text', text: 'Second line' },
      { type: 'hardBreak' },
    ],
  }] })
  assert.equal(roundTrip(editor), '## **First line**<br>Second line<br><!-- ernest:align center -->')
  editor.destroy()
})

test('blank aligned nested bullet and numbered items use a single empty marker', () => {
  for (const type of ['bulletList', 'orderedList']) {
    const editor = createEditor({ type: 'doc', content: [{
      type, content: [{ type: 'listItem', content: [
        { type: 'paragraph', content: [{ type: 'text', text: 'Parent' }] },
        { type, content: [{ type: 'listItem', content: [{ type: 'paragraph', attrs: { textAlign: 'right' } }] }] },
      ] }],
    }] })
    assert.match(roundTrip(editor), / \&nbsp;<!-- ernest:align right -->$/)
    editor.destroy()
  }
})

test('image Markdown preserves widths, alignment, and asset paths without changing standard images', async () => {
  const dataURL = 'data:image/png;base64,abc123=='
  const name = 'f'.repeat(64) + '.png'
  const asset = '../.assets/' + name
  const editor = createEditor({ type: 'doc', content: [
    { type: 'image', attrs: { src: asset, alt: 'Plain' } },
    ...alignments.map((align, i) => ({
      type: 'image', attrs: { src: asset, alt: align, title: 'Title', align, width: i === 1 ? null : 200 + i },
    })),
    { type: 'image', attrs: { src: 'image with (spaces).png', alt: 'Chart [Q2]', title: 'The "chart"', width: 140 } },
    { type: 'image', attrs: { src: dataURL, alt: 'Inline', width: 120, align: 'right' } },
  ] })
  const markdown = roundTrip(editor)
  assert.ok(markdown.startsWith(`![Plain](${asset})\n\n`))
  assert.equal(imageDisplayURL(asset), 'ernest-asset://image/' + name)
  const replacements = await externalizeInlineImages(markdown, source => {
    assert.equal(source, dataURL)
    return asset
  })
  const reloaded = createEditor(replaceInlineImages(markdown, replacements))
  assert.deepEqual({ ...reloaded.state.doc.lastChild.attrs }, { src: asset, alt: 'Inline', title: null, width: 120, align: 'right' })
  assert.equal(editor.schema.nodes.image.spec.attrs.height, undefined)
  editor.destroy()
  reloaded.destroy()
})

test('malformed and unattached metadata do not alter block attributes', () => {
  const editor = createEditor('One<!-- ernest:align diagonal -->\n\n![Two](two.png)<!-- ernest:image right 0 -->\n\nThree')
  assert.equal(editor.state.doc.firstChild.attrs.textAlign, null)
  const image = editor.state.doc.child(1)
  assert.equal(image.type.name, 'image')
  assert.equal(image.attrs.width, null)
  assert.equal(image.attrs.align, 'left')
  editor.destroy()
})

test('images after text in bullet, numbered, and task items remain separate blocks', () => {
  for (const [type, item] of [['bulletList', 'listItem'], ['orderedList', 'listItem'], ['taskList', 'taskItem']]) {
    const editor = createEditor({ type: 'doc', content: [{
      type, content: [{ type: item, content: [
        { type: 'paragraph', content: [{ type: 'text', text: 'A chart' }] },
        { type: 'image', attrs: { src: 'chart.png', alt: 'Chart', width: 120, align: 'right' } },
      ] }],
    }] })
    roundTrip(editor)
    editor.destroy()
  }
})

test('numbered items do not treat continuation indentation after images as text', () => {
  for (const width of [null, 120]) {
    const editor = createEditor({ type: 'doc', content: [{
      type: 'orderedList', attrs: { start: 100 }, content: [{ type: 'listItem', content: [
        { type: 'paragraph', content: [{ type: 'text', text: 'Before' }] },
        { type: 'image', attrs: { src: 'chart.png', alt: 'Chart', width } },
        { type: 'paragraph', content: [{ type: 'text', text: 'After' }] },
        { type: 'paragraph', content: [{ type: 'text', text: 'Bold', marks: [{ type: 'bold' }] }] },
      ] }],
    }] })
    roundTrip(editor)
    editor.destroy()
  }
})

test('text alignment updates only participating blocks, works at a caret, and rejects invalid commands', () => {
  const editor = createEditor('First\n\n## Second\n\nThird\n\n```\nCode\n```')
  const { doc } = editor.state
  editor.commands.setTextSelection({ from: 2, to: doc.firstChild.nodeSize + 3 })
  assert.deepEqual([...selectedTextAlignments(editor.state)], ['left'])
  assert.equal(editor.commands.setTextAlign('center'), true)
  assert.deepEqual(editor.state.doc.content.content.map(node => node.attrs.textAlign), ['center', 'center', null, undefined])
  assert.equal(editor.commands.setTextAlign('diagonal'), false)
  editor.commands.setTextSelection(doc.firstChild.nodeSize + 1)
  assert.equal(editor.commands.setTextAlign('right'), true)
  assert.deepEqual([...selectedTextAlignments(editor.state)], ['right'])
  editor.commands.setTextSelection(doc.content.size - 1)
  assert.equal(editor.commands.setTextAlign('justify'), false)
  assert.equal(editor.commands.setImageWidth(100), false)
  editor.destroy()
})

test('explicit Align Left overrides a column alignment without changing the column default', () => {
  const editor = createEditor('| Header |\n| ---: |\n| Text |\n| Inherited |')
  const { doc } = editor.state
  doc.descendants((node, pos) => {
    if (node.type.name === 'paragraph' && node.textContent === 'Text') editor.commands.setTextSelection(pos + 1)
  })
  assert.deepEqual([...selectedTextAlignments(editor.state)], ['right'])
  assert.equal(editor.commands.setTextAlign('left'), true)
  assert.deepEqual([...selectedTextAlignments(editor.state)], ['left'])
  const table = editor.state.doc.firstChild
  const edited = table.child(1).firstChild
  const inherited = table.lastChild.firstChild
  const serializer = DOMSerializer.fromSchema(editor.schema)
  assert.equal(edited.attrs.align, 'right')
  assert.equal(serializer.nodes.paragraph(edited.firstChild)[1].style, 'text-align: left')
  assert.equal(serializer.nodes.paragraph(inherited.firstChild)[1].style, undefined)
  assert.match(roundTrip(editor), /Text<!-- ernest:align left -->/)
  editor.destroy()
})

test('image alignment, resize and reset are individual undoable changes on the selected image', () => {
  const editor = createEditor('![Image](image.png)\n\nText')
  editor.registerPlugin(history())
  editor.commands.setNodeSelection(0)
  const changes = []
  editor.on('update', ({ transaction }) => changes.push(transaction.steps.length))
  const breakHistory = () => editor.view.dispatch(closeHistory(editor.state.tr))
  const width = () => editor.state.doc.firstChild.attrs.width
  assert.equal(editor.commands.setTextAlign('right'), false)
  assert.equal(editor.commands.setImageWidth(0), false)
  assert.equal(editor.commands.setImageWidth(Infinity), false)
  assert.equal(editor.commands.setImageAlign('diagonal'), false)
  assert.equal(editor.commands.setImageAlign('center'), true)
  breakHistory()
  assert.equal(editor.commands.setImageWidth(180), true)
  assert.equal(width(), 180)
  assert.equal(editor.state.selection.node.attrs.width, 180)
  breakHistory()
  assert.equal(editor.commands.setImageWidth(null), true)
  assert.equal(width(), null)
  assert.deepEqual(changes, [1, 1, 1])
  assert.equal(undo(editor.state, editor.view.dispatch), true)
  assert.equal(width(), 180)
  assert.equal(undo(editor.state, editor.view.dispatch), true)
  assert.equal(width(), null)
  assert.equal(editor.state.doc.firstChild.attrs.align, 'center')
  assert.equal(undo(editor.state, editor.view.dispatch), true)
  assert.equal(editor.state.doc.firstChild.attrs.align, 'left')
  assert.equal(redo(editor.state, editor.view.dispatch), true)
  assert.equal(editor.state.doc.firstChild.attrs.align, 'center')
  assert.equal(redo(editor.state, editor.view.dispatch), true)
  assert.equal(width(), 180)
  assert.equal(redo(editor.state, editor.view.dispatch), true)
  assert.equal(width(), null)
  editor.destroy()
})

test('image resize deltas scale around center and stay within available width', () => {
  assert.equal(draggedImageWidth(150, 30, 1, 'left', 450), 180)
  assert.equal(draggedImageWidth(150, -30, -1, 'right', 450), 180)
  assert.equal(draggedImageWidth(150, -30, -1, 'center', 450), 210)
  assert.equal(draggedImageWidth(150, 30, 1, 'center', 450), 210)
  assert.equal(draggedImageWidth(150, 400, 1, 'center', 450.9), 450)
  assert.equal(draggedImageWidth(150, -400, 1, 'center', 450), 48)
  assert.equal(draggedImageWidth(24, -100, 1, 'left', 24), 24)
})

test('the image NodeView previews a captured drag and commits only on pointer release', () => {
  const asset = '.assets/' + 'a'.repeat(64) + '.png'
  const editor = createEditor(`![Image](${asset})<!-- ernest:image center 160 -->\n\nText`)
  class Element {
    children = []
    handlers = {}
    attributes = new Map()
    style = {}
    dataset = {}
    clientWidth = 500
    append(...children) { this.children.push(...children) }
    setAttribute(name, value) { this.attributes.set(name, value) }
    getAttribute(name) { return this.attributes.get(name) }
    removeAttribute(name) { this.attributes.delete(name) }
    setPointerCapture(pointerId) { this.pointerId = pointerId }
    getBoundingClientRect() { return { width: parseInt(this.style.width, 10) } }
    addEventListener(name, handler) { this.handlers[name] = handler }
    emit(type, clientX) {
      this.handlers[type]({ type, pointerId: 1, button: 0, isPrimary: true, clientX, preventDefault() {} })
    }
  }
  const { view } = editor
  const imageView = LocalImage.config.addNodeView()({
    node: editor.state.doc.firstChild,
    getPos: () => 0,
    editor,
    view: {
      get state() { return view.state },
      dom: { ownerDocument: { createElement: () => new Element() } },
      dispatch: view.dispatch,
      focus() {},
    },
  })
  const updates = []
  editor.on('update', ({ transaction }) => {
    updates.push(transaction.steps.length)
    imageView.update(editor.state.doc.firstChild)
  })
  const [frame] = imageView.dom.children
  const [img, , right] = frame.children
  assert.equal(img.getAttribute('src'), imageDisplayURL(asset))
  img.emit('click', 300)
  assert.equal(isImageSelection(editor.state.selection), true)
  right.emit('pointerdown', 300)
  assert.equal(right.pointerId, 1)
  right.emit('pointermove', 330)
  assert.equal(frame.style.width, '220px')
  assert.equal(editor.state.doc.firstChild.attrs.width, 160)
  right.emit('pointercancel', 330)
  assert.equal(frame.style.width, '160px')
  assert.deepEqual(updates, [])
  right.emit('pointerdown', 300)
  right.emit('pointermove', 330)
  right.emit('pointerup', 330)
  assert.equal(frame.style.width, '220px')
  assert.equal(editor.state.doc.firstChild.attrs.width, 220)
  assert.deepEqual(updates, [1])
  editor.destroy()
})

test('an image selection anchors the toolbar to the visible frame and follows image resize and scroll', () => {
  const editor = createEditor('![Image](image.png)\n\nText')
  editor.commands.setNodeSelection(0)
  assert.equal(isImageSelection(editor.state.selection), true)
  assert.equal(hasSelectionToolbar(editor.state.selection), true)
  let notify, width = 160, top = 200
  const observed = []
  const viewport = Object.assign(new EventTarget(), {
    innerWidth: 800, innerHeight: 600,
    ResizeObserver: class {
      constructor(callback) { notify = callback }
      observe(target) { observed.push(target) }
      disconnect() { observed.length = 0 }
    },
  })
  const frame = { getBoundingClientRect: () => ({ left: 350, right: 350 + width, top, bottom: top + 120 }) }
  const scroller = Object.assign(new EventTarget(), { getBoundingClientRect: () => ({ top: 40, bottom: 580 }) })
  const toolbar = { ownerDocument: { defaultView: viewport }, style: {}, offsetHeight: 34 }
  const stop = observeSelectionToolbar({
    get state() { return editor.state },
    nodeDOM: () => ({ querySelector: () => frame }),
  }, toolbar, [scroller])
  assert.deepEqual(observed, [scroller, toolbar, frame])
  assert.deepEqual(toolbar.style, { left: '430px', top: '160px', visibility: '' })
  width = 200
  notify()
  assert.equal(toolbar.style.left, '450px')
  top = -81
  scroller.dispatchEvent(new Event('scroll'))
  assert.equal(toolbar.style.visibility, 'hidden')
  editor.commands.setTextSelection(2)
  assert.equal(hasSelectionToolbar(editor.state.selection), false)
  stop()
  editor.destroy()
})
