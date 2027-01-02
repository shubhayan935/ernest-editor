import Image from '@tiptap/extension-image'
import { NodeSelection } from '@tiptap/pm/state'
import { isImageSelection, validAlignment } from './alignment.js'
import { imageDisplayURL } from './imageAssets.js'

const minWidth = 48
const validWidth = width => Number.isSafeInteger(width) && width > 0
const parseWidth = value => /^\d+$/.test(value ?? '') && validWidth(Number(value)) ? Number(value) : null

export function imageMarkdownAttributes(tokens) {
  if (tokens?.length !== 2 || tokens[0].type !== 'image' || tokens[1].type !== 'html') return null
  if (!tokens[1].raw.startsWith('<!-- ernest:image ')) return null
  const match = /^<!-- ernest:image (left|center|right|justify) (auto|[1-9]\d*) -->$/.exec(tokens[1].raw)
  if (!match) return {}
  const width = parseWidth(match[2])
  if (width === null && match[2] !== 'auto') return {}
  return { align: match[1], width }
}

export function draggedImageWidth(width, delta, edge, align, available) {
  const max = Math.floor(available)
  return Math.max(Math.min(minWidth, max), Math.min(max, Math.round(width + delta * edge * (align === 'center' ? 2 : 1))))
}

function updateImageAttribute(key, value, { tr, dispatch }) {
  if (!isImageSelection(tr.selection)) return false
  const { from, node } = tr.selection
  if (dispatch && node.attrs[key] !== value) {
    tr.setNodeAttribute(from, key, value)
    tr.setSelection(NodeSelection.create(tr.doc, from))
  }
  return true
}

export const LocalImage = Image.extend({
  addAttributes() {
    const { src, alt, title } = this.parent()
    return {
      src, alt, title,
      width: { default: null, parseHTML: element => parseWidth(element.getAttribute('width')) },
      align: {
        default: 'left',
        parseHTML: element => validAlignment(element.dataset.align) ? element.dataset.align : 'left',
        renderHTML: ({ align }) => align !== 'left' && validAlignment(align) ? { 'data-align': align } : {},
      },
    }
  },

  addCommands() {
    return {
      ...this.parent(),
      setImageAlign: align => props => validAlignment(align) && updateImageAttribute('align', align, props),
      setImageWidth: width => props => (width === null || validWidth(width)) && updateImageAttribute('width', width, props),
    }
  },

  parseMarkdown(token, h) {
    const image = Image.config.parseMarkdown(token, h)
    return { ...image, attrs: { ...image.attrs, ...token.imageAttributes } }
  },

  renderMarkdown(node) {
    const { align = 'left', width, src = '', alt = '', title } = node.attrs ?? {}
    const label = (alt ?? '').replace(/[\[\]]/g, '\\$&')
    const source = /[\s()< >\\]/.test(src ?? '') ? '<' + src.replace(/[>\\]/g, '\\$&') + '>' : src ?? ''
    const caption = title ? ' "' + title.replace(/["\\]/g, '\\$&') + '"' : ''
    const markdown = `![${label}](${source}${caption})`
    return width || align !== 'left' ? markdown + '<!-- ernest:image ' + align + ' ' + (width ?? 'auto') + ' -->' : markdown
  },

  addNodeView() {
    return ({ node, editor, view, getPos }) => {
      const document = view.dom.ownerDocument
      const dom = document.createElement('div')
      const frame = document.createElement('div')
      const img = document.createElement('img')
      dom.className = 'local-image'
      frame.className = 'local-image-frame'
      dom.append(frame)
      frame.append(img)
      let current = node, drag

      function renderWidth(width) {
        frame.style.width = current.attrs.align === 'justify' ? '100%' : width == null ? '' : width + 'px'
      }

      function update(image) {
        if (image.type !== node.type) return false
        current = image
        dom.dataset.align = image.attrs.align
        for (const key of ['src', 'alt', 'title']) {
          const value = key === 'src' ? imageDisplayURL(image.attrs.src) : image.attrs[key]
          if (value == null) img.removeAttribute(key)
          else if (img.getAttribute(key) !== String(value)) img.setAttribute(key, value)
        }
        if (!drag) renderWidth(image.attrs.width)
        return true
      }

      function select(pos) {
        if (!isImageSelection(view.state.selection) || view.state.selection.from !== pos) {
          view.dispatch(view.state.tr.setSelection(NodeSelection.create(view.state.doc, pos)))
        }
        view.focus()
      }

      img.addEventListener('click', event => {
        const pos = getPos()
        if (event.button === 0 && editor.isEditable && typeof pos === 'number') select(pos)
      })

      for (const edge of [-1, 1]) {
        const handle = document.createElement('span')
        handle.className = 'image-resize-handle'
        handle.dataset.edge = edge === -1 ? 'left' : 'right'
        handle.setAttribute('aria-hidden', 'true')
        frame.append(handle)
        handle.addEventListener('pointerdown', event => {
          const pos = getPos()
          const width = frame.getBoundingClientRect().width
          if (drag || event.button !== 0 || !event.isPrimary || !editor.isEditable ||
              current.attrs.align === 'justify' || typeof pos !== 'number' || !width) return
          event.preventDefault()
          handle.setPointerCapture(event.pointerId)
          drag = { id: event.pointerId, x: event.clientX, width, handle, node: current }
          select(pos)
        })
        const widthAt = event => draggedImageWidth(drag.width, event.clientX - drag.x, edge, drag.node.attrs.align, dom.clientWidth)
        handle.addEventListener('pointermove', event => {
          if (drag?.id === event.pointerId && drag.handle === handle) {
            renderWidth(event.clientX === drag.x ? current.attrs.width : widthAt(event))
          }
        })
        const finish = event => {
          if (drag?.id !== event.pointerId || drag.handle !== handle) return
          const width = widthAt(event)
          const commit = event.type === 'pointerup' && current === drag.node && event.clientX !== drag.x &&
            width > 0 && width !== Math.round(drag.width) && editor.isEditable
          drag = null
          const pos = getPos()
          if (commit && isImageSelection(view.state.selection) && view.state.selection.from === pos) editor.commands.setImageWidth(width)
          renderWidth(current.attrs.width)
        }
        handle.addEventListener('pointerup', finish)
        handle.addEventListener('pointercancel', finish)
        handle.addEventListener('lostpointercapture', finish)
      }

      update(node)
      return {
        dom, update,
        stopEvent: event => event.target.classList?.contains('image-resize-handle'),
        ignoreMutation: mutation => mutation.type !== 'selection',
      }
    }
  },
})
