import Heading from '@tiptap/extension-heading'
import ListItem from '@tiptap/extension-list-item'
import OrderedList from '@tiptap/extension-ordered-list'
import Paragraph from '@tiptap/extension-paragraph'
import { Table, TableCell, TableHeader, TableRow } from '@tiptap/extension-table'
import TaskItem from '@tiptap/extension-task-item'
import { Markdown } from '@tiptap/markdown'
import StarterKit from '@tiptap/starter-kit'
import { TextAlign, takeTextAlignment, textAlignSuffix } from './alignment.js'
import { HighlightedCodeBlock } from './codeBlock.js'
import { imageMarkdownAttributes } from './localImage.js'
import { InlineMath, MathBlock } from './math.js'

const ErnestMarkdown = Markdown.extend({
  onBeforeCreate() {
    this.parent()
    const manager = this.editor.markdown
    const escape = manager.escapeMarkdownSyntax.bind(manager)
    manager.escapeMarkdownSyntax = text => escape(text).replaceAll('$', '\\$')
  },
})

const tableMathPipe = /(\\*)\|/g

function withTextAlignment(node, textAlign) {
  return textAlign ? { ...node, attrs: { ...node.attrs, textAlign } } : node
}

function separateListImages(h) {
  return {
    ...h,
    renderChild: (child, index) => {
      const markdown = h.renderChild(child, index)
      return child.type === 'image' ? '\n' + markdown : markdown
    },
  }
}

const AlignedParagraph = Paragraph.extend({
  parseMarkdown(token, h) {
    const imageAttributes = imageMarkdownAttributes(token.tokens)
    if (imageAttributes) return h.parseChildren([{ ...token.tokens[0], imageAttributes }])
    const { tokens, textAlign } = takeTextAlignment(token.tokens)
    return withTextAlignment(Paragraph.config.parseMarkdown({ ...token, tokens }, h), textAlign)
  },
  renderMarkdown(node, h, ctx) {
    const suffix = textAlignSuffix(node)
    if (!suffix) return Paragraph.config.renderMarkdown(node, h, ctx)
    const text = h.renderChildren(node.content ?? [])
    return text + (!text || text.endsWith('\n') ? '&nbsp;' : '') + suffix
  },
})

const AlignedHeading = Heading.extend({
  parseMarkdown(token, h) {
    const { tokens, textAlign } = takeTextAlignment(token.tokens)
    const inline = tokens.map(child => child.type === 'html' && /^<br\s*\/?>$/i.test(child.raw)
      ? { ...child, type: 'br' } : child)
    return withTextAlignment(Heading.config.parseMarkdown.call(this, { ...token, tokens: inline }, h), textAlign)
  },
  renderMarkdown(node, h) {
    const suffix = textAlignSuffix(node)
    const markdown = Heading.config.renderMarkdown(suffix ? { ...node, content: node.content ?? [] } : node, h)
    return markdown.replaceAll('  \n', '<br>') + suffix
  },
})

const AlignedListItem = ListItem.extend({
  parseMarkdown(token, h) {
    if (!token.tokens?.some(child => child.type === 'text' &&
      (takeTextAlignment(child.tokens).textAlign || imageMarkdownAttributes(child.tokens)))) {
      return ListItem.config.parseMarkdown(token, h)
    }
    return ListItem.config.parseMarkdown({
      ...token,
      tokens: token.tokens.map(child => child.type === 'text' ? { ...child, type: 'paragraph' } : child),
    }, h)
  },
  renderMarkdown(node, h, ctx) {
    const markdown = ListItem.config.renderMarkdown(node, separateListImages(h), ctx)
    const first = node.content?.[0]
    if (first?.type === 'paragraph' && !first.content?.length && textAlignSuffix(first)) {
      return markdown.replace(/^(\S+ )&nbsp;&nbsp;/, '$1&nbsp;')
    }
    return markdown
  },
})

const AlignedOrderedList = OrderedList.extend({
  parseMarkdown(token, h) {
    if (!token.ordered) return []
    const items = token.items?.map(item => {
      let afterImage = false
      return { ...item, tokens: item.tokens?.map(child => {
        if (child.type !== 'paragraph') return child
        const [first, ...rest] = child.tokens ?? []
        if (first?.type === 'image' && (child.tokens.length === 1 || imageMarkdownAttributes(child.tokens))) {
          afterImage = true
        } else if (afterImage && first?.type === 'text' && first.text.startsWith(' ')) {
          return { ...child, tokens: first.text.length === 1 ? rest : [
            { ...first, raw: first.raw.slice(1), text: first.text.slice(1) }, ...rest,
          ] }
        }
        return child
      }) }
    })
    return OrderedList.config.parseMarkdown({ ...token, items }, h)
  },
})

export const AlignedTaskItem = TaskItem.extend({
  parseMarkdown(token, h) {
    const { tokens, textAlign } = takeTextAlignment(token.tokens)
    const item = TaskItem.config.parseMarkdown(textAlign ? { ...token, tokens } : token, h)
    if (textAlign) {
      const paragraph = item.content[0]
      paragraph.attrs = { textAlign }
      if (tokens.length === 1 && tokens[0].raw === '&nbsp;') paragraph.content = []
    }
    return item
  },
  renderMarkdown: (node, h) => TaskItem.config.renderMarkdown(node, separateListImages(h)),
})

function mapTableMath(content, replace) {
  return content.map(node => node.type === 'inlineMath'
    ? { ...node, attrs: { ...node.attrs, latex: node.attrs.latex.replace(tableMathPipe, replace) } }
    : node)
}

const MarkdownTable = Table.extend({
  parseMarkdown(token, h) {
    const { header, rows } = token
    const table = Table.config.parseMarkdown(token, h)
    for (const [index, row] of table.content.entries()) {
      const source = header ? (index === 0 ? header : rows[index - 1]) : rows[index]
      for (const [column, cell] of row.content.entries()) {
        const paragraph = cell.content[0]
        const { tokens, textAlign } = takeTextAlignment(source[column].tokens)
        if (textAlign) {
          paragraph.attrs = { textAlign }
          paragraph.content = h.parseInline(tokens)
        }
        // Marked has already stripped the pipe's escape; undo the doubled LaTeX backslashes.
        paragraph.content = mapTableMath(paragraph.content ?? [], (_, slashes) => slashes.slice(Math.floor(slashes.length / 2)) + '|')
      }
    }
    return table
  },
  renderMarkdown(node, h) {
    const [header, ...rows] = node.content
    const row = cells => '| ' + cells.join(' | ') + ' |'
    const render = ({ content }) => row(content.map(cell => {
      const content = mapTableMath(cell.content[0].content ?? [], (_, slashes) => slashes + slashes + '\\|')
      const text = h.renderChildren(content).replaceAll('\u001f', ' ') + textAlignSuffix(cell.content[0])
      return text.replace(/\\.|\|/g, match => match === '|' ? '\\|' : match)
    }))
    const separator = row(header.content.map(cell => ({
      left: ':---', center: ':---:', right: '---:',
    })[cell.attrs?.align] ?? '---'))
    return '\n' + [render(header), separator, ...rows.map(render)].join('\n') + '\n'
  },
})

export const markdownExtensions = [
  StarterKit.configure({ paragraph: false, heading: false, listItem: false, orderedList: false, codeBlock: false, undoRedo: false, link: { openOnClick: false, protocols: ['ernest'] } }),
  AlignedParagraph, AlignedHeading, AlignedListItem, AlignedOrderedList, TextAlign,
  HighlightedCodeBlock,
  MathBlock, InlineMath,
  ErnestMarkdown.configure({ markedOptions: { gfm: true } }),
  MarkdownTable.configure({ renderWrapper: true }), TableRow,
  TableCell.extend({ content: 'paragraph' }), TableHeader.extend({ content: 'paragraph' }),
]
