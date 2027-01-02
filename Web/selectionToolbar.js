import { NodeSelection, TextSelection } from '@tiptap/pm/state'
import { liftTarget } from '@tiptap/pm/transform'
import { isImageSelection } from './alignment.js'
import { blockCommands, blocks } from './commands.js'

export const blockStyles = blocks
  .filter(([, , , id]) => id !== 'block9' && (Object.hasOwn(blockCommands, id) || id === 'mathBlock'))
  .map(([label, , , id]) => [id, id === 'mathBlock' ? 'Math block' : label])

const wrapperStyle = { bulletList: 'block5', orderedList: 'block6', taskList: 'block4', blockquote: 'block7', callout: 'block9' }
const isListItem = node => ['listItem', 'taskItem'].includes(node.type.name)
const graphemes = new Intl.Segmenter(undefined, { granularity: 'grapheme' })

export const isMathBlockSelection = selection => selection instanceof NodeSelection && selection.node.type.name === 'mathBlock'
const isToolbarNodeSelection = selection => isMathBlockSelection(selection) || isImageSelection(selection)
export const hasSelectionToolbar = selection => isToolbarNodeSelection(selection) ||
  (selection instanceof TextSelection && !selection.empty)

export function selectedTextCounts({ doc, selection }) {
  if (!(selection instanceof TextSelection) || selection.empty || selection.to > doc.content.size) return null
  const text = doc.textBetween(selection.from, selection.to, '\n', node => {
    if (node.type.name === 'hardBreak') return '\n'
    if (node.type.name === 'inlineMath') return node.type.spec.toText?.({ node }) ?? ''
    return ''
  })
  let characters = 0
  for (const _ of graphemes.segment(text)) characters++
  return { words: (text.match(/\S+/g) ?? []).length, characters }
}

function selectedTextBlocks({ doc, selection }) {
  const blocks = []
  doc.nodesBetween(selection.from, selection.to, (node, pos) => {
    if (!node.isTextblock) return
    const $pos = doc.resolve(pos)
    let style = node.type.name === 'heading' ? 'block' + node.attrs.level
      : node.type.name === 'codeBlock' ? 'block8' : 'block0'
    for (let depth = $pos.depth; depth > 0; depth--) {
      if (isListItem($pos.node(depth)) && $pos.index(depth) > 0) break
      const wrapper = wrapperStyle[$pos.node(depth).type.name]
      if (wrapper) { style = wrapper; break }
    }
    blocks.push({ style, from: Math.max(selection.from, pos + 1), to: Math.min(selection.to, pos + node.nodeSize - 1) })
    return false
  })
  return blocks
}

export function selectedBlockStyle(state) {
  if (isMathBlockSelection(state.selection)) return 'mathBlock'
  const styles = new Set(selectedTextBlocks(state).map(({ style }) => style))
  return styles.size === 1 ? [...styles][0] : null
}

function convertToMath({ tr }) {
  const ranges = []
  const { mathBlock, paragraph } = tr.doc.type.schema.nodes
  let valid = true
  tr.doc.nodesBetween(tr.selection.from, tr.selection.to, (node, pos, parent, index) => {
    if (node.isBlock && node.isAtom) valid = false
    if (!node.isTextblock) return
    let latex = ''
    for (const child of node.content.content) {
      if (child.isText) latex += child.text
      else if (child.type.name === 'hardBreak') latex += '\n'
      else if (child.type.name === 'inlineMath') latex += child.attrs.latex
      else valid = false
    }
    if (!parent.canReplaceWith(index, index + 1, mathBlock)) valid = false
    ranges.push({ pos, size: node.nodeSize, latex })
    return false
  })
  if (!valid || !ranges.length) return false
  for (const { pos, size, latex } of ranges.reverse()) {
    tr.replaceWith(pos, pos + size, mathBlock.create({ latex }))
  }
  const start = ranges.at(-1).pos
  if (tr.doc.childCount === ranges.length) tr.insert(tr.doc.content.size, paragraph.create())
  tr.setSelection(NodeSelection.create(tr.doc, start))
  return true
}

function convertFromMath(tr, id) {
  const { from, to, node } = tr.selection
  const schema = node.type.schema
  const { paragraph, hardBreak } = schema.nodes
  const lines = node.attrs.latex.split(/\r\n?|\n/)
  const heading = ['block1', 'block2', 'block3'].includes(id)
  const nonblank = id === 'block8' ? lines : lines.map(line => line.trim()).filter(Boolean)
  const content = (heading ? [nonblank.join(' ')] : nonblank).flatMap((line, index) => [
    ...(index ? [hardBreak.create()] : []),
    ...(line ? [schema.text(line)] : []),
  ])
  const block = paragraph.create(null, content)
  tr.replaceWith(from, to, block)
  tr.setSelection(TextSelection.create(tr.doc, from + 1, from + block.nodeSize - 1))
}

function preserveInlineLatex(tr) {
  const { doc, selection: { from, to } } = tr
  const { schema } = doc.type
  const formulas = []
  doc.nodesBetween(from, to, (node, pos, parent, index) => {
    if (!node.isTextblock) return
    if (!parent.canReplaceWith(index, index + 1, schema.nodes.codeBlock)) return false
    node.forEach((child, offset) => {
      if (child.type.name === 'inlineMath') formulas.push({ pos: pos + 1 + offset, node: child })
    })
    return false
  })
  for (const { pos, node } of formulas.reverse()) {
    const { latex } = node.attrs
    if (latex) tr.replaceWith(pos, pos + node.nodeSize, schema.text(latex))
    else tr.delete(pos, pos + node.nodeSize)
  }
}

function liftNestedText(tr) {
  const { $from, $to } = tr.selection
  const range = $from.blockRange($to)
  if (!range || !isListItem(range.parent)) return false
  const target = liftTarget(range)
  if (target === null || !isListItem($from.node(target))) return false
  tr.lift(range, target)
  tr.setBlockType(tr.selection.from, tr.selection.to, tr.doc.type.schema.nodes.paragraph)
  return true
}

function convertTextBlocks(chain, tr, id) {
  const conversion = chain()
  if (id !== 'block0' || !liftNestedText(tr)) conversion.clearNodes()
  if (id === 'block8') conversion.command(() => { preserveInlineLatex(tr); return true })
  if (id === 'mathBlock') conversion.command(convertToMath)
  else if (id !== 'block0') blockCommands[id](conversion)
  return conversion.run()
}

function convertMixedStyles(chain, tr, id, blocks) {
  const bookmark = tr.selection.getBookmark()
  const ranges = []
  let range
  for (const { style, from, to } of blocks) {
    if (style === id) range = null
    else if (range) range.to = to
    else ranges.push(range = { from, to })
  }
  for (const { from, to } of ranges.reverse()) {
    tr.setSelection(TextSelection.create(tr.doc, tr.mapping.map(from, 1), tr.mapping.map(to, -1)))
    if (!convertTextBlocks(chain, tr, id)) return false
  }
  tr.setSelection(bookmark.map(tr.mapping).resolve(tr.doc))
  return true
}

export function convertBlockStyle(editor, id, { focus = true, scroller } = {}) {
  const { selection } = editor.state
  const fromMath = isMathBlockSelection(selection)
  if ((!fromMath && (!(selection instanceof TextSelection) || selection.empty)) ||
      !blockStyles.some(([style]) => style === id) || selectedBlockStyle(editor.state) === id) return false
  const scrollTop = id === 'mathBlock' ? scroller?.scrollTop : undefined
  const converted = editor.commands.command(({ chain, tr }) => {
    if (fromMath) convertFromMath(tr, id)
    const blocks = fromMath ? [] : selectedTextBlocks(tr)
    const converted = blocks.some(({ style }) => style === id)
      ? convertMixedStyles(chain, tr, id, blocks)
      : convertTextBlocks(chain, tr, id)
    if (!converted) {
      tr.setMeta('preventDispatch', true)
      return false
    }
    if (focus) chain().focus(null, { scrollIntoView: false }).run()
    return true
  })
  // WebKit's ProseMirror scroll fallback can follow a surviving paragraph shifted by the new math block.
  if (scrollTop !== undefined && scroller.scrollTop !== scrollTop) scroller.scrollTop = scrollTop
  return converted
}

export function observeSelectionToolbar(editorView, toolbar, layout) {
  const viewport = toolbar.ownerDocument.defaultView
  const imageFrame = selection => isImageSelection(selection)
    ? editorView.nodeDOM(selection.from)?.querySelector('.local-image-frame')
    : null
  const position = () => {
    const { doc, selection } = editorView.state
    const math = isMathBlockSelection(selection)
    if (editorView.isDestroyed || !hasSelectionToolbar(selection) ||
        selection.from < 0 || selection.to > doc.content.size) {
      toolbar.style.visibility = 'hidden'
      return
    }
    const { from, to } = selection
    const bounds = math ? editorView.nodeDOM(from)?.getBoundingClientRect() : imageFrame(selection)?.getBoundingClientRect()
    const scrollBounds = layout[0]?.getBoundingClientRect?.()
    if (bounds && scrollBounds && (bounds.bottom <= scrollBounds.top || bounds.top >= scrollBounds.bottom)) {
      toolbar.style.visibility = 'hidden'
      return
    }
    const a = bounds ?? editorView.coordsAtPos(from), b = bounds ?? editorView.coordsAtPos(to)
    const inset = Math.min(viewport.innerWidth / 2, Math.max(145, (toolbar.offsetWidth || 0) / 2 + 8))
    toolbar.style.left = Math.max(inset, Math.min(viewport.innerWidth - inset, (a.left + b.right) / 2)) + 'px'
    if (math) {
      toolbar.style.top = Math.max(46, Math.min(a.top, b.top) - 39) + 'px'
    } else {
      const gap = 6
      const minTop = (scrollBounds?.top ?? 0) + gap
      const above = Math.min(a.top, b.top) - toolbar.offsetHeight - gap
      const below = Math.max(a.bottom, b.bottom) + gap
      const maxTop = (scrollBounds?.bottom ?? viewport.innerHeight) - toolbar.offsetHeight - gap
      toolbar.style.top = (above >= minTop ? above : Math.max(minTop, Math.min(below, maxTop))) + 'px'
    }
    toolbar.style.visibility = ''
  }
  position()
  const observer = new viewport.ResizeObserver(position)
  layout.forEach(element => observer.observe(element))
  observer.observe(toolbar)
  const frame = imageFrame(editorView.state.selection)
  if (frame) observer.observe(frame)
  const followNode = () => { if (isToolbarNodeSelection(editorView.state.selection)) position() }
  layout[0]?.addEventListener?.('scroll', followNode)
  viewport.addEventListener('resize', position)
  return () => {
    observer.disconnect()
    layout[0]?.removeEventListener?.('scroll', followNode)
    viewport.removeEventListener('resize', position)
  }
}
