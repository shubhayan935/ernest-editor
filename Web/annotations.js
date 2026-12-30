import { Mark, markInputRule, mergeAttributes } from '@tiptap/core'
import Highlight from '@tiptap/extension-highlight'
import { TextStyle, Color } from '@tiptap/extension-text-style'
import { Plugin, PluginKey, TextSelection } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'

export function commentAtCaret(state, type = state.schema.marks.comment) {
  const cursor = state.selection instanceof TextSelection && state.selection.$cursor
  return cursor ? type.isInSet(cursor.marks()) : undefined
}

function commentCaretDecorations(doc, comment) {
  if (!comment) return DecorationSet.empty
  const decorations = []
  doc.descendants((node, pos) => {
    if (node.isInline && comment.isInSet(node.marks)) {
      decorations.push(Decoration.inline(pos, pos + node.nodeSize, { class: 'comment-caret' }))
    }
  })
  return DecorationSet.create(doc, decorations)
}

const Comment = Mark.create({
  name: 'comment',
  inclusive: false,
  addAttributes() { return { thread: { default: null, parseHTML: el => el.dataset.thread, renderHTML: a => ({ 'data-thread': a.thread }) } } },
  parseHTML() { return [{ tag: 'span[data-thread]' }] },
  renderHTML({ HTMLAttributes }) { return ['span', mergeAttributes(HTMLAttributes, { class: 'comment-mark' }), 0] },
  addProseMirrorPlugins() {
    const type = this.type
    const key = new PluginKey('commentCaret')
    return [new Plugin({
      key,
      state: {
        init: (_, state) => commentCaretDecorations(state.doc, commentAtCaret(state, type)),
        apply(tr, decorations, oldState, state) {
          const comment = commentAtCaret(state, type)
          const previous = commentAtCaret(oldState, type)
          if (!tr.docChanged && comment?.attrs.thread === previous?.attrs.thread) return decorations
          return commentCaretDecorations(state.doc, comment)
        },
      },
      props: { decorations: state => key.getState(state) },
    })]
  },
  renderMarkdown: (node, h) => h.renderChildren(node),
})

const ErnestHighlight = Highlight.extend({
  addInputRules() {
    return [markInputRule({ find: /(?:^|\s)(==(?!\s)([^=]+?)==)$/, type: this.type })]
  },
  renderMarkdown: (node, h) => h.renderChildren(node),
})

const ErnestTextStyle = TextStyle.extend({ renderMarkdown: (node, h) => h.renderChildren(node) })

export const activeOutlineKey = new PluginKey('activeOutline')

const Outline = Mark.create({
  name: 'outline',
  inclusive: false,
  excludes: '',
  addAttributes() { return { id: { default: null, parseHTML: el => el.dataset.outlineId, renderHTML: a => ({ 'data-outline-id': a.id }) } } },
  parseHTML() { return [{ tag: 'span[data-outline-id]' }] },
  renderHTML({ HTMLAttributes }) { return ['span', HTMLAttributes, 0] },
  renderMarkdown: (node, h) => h.renderChildren(node),
  addProseMirrorPlugins() {
    const type = this.type
    return [new Plugin({
      key: activeOutlineKey,
      state: {
        init: () => ({ id: null, decorations: DecorationSet.empty }),
        apply(tr, previous) {
          const changed = tr.getMeta(activeOutlineKey)
          if (changed === undefined && (!tr.docChanged || !previous.id)) return previous
          const id = changed === undefined ? previous.id : changed
          const decorations = []
          if (id) {
            const mark = type.create({ id })
            tr.doc.descendants((node, pos) => {
              if (node.isText && mark.isInSet(node.marks)) {
                decorations.push(Decoration.inline(pos, pos + node.nodeSize, { class: 'outline-passage' }))
              }
            })
          }
          return { id, decorations: DecorationSet.create(tr.doc, decorations) }
        },
      },
      props: { decorations: state => activeOutlineKey.getState(state).decorations },
    })]
  },
})

export const annotationExtensions = [ErnestHighlight.configure({ multicolor: true }), ErnestTextStyle, Color, Comment, Outline]

function annotationAnchor(editor, range, type) {
  if (!range) return null
  const { from, to } = range
  const { doc, schema } = editor.state
  if (from < 0 || from >= to || to > doc.content.size) return null
  const mark = schema.marks[type]
  let anchor = null
  doc.nodesBetween(from, to, (node, pos, parent) => {
    if (anchor !== null) return false
    if (node.isText && parent.type.allowsMarkType(mark) &&
        (mark.isInSet(node.marks) || !node.marks.some(other => other.type.excludes(mark)))) {
      anchor = Math.max(from, pos)
    }
    return anchor === null
  })
  return anchor
}

export function commentDraftAnchor(editor, range) {
  return annotationAnchor(editor, range, 'comment')
}

export function canAnchorOutline(editor, range) {
  return annotationAnchor(editor, range, 'outline') !== null
}

export function outlinePassage(state, id) {
  return outlinePassages(state).get(id) ?? null
}

export function outlinePassages(state) {
  const type = state.schema.marks.outline
  const passages = new Map()
  state.doc.descendants((node, pos) => {
    if (!node.isText) return
    for (const mark of node.marks) {
      if (mark.type !== type) continue
      const { id } = mark.attrs
      passages.set(id, { from: passages.get(id)?.from ?? pos, to: pos + node.nodeSize })
    }
  })
  return passages
}

export function changeOutlinePassage(state, id, range) {
  const mark = state.schema.marks.outline.create({ id })
  const tr = state.tr.removeMark(0, state.doc.content.size, mark)
  if (range) tr.addMark(range.from, range.to, mark)
  return tr
}

export function canAnchorComment(editor, range) {
  return commentDraftAnchor(editor, range) !== null
}

export function loadAnnotatedMarkdown(editor, { text, marks = [] }) {
  editor.commands.setContent(text || '', { contentType: 'markdown', emitUpdate: false })
  const tr = editor.state.tr
  for (const { type, from, to, attrs } of marks) {
    if (editor.schema.marks[type] && from >= 0 && to <= tr.doc.content.size && from < to) {
      tr.addMark(from, to, editor.schema.marks[type].create(attrs))
    }
  }
  editor.view.dispatch(tr.setMeta('ernestLoad', true))
}
