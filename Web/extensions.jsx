import { Node } from '@tiptap/core'
import Image from '@tiptap/extension-image'
import TaskItem from '@tiptap/extension-task-item'
import TaskList from '@tiptap/extension-task-list'
import { ReactNodeViewRenderer } from '@tiptap/react'
import { CanvasView } from './Canvas'
import { markdownExtensions } from './markdown'
import { annotationExtensions, loadAnnotatedMarkdown } from './annotations'
import { imageDisplayURL } from './imageAssets'
import { PageFind } from './pageFind'

const LocalImage = Image.extend({
  addNodeView() {
    return ({ node }) => {
      const dom = document.createElement('img')
      function update(image) {
        if (image.type !== node.type) return false
        for (const key of ['src', 'alt', 'title', 'width', 'height']) {
          const value = key === 'src' ? imageDisplayURL(image.attrs.src) : image.attrs[key]
          if (value == null) dom.removeAttribute(key)
          else if (dom.getAttribute(key) !== String(value)) dom.setAttribute(key, value)
        }
        return true
      }
      update(node)
      return { dom, update }
    }
  },
})

const Canvas = Node.create({
  name: 'canvas',
  group: 'block',
  atom: true,
  addStorage: () => ({ data: {}, refresh: new Map() }),
  addAttributes() { return { id: { default: null } } },
  parseHTML() { return [{ tag: 'div[data-canvas]', getAttrs: el => ({ id: el.dataset.canvas }) }] },
  renderHTML({ node }) { return ['div', { 'data-canvas': node.attrs.id }] },
  renderMarkdown: node => '<!-- ernest:canvas ' + node.attrs.id + ' -->',
  markdownTokenizer: {
    name: 'canvas',
    level: 'block',
    start: '<!-- ernest:canvas',
    tokenize(source) {
      const match = /^<!-- ernest:canvas ([0-9a-f-]+) -->\s*/i.exec(source)
      return match ? { type: 'canvas', raw: match[0], id: match[1] } : undefined
    },
  },
  parseMarkdown: (token, h) => h.createNode('canvas', { id: token.id }),
  addNodeView() { return ReactNodeViewRenderer(CanvasView) },
})

const Callout = Node.create({
  name: 'callout', group: 'block', content: 'block+', defining: true,
  parseHTML: () => [{ tag: 'aside[data-callout]' }],
  renderHTML: () => ['aside', { 'data-callout': '' }, 0],
  renderMarkdown: (node, h) => '> [!NOTE]\n' + node.content.map(child => h.renderChildren([child]).split('\n').map(line => '> ' + line).join('\n')).join('\n> \n'),
  markdownTokenizer: {
    name: 'callout', level: 'block', start: '> [!NOTE]',
    tokenize(source, _tokens, lexer) {
      const m = /^> \[!NOTE\]\n((?:>[^\n]*(?:\n|$))*)/.exec(source)
      if (!m) return
      return { type: 'callout', raw: m[0], tokens: lexer.blockTokens(m[1].replace(/^> ?/gm, '')) }
    },
  },
  parseMarkdown: (token, h) => h.createNode('callout', {}, h.parseChildren(token.tokens)),
})

export const extensions = [
  ...markdownExtensions,
  ...annotationExtensions,
  PageFind,
  LocalImage.configure({ allowBase64: true }), TaskList, TaskItem.configure({ nested: true }), Canvas, Callout,
]

export function loadSnapshot(editor, value) {
  editor.storage.canvas.data = value.canvases ?? {}
  loadAnnotatedMarkdown(editor, value)
  for (const refresh of editor.storage.canvas.refresh.values()) refresh()
}
