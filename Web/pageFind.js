import { Extension } from '@tiptap/core'
import { Plugin, PluginKey } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'

export function isPageFindOpen(overlay) {
  return overlay === 'find' || overlay === 'replace'
}

export function pageFindOverlay(overlay, action) {
  return action === 'find' && isPageFindOpen(overlay) ? '' : action
}

export function findTextMatches(doc, query) {
  if (!query) return []
  const pattern = new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'giu')
  const matches = []
  doc.descendants((node, pos) => {
    if (!node.isTextblock) return
    let text = '', start = 0
    function collect() {
      for (const match of text.matchAll(pattern)) {
        const from = start + match.index
        matches.push({ from, to: from + match[0].length })
      }
      text = ''
    }
    node.forEach((child, offset) => {
      const value = child.isText ? child.text : child.type.name === 'hardBreak' ? ' ' : null
      if (value === null) { collect(); return }
      if (!text) start = pos + 1 + offset
      text += value
    })
    collect()
    return false
  })
  return matches
}

export const pageFindKey = new PluginKey('pageFind')
const emptyFind = { query: '', ranges: [], index: -1, decorations: DecorationSet.empty }

export function restoreFindFocus(editor) {
  const { ranges, index } = pageFindKey.getState(editor.state)
  const match = ranges[index]
  if (match && !editor.view.hasFocus()) editor.commands.setTextSelection(match)
  editor.commands.focus()
}

export const PageFind = Extension.create({
  name: 'pageFind',
  addProseMirrorPlugins() {
    return [new Plugin({
      key: pageFindKey,
      state: {
        init: () => emptyFind,
        apply(tr, previous) {
          const action = tr.getMeta(pageFindKey)
          const query = typeof action === 'string' ? action : previous.query
          if (!query) return emptyFind
          const changed = query !== previous.query
          if (!changed && !tr.docChanged && typeof action !== 'number') return previous
          const ranges = changed || tr.docChanged ? findTextMatches(tr.doc, query) : previous.ranges
          let index = -1
          if (ranges.length) {
            index = changed ? 0 : Math.max(0, Math.min(previous.index, ranges.length - 1))
            if (typeof action === 'number') index = (index + action + ranges.length) % ranges.length
          }
          const decorations = DecorationSet.create(tr.doc, ranges.map(({ from, to }, i) =>
            Decoration.inline(from, to, { class: i === index ? 'find-match find-match-active' : 'find-match' })))
          return { query, ranges, index, decorations }
        },
      },
      props: { decorations: state => pageFindKey.getState(state).decorations },
    })]
  },
})
