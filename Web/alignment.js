import { Extension } from '@tiptap/core'
import { NodeSelection, TextSelection } from '@tiptap/pm/state'

export const alignments = ['left', 'center', 'right', 'justify']
export const validAlignment = value => alignments.includes(value)
export const isImageSelection = selection => selection instanceof NodeSelection && selection.node.type.name === 'image'

function eachTextBlock({ doc, selection }, apply) {
  if (!(selection instanceof TextSelection)) return
  doc.nodesBetween(selection.from, selection.to, (node, pos, parent) => {
    if (node.type.name === 'paragraph' || node.type.name === 'heading') {
      apply(node, pos, parent)
      return false
    }
  })
}

export function selectedTextAlignments(state) {
  const values = new Set()
  eachTextBlock(state, (node, _, parent) => values.add(node.attrs.textAlign ?? parent.attrs.align ?? 'left'))
  return values
}

export const TextAlign = Extension.create({
  name: 'textAlign',

  addGlobalAttributes() {
    return [{
      types: ['paragraph', 'heading'],
      attributes: {
        textAlign: {
          default: null,
          parseHTML: element => validAlignment(element.style.textAlign) ? element.style.textAlign : null,
          renderHTML: ({ textAlign }) => validAlignment(textAlign) ? { style: 'text-align: ' + textAlign } : {},
        },
      },
    }]
  },

  addCommands() {
    return {
      setTextAlign: align => ({ tr, dispatch }) => {
        if (!validAlignment(align)) return false
        let found = false
        eachTextBlock(tr, (node, pos) => {
          found = true
          if (dispatch && node.attrs.textAlign !== align) tr.setNodeAttribute(pos, 'textAlign', align)
        })
        return found
      },
    }
  },
})

export function textAlignSuffix({ attrs }) {
  return validAlignment(attrs?.textAlign)
    ? '<!-- ernest:align ' + attrs.textAlign + ' -->'
    : ''
}

export function takeTextAlignment(tokens = []) {
  const marker = tokens.at(-1)
  const match = marker?.type === 'html' && /^<!-- ernest:align (left|center|right|justify) -->$/.exec(marker.raw)
  if (!match) return { tokens }
  const content = tokens.slice(0, -1)
  if (content.at(-2)?.type === 'br' && content.at(-1)?.raw === '&nbsp;') content.pop()
  return { tokens: content, textAlign: match[1] }
}
