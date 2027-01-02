import React, { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { flushSync } from 'react-dom'
import { createRoot } from 'react-dom/client'
import { EditorContent, useEditor, useEditorState } from '@tiptap/react'
import { NodeSelection, Selection, TextSelection } from '@tiptap/pm/state'
import { native } from './bridge'
import { alignments, isImageSelection, selectedTextAlignments } from './alignment'
import { activeOutlineKey, canAnchorComment, canAnchorOutline, changeOutlinePassage, commentAtCaret, commentDraftAnchor, outlinePassage, outlinePassages } from './annotations'
import { blockElements, installBlockDrag } from './blockDrag'
import { commentNavigationShortcut } from './commentKeys'
import { observeCommentLayout } from './commentLayout'
import { extensions, loadSnapshot } from './extensions'
import { blockCommands, blocks, commands, searchCommand, vectors } from './commands'
import { Dropdown } from './DropdownField'
import { handleHistoryKey } from './historyKeys'
import { editorCommentThread, handleEditorLinkClick, handleEditorLinkDOMClick, handleInlineMathLinkClick, observeEditorLinkHover } from './editorLinks'
import { externalizeInlineImages, replaceInlineImages } from './imageAssets'
import { noteKey, pasteSingleLineNote, pasteSingleLineText, singleLineNote } from './noteKeys'
import { findTextMatches, isPageFindOpen, pageFindKey, pageFindOverlay, restoreFindFocus } from './pageFind'
import { createPageHistory } from './pageHistory'
import { compactHistory, isTypingChange, recordEdit, takeEditTiming } from './saveHistory'
import { createTabScroll } from './tabScroll'
import { showHoverTooltips } from './tooltips'
import { colors, isPageOrChild, mapCommentRange, menuPosition, names, pageBreadcrumbs, parentOf, removePageFromTrail, reorderTabs, slashMenuPosition, snapshot, splitSearch, tabCycleTarget, todoDropPage } from './model'
import { animatePositions, capturePositions } from './motion'
import { OutlineSidebar } from './OutlineSidebar'
import { clampOutlineWidth, deleteOutlinePoint, editOutlinePoint, fitOutlinePanels, insertOutlinePoint, moveOutlinePoint, outlineCommentSpace, outlineDefaultWidth, outlineWidthLimit } from './outline'
import { Icon } from './icons'
import { blockStyles, convertBlockStyle, hasSelectionToolbar, isMathBlockSelection, observeSelectionToolbar, selectedBlockStyle, selectedTextCounts } from './selectionToolbar'
import { ConnectUpdates, Shipped, UpdateLogo, UpdateToast, Updating } from './UpdateUI'
import { GoogleDocsLogo } from './GoogleDocs'
import { isGoogleDocLink, pageLink } from './googleDocsLinks.js'
import { LinkPreview } from './LinkPreview'
import { feedbackKey, releaseNotes, restoredTabs } from './updates'
import 'katex/dist/katex.min.css'
import './style.css'

function Button({ icon, label, onClick, children, ...props }) {
  return <button className="icon-button" type="button" data-tooltip={label} aria-label={label} onClick={onClick} {...props}>{icon ? <Icon name={icon} /> : children}</button>
}

const googleStates = { syncing: 'Syncing to Google Docs', synced: 'Synced to Google Docs', paused: 'Sync paused', offline: 'Offline, will sync later', signedOut: 'Sign in to Google to sync' }
function GoogleSync({ status, onClick }) {
  const label = status.message && status.state !== 'synced' && status.state !== 'syncing' ? status.message : googleStates[status.state]
  return <button className="sync google-sync" type="button" data-state={status.state} aria-label={label} data-tooltip={label} onClick={onClick}>
    <GoogleDocsLogo size={16} /><span aria-hidden="true">{({ synced: '✓', offline: '×', signedOut: '×', paused: '!' })[status.state] ?? ''}</span></button>
}

function byRecent(a, b) { return b.edited.localeCompare(a.edited) }
const groups = { page: 'Pages', comment: 'Comments', heading: 'Headings', todo: 'Tasks', canvas: 'Canvas', passage: 'Passages', code: 'Code', command: 'Commands' }
const pageDragType = 'text/x-ernest-page'
const tabDragType = 'text/x-ernest-tab'
const appearances = [['system', 'System'], ['light', 'Light'], ['dark', 'Dark']]
const pageWidths = [[0, 'Narrow'], [1, 'Normal'], [2, 'Wide']]
const alignmentLabels = { left: 'Align left', center: 'Align center', right: 'Align right', justify: 'Justify' }

function AlignmentIcon({ align }) {
  const start = { left: 2, center: 4, right: 6, justify: 2 }[align]
  return <svg aria-hidden="true" width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.3" strokeLinecap="round">
    <path d={`M2 3h12 M${start} 6.3h${align === 'justify' ? 12 : 8} M2 9.7h12 M${start} 13h${align === 'justify' ? 12 : 8}`} />
  </svg>
}

function App() {
  const [pages, setPages] = useState([])
  const [tabs, setTabs] = useState([])
  const [tabPreview, setTabPreview] = useState(null)
  const [draggedTab, setDraggedTab] = useState('')
  const [pageDropTarget, setPageDropTarget] = useState(null)
  const [active, setActive] = useState('')
  const [title, setTitle] = useState('')
  const [sidebar, showSidebar] = useState(false)
  const [peek, setPeek] = useState(false)
  const [focus, setFocus] = useState(false)
  const [typewriter, setTypewriter] = useState(false)
  const [theme, setTheme] = useState(localStorage.getItem('theme') ?? 'system')
  const [width, setWidth] = useState(1)
  const [fontSize, setFontSize] = useState(17)
  const [comments, setComments] = useState([])
  const [outline, setOutline] = useState([])
  const [activePoint, setActivePoint] = useState(null)
  const [showOutline, setShowOutline] = useState(false)
  const [outlineWidth, setOutlineWidth] = useState(outlineDefaultWidth)
  const [viewportWidth, setViewportWidth] = useState(innerWidth)
  const panelOrder = useRef(['comments'])
  const [commentRange, setCommentRange] = useState(null)
  const [showComments, setShowComments] = useState(true)
  const [commentTarget, setCommentTarget] = useState(null)
  const selectedComment = commentTarget?.id
  const [caretComment, setCaretComment] = useState(null)
  const [version, setVersion] = useState('')
  const [update, setUpdate] = useState({ state: 'idle' })
  const [dismissedUpdate, dismissUpdate] = useState()
  const [installedNotice, setInstalledNotice] = useState(null)
  const [updateHistory, setUpdateHistory] = useState([])
  const [feedback, setFeedback] = useState([])
  const [feedbackView, setFeedbackView] = useState('open')
  const [typing, setTyping] = useState(false)
  const typingTimer = useRef()
  const [pin, setPin] = useState('')
  const [overlay, setOverlay] = useState('')
  const [query, setQuery] = useState('')
  const [hintLabel, setHintLabel] = useState('')
  const [results, setResults] = useState([])
  const [chosen, choose] = useState(0)
  const [slash, setSlash] = useState(null)
  const [slashItems, setSlashItems] = useState(blocks)
  const [slashChosen, setSlashChosen] = useState(0)
  const slashMenu = useRef(null)
  const selectionToolbar = useRef(null)
  const [selection, setSelection] = useState(null)
  const [note, setNote] = useState('')
  const [error, setError] = useState('')
  const [wordCount, setWordCount] = useState(0)
  const [replacement, setReplacement] = useState('')
  const [notice, setNotice] = useState('')
  const [google, setGoogle] = useState({})
  const [conflictPage, setConflictPage] = useState('')
  const [uploading, setUploading] = useState('')
  const [collapsed, setCollapsed] = useState(new Set())
  const [menu, setMenu] = useState(null)
  const [hoveredLink, setHoveredLink] = useState(null)
  const [importing, setImporting] = useState('')
  const linkPreviewCard = useRef(null)
  const composingComment = overlay === 'comment'
  const findOpen = isPageFindOpen(overlay)
  const hasCommentPane = composingComment || comments.length > 0
  const commentPaneOpen = composingComment || (!focus && showComments && hasCommentPane)
  const outlineOpen = !focus && showOutline && Boolean(active)
  const leftWidth = !focus && sidebar ? (viewportWidth <= 820 ? 183 : 224) : 0
  const outlineMax = outlineWidthLimit(viewportWidth, leftWidth, commentPaneOpen)
  const fittedOutlineWidth = clampOutlineWidth(outlineWidth, outlineMax)
  const state = useRef({ id: '', past: [], future: [], comments: [], outline: [], loading: false, current: null, closed: [], trail: [], trailIndex: -1, editAt: 0, opening: 0, discardedHistory: new Map() })
  const pageHistory = useRef(null)
  pageHistory.current ??= createPageHistory()
  const tabScroll = useRef(null)
  tabScroll.current ??= createTabScroll()
  const app = useRef({})
  const titleInput = useRef(null)
  const feedbackInput = useRef(null)
  const imageInput = useRef(null)
  const scroller = useRef(null)
  const pageArea = useRef(null)
  const article = useRef(null)
  const commentsLane = useRef(null)
  const draftInput = useRef(null)
  const writing = useRef(null)
  const tabStrip = useRef(null)
  const tabPositions = useRef(null)
  const tabDrag = useRef(null)
  const pageDrag = useRef(null)
  const appRoot = useRef(null)
  const tooltip = useRef(null)

  function selectComment(id, focusTarget = false) { setCommentTarget(id ? { id, focusTarget } : null) }

  useEffect(() => showHoverTooltips(appRoot.current, tooltip.current), [])
  useEffect(() => {
    const resized = () => setViewportWidth(innerWidth)
    window.addEventListener('resize', resized)
    return () => window.removeEventListener('resize', resized)
  }, [])
  useLayoutEffect(() => {
    const collapse = fitOutlinePanels(viewportWidth, leftWidth, {
      sidebar: leftWidth > 0, comments: commentPaneOpen, outline: outlineOpen,
    }, panelOrder.current, composingComment)
    if (collapse === 'sidebar') { showSidebar(false); setPeek(false) }
    if (collapse === 'comments') setShowComments(false)
    if (collapse === 'outline') closeOutline()
  }, [viewportWidth, leftWidth, commentPaneOpen, outlineOpen, composingComment])
  useEffect(() => {
    let received = false
    const receive = e => {
      received = true
      if (e.detail.manual) {
        dismissUpdate(undefined)
        setInstalledNotice(null)
      }
      setUpdate(e.detail)
    }
    window.addEventListener('ernest-update', receive)
    native('updateStatus').then(status => { if (!received) setUpdate(status) }).catch(() => {})
    return () => {
      window.removeEventListener('ernest-update', receive)
      clearTimeout(typingTimer.current)
    }
  }, [])
  useLayoutEffect(() => {
    if (overlay === 'feedback') feedbackInput.current?.focus({ preventScroll: true })
  }, [overlay])

  function tabElements() {
    return Array.from(tabStrip.current?.children ?? [], slot => [slot.dataset.page, slot.firstElementChild])
  }
  useLayoutEffect(() => {
    animatePositions(tabPositions.current, tabElements(), 'left')
    tabPositions.current = null
  }, [tabs, tabPreview])

  function followLink(event) {
    return handleEditorLinkClick(event, app.current.commentPaneOpen,
      id => app.current.open(id).catch(() => {}),
      href => app.current.send('openURL', { text: href }).catch(() => {}))
  }

  const editor = useEditor({
    extensions,
    content: '',
    editable: false,
    editorProps: {
      attributes: { spellcheck: 'true', 'aria-label': 'Page body' },
      handleDOMEvents: {
        click(_view, event) {
          return handleEditorLinkDOMClick(event, followLink)
        },
      },
      handleKeyDown(view, event) { return app.current.editorKey?.(view, event) ?? false },
      handlePaste(_view, event) {
        const files = [...(event.clipboardData?.files ?? [])].filter(file => file.type.startsWith('image/'))
        if (!files.length) return false
        files.forEach(file => app.current.addImage(file))
        return true
      },
      handleDrop(view, event, _slice, moved) {
        if (moved) {
          const doc = view.state.doc
          const before = capturePositions(blockElements(view), 'top')
          if (before) requestAnimationFrame(() => {
            if (!view.isDestroyed && view.state.doc !== doc) animatePositions(before, blockElements(view), 'top')
          })
          return false
        }
        const files = [...(event.dataTransfer?.files ?? [])].filter(file => file.type.startsWith('image/'))
        if (!files.length) return false
        files.forEach(file => app.current.addImage(file))
        return true
      },
      handleClick(_view, _pos, event) {
        if (followLink(event)) return true
        const thread = editorCommentThread(event.target)
        if (thread) { selectComment(thread, 'marker'); app.current.openComments(); return true }
        return false
      },
    },
    onTransaction({ editor, transaction, appendedTransactions }) {
      setCaretComment(commentAtCaret(editor.state)?.attrs.thread ?? null)
      if (!state.current.loading && (transaction.docChanged || appendedTransactions.some(tr => tr.docChanged))) {
        setCommentRange(range => mapCommentRange(range, [transaction, ...appendedTransactions]))
      }
    },
    onUpdate() { app.current.edit?.() },
    onSelectionUpdate({ transaction }) { if (!transaction.docChanged) app.current.inspect?.() },
  })

  const pageFind = useEditorState({
    editor,
    selector: ({ editor }) => editor && pageFindKey.getState(editor.state),
    equalityFn: (a, b) => a === b,
  })
  const findTotal = pageFind?.ranges.length ?? 0
  const linkedPoints = useEditorState({
    editor,
    selector: ({ editor }) => {
      if (!outlineOpen || !editor || !outline.length) return []
      const passages = outlinePassages(editor.state)
      return outline.map(point => passages.has(point.id))
    },
    equalityFn: (a, b) => a.length === b.length && a.every((linked, index) => linked === b[index]),
  })
  useLayoutEffect(() => {
    if (!editor) return
    const text = findOpen ? query : ''
    if (pageFindKey.getState(editor.state).query === text) return
    editor.view.dispatch(editor.state.tr.setMeta(pageFindKey, text))
    const match = pageFindKey.getState(editor.state).ranges[0]
    if (match) scrollToMatch(match)
  }, [editor, findOpen, query])

  useEffect(() => {
    if (!editor) return
    return installBlockDrag(editor, writing.current, scroller.current, () => {
      setSelection(null)
      setSlash(null)
    })
  }, [editor])

  useEffect(() => {
    if (!editor) return
    const before = event => app.current.beforeEdit(event)
    editor.on('beforeTransaction', before)
    return () => { editor.off('beforeTransaction', before) }
  }, [editor])

  const toolbarSelection = !overlay && !slash && !menu && selection
  const mathToolbar = isMathBlockSelection(toolbarSelection)
  const imageToolbar = isImageSelection(toolbarSelection)
  const textAlignment = useEditorState({
    editor,
    selector: ({ editor }) => {
      if (!(editor?.state.selection instanceof TextSelection) || editor.state.selection.empty) return ''
      return [...selectedTextAlignments(editor.state)].join(' ')
    },
  })
  const selectionCounts = toolbarSelection && selectedTextCounts(editor.state)
  useLayoutEffect(() => {
    if (!editor || !toolbarSelection) return
    return observeSelectionToolbar(editor.view, selectionToolbar.current, [
      scroller.current, pageArea.current, writing.current,
    ])
  }, [editor, toolbarSelection, sidebar, focus])

  useLayoutEffect(() => {
    const dom = editor?.view.dom
    if (!dom || overlay || menu) return
    return observeEditorLinkHover(dom, linkPreviewCard, setHoveredLink, anchor => {
      const position = dom.contains(anchor) ? editor.view.posAtDOM(anchor, 0) : null
      editor.commands.focus(position, { scrollIntoView: false })
    })
  }, [editor, active, overlay, menu, sidebar, focus])

  async function importGoogleDoc(href, asSubpage = false) {
    if (importing) return
    const parent = asSubpage ? state.current.id : null
    setImporting(href); setError('')
    try {
      const id = await send('importGoogleDoc', parent ? { text: href, parent } : { text: href })
      const list = await refresh()
      if (parent && state.current.id === parent && editor) {
        const { state: doc } = editor, type = doc.schema.marks.link, tr = doc.tr
        doc.doc.descendants((node, pos) => {
          const mark = node.isText && node.marks.find(mark => mark.type === type && mark.attrs.href === href)
          if (mark) tr.addMark(pos, pos + node.nodeSize, type.create({ ...mark.attrs, href: pageLink(id) }))
        })
        if (tr.docChanged) editor.view.dispatch(tr)
      } else if (!parent) {
        setOverlay('')
        await open(id, { newTab: true })
      }
      setNotice('Imported “' + displayTitle(id, list) + '”')
    } catch {} finally { setImporting('') }
  }
  async function uploadToGoogle(id) {
    if (!id || uploading) return
    if (google[id]) { await send('openURL', { text: google[id].url }); return }
    setUploading(id); setError('')
    try {
      if (id === state.current.id) await flushEdits()
      await send('googleUpload', { id })
      setNotice('Uploaded “' + displayTitle(id) + '” to Google Docs')
    } catch {} finally { setUploading('') }
  }
  async function resolveConflict(keep) {
    const id = conflictPage
    setOverlay(''); setConflictPage('')
    try {
      if (id === state.current.id) await flushEdits()
      setGoogle(await send('googleResolve', { id, keep }))
      setNotice(keep === 'google' ? 'Loaded the Google Docs version' : 'Google Doc updated from Ernest')
    } catch {}
  }
  function send(action, params) {
    return native(action, params).catch(err => { setError(err.message); throw err })
  }
  async function refresh() { const list = await send('pages'); setPages(list); return list }
  function displayTitle(id, list = pages) { return list.find(item => item.id === id)?.title ?? names(id).at(-1) }
  const visible = pages.filter(page => !page.id.startsWith('feedback/'))
  const page = pages.find(page => page.id === active)

  function inspect() {
    if (!editor || state.current.loading) return
    if (editor.view.dragging) {
      setSelection(null)
      setSlash(null)
      return
    }
    const currentSelection = editor.state.selection
    const { from, to, empty, $from } = currentSelection
    setSelection(hasSelectionToolbar(currentSelection) ? currentSelection : null)
    if (empty && $from.parent.isTextblock && $from.parent.type.name !== 'codeBlock') {
      const start = Math.max(0, $from.parentOffset - 57)
      const text = $from.parent.textBetween(start, $from.parentOffset, undefined, '\ufffc')
      const match = /(?:^|\s)\/([^/\n]{0,55})$/.exec(text)
      if (match) {
        const start = from - match[1].length - 1
        if (state.current.dismissedSlash === start) return
        setSlash(old => old?.query === match[1] && old?.from === start ? old : {
          from: start, to: from, query: match[1],
        })
        return
      }
    }
    state.current.dismissedSlash = null
    setSlash(null)
  }

  function persist(track = false) {
    const session = state.current
    if (!editor || session.loading || !session.id) return
    if (!session.dirty && !track) return sendPending(session)
    clearTimeout(session.editTimer)
    if (track) recordEdit(session, Date.now())
    const timing = takeEditTiming(session)
    const value = snapshot(editor, session.comments, editor.storage.canvas.data, session.outline)
    const old = session.current
    const changed = !old || JSON.stringify(value) !== JSON.stringify(old)
    if (!changed && !session.pendingSave) return session.saving
    if (changed && timing && old) {
      if (timing.startsGroup) session.past = [...session.past.slice(-11), old]
      session.editAt = timing.last
      session.future = []
      pageHistory.current.clearRedo()
    }
    if (changed) {
      if (old?.text !== value.text) session.markdown = value.text
      session.current = value
      const { undo, redo } = compactHistory(session.past, session.future)
      session.past = undo
      session.future = redo
      session.pendingSave = { id: session.id, ...value, text: session.markdown, undo, redo, historyVersion: 1 }
    }
    count()
    return sendPending(session)
  }
  function sendPending(session) {
    if (!session.pendingSave) return session.saving
    if (!session.saving) session.saving = savePending(session).finally(() => { session.saving = null })
    return session.saving
  }
  async function flushEdits() {
    const session = state.current
    while (session.dirty || session.saving || session.pendingSave) await persist()
  }
  async function savePending(session) {
    while (session.pendingSave) {
      const value = session.pendingSave
      session.pendingSave = null
      try {
        const payload = await storeInlineImages(value)
        const result = await send('save', { ...payload, expectedRevision: session.diskRevision })
        session.diskRevision = result.revision
        session.discardedHistory.delete(value.id)
        if (result.recoveredPage) {
          const recovered = result.recoveredPage
          const replace = id => id === value.id ? recovered : id
          session.id = recovered
          if (session.pendingSave) session.pendingSave.id = recovered
          session.trail = session.trail.map(replace)
          assignTabs((session.tabs ?? []).map(replace), replace)
          session.savedTitle = names(recovered).at(-1)
          setActive(recovered); setTitle(session.savedTitle)
          localStorage.setItem('lastPage', recovered)
          setNotice('The original page moved. Your writing was saved in “' + names(recovered).at(-1) + '”.')
          refresh().catch(() => {})
        }
        if (result.conflictCopy) {
          const list = await refresh().catch(() => pages)
          setError('Your writing was saved. The disk version was kept as “' + displayTitle(result.conflictCopy, list) + '”.')
        }
      } catch (error) {
        session.pendingSave ??= value
        throw error
      }
    }
  }
  async function storeInlineImages(value) {
    const values = [value, ...value.undo, ...value.redo]
    if (!values.some(item => /data:image\//i.test(item.text))) return value
    const replacements = new Map()
    for (const item of values) {
      await externalizeInlineImages(item.text, source => send('storeImage', { id: value.id, text: source }), replacements)
    }
    if (!replacements.size) return value
    const replace = item => ({ ...item, text: replaceInlineImages(item.text, replacements) })
    const session = state.current
    const tr = editor.state.tr
    tr.doc.descendants((node, pos) => {
      if (node.type.name === 'image' && replacements.has(node.attrs.src)) {
        tr.setNodeMarkup(pos, undefined, { ...node.attrs, src: replacements.get(node.attrs.src) })
      }
    })
    if (tr.docChanged) {
      session.loading = true
      editor.view.dispatch(tr)
      session.loading = false
    }
    session.current = replace(session.current)
    session.markdown = replaceInlineImages(session.markdown, replacements)
    session.past = session.past.map(replace)
    session.future = session.future.map(replace)
    return { ...replace(value), undo: value.undo.map(replace), redo: value.redo.map(replace) }
  }
  async function flushForQuit() {
    try {
      await flushEdits()
      await rename()
      return true
    } catch {
      return false
    }
  }
  function count() {
    if (editor) setWordCount(editor.getText().trim().split(/\s+/).filter(Boolean).length)
  }
  function breakEditGroup() {
    persist()?.catch(() => {})
    state.current.editAt = 0
  }
  function beforeEdit({ transaction, nextState }) {
    const session = state.current
    if (!session.loading && !transaction.before.eq(nextState.doc) && !isTypingChange(transaction)) {
      breakEditGroup()
      session.isolateEdit = true
    }
  }
  function edit() {
    const session = state.current
    if (session.loading || !session.id) return
    const now = Date.now()
    recordEdit(session, now)
    clearTimeout(session.editTimer)
    if (session.isolateEdit) {
      session.isolateEdit = false
      breakEditGroup()
    } else {
      session.editTimer = setTimeout(() => persist()?.catch(() => {}), Math.min(300, Math.max(0, 1500 - (now - session.dirtySince))))
    }
    inspect()
    if (typewriter) {
      const coords = editor.view.coordsAtPos(editor.state.selection.from)
      scroller.current?.scrollBy(0, coords.top - innerHeight / 2)
    }
  }
  function apply(value) {
    const session = state.current
    session.loading = true
    setCommentRange(null)
    setSelection(null)
    setSlash(null)
    session.comments = value.comments ?? []
    session.outline = value.outline ?? []
    loadSnapshot(editor, value)
    setComments(session.comments)
    setOutline(session.outline)
    activatePoint(null)
    session.loading = false
    count()
  }
  function canUseHistory(redo = false) {
    const session = state.current
    if (session.dirty) return !redo
    return Boolean(session.current && (redo ? session.future : session.past).length)
  }
  function history(redo = false, focusEditor = true) {
    persist()?.catch(() => {})
    const session = state.current
    const from = redo ? session.future : session.past
    if (!session.id || !from.length) return false
    const to = redo ? session.past : session.future
    const canvasFocused = document.activeElement?.closest('.diagram')
    const focusedOutline = document.activeElement?.closest('.outline-sidebar')
    to.push(session.current)
    const value = from.pop()
    if (focusedOutline) {
      flushSync(() => apply(value))
      if (!focusedOutline.contains(document.activeElement)) focusedOutline.focus({ preventScroll: true })
    } else apply(value)
    session.editAt = 0
    session.dirty = true
    persist()?.catch(() => {})
    if (focusEditor && !canvasFocused) editor.commands.focus()
    return true
  }
  async function runHistory(redo, target) {
    const session = state.current
    const inOutline = Boolean(target?.closest('.outline-sidebar'))
    if (target && target === titleInput.current) {
      const draft = target.value !== session.savedTitle
      if (draft || (redo && session.titleDraftUndone)) {
        session.titleDraftUndone = document.execCommand(redo ? 'redo' : 'undo') && !redo
        return
      }
    } else if (!inOutline && target?.closest('input, textarea, select')) {
      document.execCommand(redo ? 'redo' : 'undo')
      return
    }
    const inEditor = Boolean(target?.closest('.writing'))
    await pageHistory.current.move(redo, () => {
      persist()?.catch(() => {})
      return (inEditor || inOutline) && history(redo, inEditor)
    }, () => history(redo, false))
  }

  async function open(id, options = {}) {
    if (!id || !editor) return
    const session = state.current
    const request = ++session.opening
    let doc
    while (request === session.opening) {
      await flushEdits()
      const current = session.current
      doc = await send('openPage', { id })
      if (!session.dirty && current === session.current) break
    }
    if (request !== session.opening) return
    const old = session.id
    tabScroll.current.show(scroller.current, old, id, () => flushSync(() => loadPage(id, doc)), () => {
      if (options.title && titleInput.current) {
        titleInput.current.focus({ preventScroll: true })
        titleInput.current.select()
      } else if (options.focus !== false) {
        const { view } = editor
        const { doc, selection, tr } = view.state
        const start = Selection.atStart(doc)
        if (!selection.eq(start)) view.dispatch(tr.setSelection(start))
        view.focus()
      }
    })
    const list = session.tabs ?? []
    const next = list.includes(id) ? list : options.newTab || !old ? [...list, id] :
      list.includes(old) ? list.map(item => item === old ? id : item) : [...list, id]
    assignTabs(next)
    if (!options.navigate && session.trail[session.trailIndex] !== id) {
      session.trail = [...session.trail.slice(0, session.trailIndex + 1), id]
      session.trailIndex = session.trail.length - 1
    }
    if (!id.startsWith('feedback/')) localStorage.setItem('lastPage', id)
    if (options.passage) selectMatch(findTextMatches(editor.state.doc, options.passage)[0])
  }
  function loadPage(id, doc) {
    const session = state.current
    const value = { text: doc.markdown, comments: doc.comments ?? [], marks: doc.marks ?? [], canvases: doc.canvases ?? {}, outline: doc.outline ?? [] }
    session.id = id
    session.savedTitle = doc.title
    session.markdown = doc.markdown
    session.diskRevision = doc.revision
    const restoreHistory = doc.historyVersion === 1 && session.discardedHistory.get(id) !== doc.revision
    session.past = restoreHistory ? doc.undo ?? [] : []
    session.future = restoreHistory ? doc.redo ?? [] : []
    session.editAt = 0
    setActive(id); setTitle(session.savedTitle); setError(''); setSelection(null); selectComment(null)
    setOverlay(current => current === 'comment' ? '' : current)
    apply(value)
    if (!editor.isEditable) editor.setEditable(true, false)
    session.current = snapshot(editor, session.comments, editor.storage.canvas.data, session.outline)
  }
  async function reloadFromDisk(changedID) {
    await refresh()
    const session = state.current
    const { id, opening } = session
    if (!id || (changedID && changedID !== id)) return
    await flushEdits()
    if (id !== session.id || opening !== session.opening || session.dirty || session.pendingSave || session.saving) return
    const current = session.current
    const doc = await send('openPage', { id })
    if (id === session.id && opening === session.opening && current === session.current &&
        !session.dirty && !session.pendingSave && !session.saving) {
      if (doc.revision !== session.diskRevision) {
        session.discardedHistory.set(id, doc.revision)
        loadPage(id, doc)
      } else if (doc.title !== session.savedTitle) {
        const previousTitle = session.savedTitle
        session.savedTitle = doc.title
        setTitle(current => current === previousTitle ? doc.title : current)
      }
    }
  }
  function assignTabs(next, replace) {
    tabPositions.current ??= capturePositions(tabElements(), 'left')
    tabScroll.current.retain(next, replace)
    state.current.tabs = next
    setTabs(next)
    localStorage.setItem('openTabs', JSON.stringify(next))
  }
  async function create(parent = null) {
    await pageHistory.current.perform(async () => {
      await flushEdits()
      const id = await send('create', parent ? { parent } : {})
      await refresh().then(() => open(id, { newTab: true, title: true })).catch(() => {})
      return createdPageHistory(id)
    })
  }
  async function rename() {
    const session = state.current
    if (!session.renaming) {
      if (!session.id) return
      const nextTitle = titleInput.current?.value ?? title
      if (session.savedTitle === nextTitle) return
      if (!nextTitle.trim()) { setTitle(session.savedTitle); return }
      session.renaming = commitTitle(session.id, session.savedTitle, nextTitle).finally(() => { session.renaming = null })
    }
    return session.renaming
  }
  async function commitTitle(id, previousTitle, nextTitle) {
    await pageHistory.current.perform(async () => {
      const next = await renamePage(id, { text: nextTitle })
      return {
        undo: () => renamePage(next, { destination: id, text: previousTitle }),
        redo: () => renamePage(id, { destination: next, text: nextTitle }),
      }
    })
  }
  async function renamePage(id, params) {
    await flushEdits()
    const { id: next, title: nextTitle } = await send('rename', { id, ...params })
    const session = state.current
    if (session.id === id) {
      session.savedTitle = nextTitle
      setTitle(nextTitle)
    }
    if (next !== id) {
      const replace = item => item === id ? next : isPageOrChild(item, id) ? next.slice(0, -3) + item.slice(id.length - 3) : item
      session.trail = session.trail.map(replace)
      session.closed = session.closed.map(replace)
      assignTabs((session.tabs ?? []).map(replace), replace)
      setPin(current => replace(current ?? ''))
      if (isPageOrChild(session.id, id)) {
        session.id = replace(session.id)
        setActive(session.id)
        localStorage.setItem('lastPage', session.id)
      }
    }
    await refresh().catch(() => {})
    return next
  }
  async function closeTab(id = active) {
    if (!id) return
    const remaining = tabs.filter(item => item !== id)
    state.current.closed.push(id)
    if (id === active) {
      if (!remaining.length) {
        await flushEdits()
        await send('closeWindow')
        return
      }
      await open(remaining[Math.max(0, tabs.indexOf(id) - 1)], { newTab: true })
    }
    assignTabs(remaining)
  }
  async function closeOtherTabs(id) {
    if (id !== active) await open(id, { newTab: true })
    state.current.closed.push(...tabs.filter(item => item !== id))
    assignTabs([id])
  }
  async function trashPage(id) {
    if (!id) return
    await pageHistory.current.perform(async () => {
      let token = await removePage(id)
      if (token) return {
        undo: () => restorePage(token),
        redo: async () => { token = await removePage(id) },
      }
    })
  }
  function createdPageHistory(id) {
    let token
    return {
      undo: async () => { token = await removePage(id) },
      redo: () => restorePage(token),
    }
  }
  async function restorePage(token) {
    const { id, pin } = await send('restoreTrash', { text: token })
    setPin(pin ?? '')
    await refresh().then(() => open(id, { newTab: true, focus: false })).catch(() => {})
  }
  async function removePage(id) {
    const session = state.current
    await flushEdits()
    const token = await send('trash', { id })
    const remaining = (session.tabs ?? []).filter(tab => !isPageOrChild(tab, id))
    session.closed = session.closed.filter(tab => !isPageOrChild(tab, id))
    const { trail, index } = removePageFromTrail(session.trail, session.trailIndex, id)
    session.trail = trail
    session.trailIndex = index
    setPin(current => current && isPageOrChild(current, id) ? '' : current)
    if (isPageOrChild(session.id, id)) {
      ++session.opening
      session.id = ''
      session.current = null
      session.past = []
      session.future = []
      setActive(''); setTitle('')
      apply({ text: '' })
      editor.setEditable(false, false)
    }
    assignTabs(remaining)
    await refresh().then(all => {
      if (session.id) return
      const next = trail[index] ?? remaining.at(-1) ?? all.find(item => !item.id.startsWith('feedback/'))?.id
      if (next) return open(next, { newTab: true, focus: false })
    }).catch(() => {})
    return token
  }
  async function setTodo(id, enabled) {
    await pageHistory.current.perform(async () => {
      const { previous, wasPinned } = await applyTodo(id, enabled)
      if (previous !== enabled) return {
        undo: () => applyTodo(id, previous, wasPinned),
        redo: () => applyTodo(id, enabled),
      }
    })
  }
  async function applyTodo(id, enabled, restorePin = false) {
    breakEditGroup()
    const result = await send('todo', { id, enabled, restorePin })
    setPin(result.pin ?? '')
    await refresh().catch(() => {})
    return result
  }
  async function togglePin(id) {
    await pageHistory.current.perform(async () => {
      const { previous, pin } = await applyPin({ id })
      await open(id).catch(() => {})
      return {
        undo: () => applyPin({ id: previous, enabled: Boolean(previous) }),
        redo: () => applyPin({ id: pin, enabled: Boolean(pin) }),
      }
    })
  }
  async function applyPin(params) {
    breakEditGroup()
    const result = await send('pin', params)
    setPin(result.pin ?? '')
    return result
  }

  function updateComments(next) {
    state.current.comments = next
    setComments(next)
    persist(true)?.catch(() => {})
  }
  function activatePoint(id) {
    setActivePoint(id)
    editor.view.dispatch(editor.state.tr.setMeta(activeOutlineKey, id))
  }
  function recordPanelOpen(panel) {
    panelOrder.current = [...panelOrder.current.filter(item => item !== panel), panel]
  }
  function openComments() {
    if (!commentPaneOpen) recordPanelOpen('comments')
    setShowComments(true)
  }
  function closeOutline() {
    setShowOutline(false)
    if (activePoint) activatePoint(null)
  }
  function outlineSelection() {
    const selection = editor?.state.selection
    return selection instanceof TextSelection && canAnchorOutline(editor, selection) ? selection : null
  }
  function jumpToPoint(id) {
    const passage = outlinePassage(editor.state, id)
    setSelection(null)
    activatePoint(passage ? id : null)
    if (passage) scrollToMatch(passage)
  }
  function linkPoint(id, range) {
    if (range && (range.$from.doc !== editor.state.doc || !canAnchorOutline(editor, range))) return
    updateOutline(state.current.outline, { transaction: changeOutlinePassage(editor.state, id, range) })
    if (range) jumpToPoint(id)
    else if (activePoint === id) activatePoint(null)
  }
  function removePoint(id) {
    updateOutline(deleteOutlinePoint(state.current.outline, id), { transaction: changeOutlinePassage(editor.state, id, null) })
    if (activePoint === id) activatePoint(null)
  }
  function reorderPoint(id, target, after) {
    const current = state.current.outline
    const next = moveOutlinePoint(current, id, target, after)
    if (next === current) return false
    updateOutline(next)
    return true
  }
  function updateOutline(next, { typing = false, transaction } = {}) {
    const session = state.current
    if (!session.id || next === session.outline && (!transaction || transaction.before.eq(transaction.doc))) return
    if (!typing) breakEditGroup()
    if (transaction?.docChanged) {
      session.loading = true
      editor.view.dispatch(transaction.setMeta('preventUpdate', true))
      session.loading = false
    }
    session.outline = next
    setOutline(next)
    persist(true)?.catch(() => {})
    if (!typing) session.editAt = 0
  }
  function draftComment() {
    if (!editor?.isEditable || !(editor.state.selection instanceof TextSelection) || editor.state.selection.empty) return
    setCommentRange({ from: editor.state.selection.from, to: editor.state.selection.to })
    if (overlay !== 'comment') setNote('')
    setSelection(null); openComments(); setOverlay('comment')
  }
  function saveComment() {
    const range = commentRange
    if (!note.trim() || !canAnchorComment(editor, range)) return
    const id = crypto.randomUUID()
    state.current.comments = [...comments, { id, text: note.trim(), author: 'me', created: new Date().toISOString(), replies: [], resolved: false }]
    editor.chain().setTextSelection(range).setMark('comment', { thread: id }).run()
    setComments(state.current.comments); openComments(); selectComment(id); setOverlay(''); setNote(''); setSelection(null)
    persist(true)?.catch(() => {})
  }
  async function saveFeedback() {
    if (!note.trim()) return
    await send('feedback', { text: note.trim(), page: state.current.id })
    setOverlay(''); setNote(''); setNotice('Feedback saved'); await refreshFeedback(); await refresh()
  }
  async function refreshFeedback() {
    setFeedback(await send('feedbackNotes') ?? [])
  }
  function setLink() {
    setNote(editor?.getAttributes('link').href ?? ''); setOverlay('link'); setSelection(null)
  }
  function commitLink() {
    const href = note.trim()
    if (!href) editor?.chain().focus().unsetLink().run()
    else {
      const target = /^(https?:|mailto:|ernest:)/i.test(href) ? href : 'https://' + href
      const chain = editor.chain().focus()
      if (editor.state.selection.empty) chain.insertContent({ type: 'text', text: href, marks: [{ type: 'link', attrs: { href: target } }] }).run()
      else chain.setLink({ href: target }).run()
    }
    setOverlay(''); setNote('')
  }
  async function addImage(file) {
    if (!file?.type.startsWith('image/')) return
    if (file.size > 8 * 1024 * 1024) { setError('Choose an image smaller than 8 MB.'); return }
    const id = state.current.id
    try {
      const text = await new Promise((resolve, reject) => {
        const reader = new FileReader()
        reader.onload = () => resolve(reader.result)
        reader.onerror = () => reject(reader.error)
        reader.readAsDataURL(file)
      })
      const src = await send('storeImage', { id, text })
      if (src && state.current.id === id) editor.chain().focus().setImage({ src, alt: file.name }).run()
    } catch (error) {
      setError(error.message)
    }
  }

  function scrollToMatch(match) {
    const coords = editor.view.coordsAtPos(match.from)
    scroller.current?.scrollBy(0, coords.top - innerHeight / 2)
  }
  function selectMatch(match) {
    if (!match) return
    editor.commands.setTextSelection(match)
    scrollToMatch(match)
  }
  function findAt(direction = 1) {
    if (findOpen) {
      if (!pageFindKey.getState(editor.state).ranges.length) return
      editor.view.dispatch(editor.state.tr.setMeta(pageFindKey, direction))
      const { ranges, index } = pageFindKey.getState(editor.state)
      scrollToMatch(ranges[index])
    } else {
      const { doc, selection } = editor.state
      const ranges = findTextMatches(doc, query)
      if (!ranges.length) return
      const index = ranges.findIndex(({ from }) => from >= selection.from)
      const current = index === -1 ? ranges.length : index
      const next = current + (direction < 0 ? -1 : Number(ranges[current]?.from === selection.from))
      selectMatch(ranges[(next + ranges.length) % ranges.length])
    }
  }
  function closeFind() {
    setOverlay('')
    if (!editor) return
    restoreFindFocus(editor)
  }
  function moveBlock(mode) {
    const { $from } = editor.state.selection
    const index = $from.index(0)
    const doc = editor.state.doc
    if (index >= doc.childCount) return
    const nodes = []
    doc.forEach(node => nodes.push(node))
    if (mode === 'duplicate') nodes.splice(index + 1, 0, nodes[index])
    else if (mode === 'deleteBlock') nodes.splice(index, 1)
    else {
      const other = index + (mode === 'up' ? -1 : 1)
      if (other < 0 || other >= nodes.length) return
      ;[nodes[index], nodes[other]] = [nodes[other], nodes[index]]
    }
    if (!nodes.length) nodes.push(editor.schema.nodes.paragraph.create())
    const tr = editor.state.tr.replaceWith(0, doc.content.size, nodes)
    const target = mode === 'up' ? index - 1 : mode === 'down' ? index + 1 : index
    const pos = nodes.slice(0, target).reduce((sum, node) => sum + node.nodeSize, 0)
    editor.view.dispatch(tr.setSelection(TextSelection.near(tr.doc.resolve(Math.min(pos + 1, tr.doc.content.size)))))
    editor.commands.focus()
  }
  function checkItem() {
    const { $from } = editor.state.selection
    for (let depth = $from.depth; depth > 0; depth--) {
      const node = $from.node(depth)
      if (node.type.name === 'taskItem') {
        editor.view.dispatch(editor.state.tr.setNodeMarkup($from.before(depth), undefined, { ...node.attrs, checked: !node.attrs.checked }))
        break
      }
    }
  }

  async function run(action) {
    const session = state.current
    const target = document.activeElement
    if (target instanceof HTMLInputElement || target instanceof HTMLTextAreaElement) {
      if (action === 'plainPaste') { document.execCommand('paste'); return }
    }
    if (/^tab[1-9]$/.test(action)) { await open(Number(action.at(-1)) === 9 ? tabs.at(-1) : tabs[Number(action.at(-1)) - 1], { newTab: true }); return }
    const chain = () => editor.chain().focus()
    switch (action) {
      case 'newPage': await create(); break
      case 'newChild': await create(session.id || null); break
      case 'newTab': setQuery(''); setOverlay('newTab'); break
      case 'closeWindow': await flushEdits(); await send(action); break
      case 'closeTab': await closeTab(); break
      case 'save': await flushEdits(); setGoogle(await send('googleFlush', { interactive: true })); break
      case 'googleUpload': await uploadToGoogle(session.id); break
      case 'reopenTab': await open(session.closed.pop(), { newTab: true }); break
      case 'nextTab': case 'previousTab': await open(tabCycleTarget(tabs, active, action === 'nextTab' ? 1 : -1), { newTab: true }); break
      case 'back': case 'forward': {
        const i = session.trailIndex + (action === 'back' ? -1 : 1)
        if (session.trail[i]) { session.trailIndex = i; await open(session.trail[i], { navigate: true }) }
        break
      }
      case 'sidebar':
        if (!sidebar) recordPanelOpen('sidebar')
        showSidebar(!sidebar); setPeek(false)
        break
      case 'outlineSidebar':
        if (outlineOpen) closeOutline()
        else if (active) { recordPanelOpen('outline'); setShowOutline(true) }
        break
      case 'focus':
        if (!focus && activePoint) activatePoint(null)
        setFocus(!focus); setPeek(false)
        break
      case 'typewriter': setTypewriter(!typewriter); break
      case 'theme': setTheme(document.documentElement.dataset.theme === 'dark' || (theme === 'system' && matchMedia('(prefers-color-scheme: dark)').matches) ? 'light' : 'dark'); break
      case 'narrower': setWidth(Math.max(0, width - 1)); break
      case 'wider': setWidth(Math.min(2, width + 1)); break
      case 'larger': setFontSize(Math.min(29, fontSize + 1)); break
      case 'smaller': setFontSize(Math.max(12, fontSize - 1)); break
      case 'resetText': setFontSize(17); break
      case 'fullscreen': case 'autoLayout': {
        const diagram = document.activeElement?.closest('.diagram')
        if (diagram) diagram.querySelector('button[aria-label="' + (action === 'fullscreen' ? 'Canvas full screen' : 'Auto layout') + '"]')?.click()
        else if (action === 'fullscreen') await send(action)
        break
      }
      case 'search': {
        const next = searchCommand(overlay, editor.isFocused ? editor : null)
        if (next === 'close') { setOverlay(''); editor.commands.focus() }
        else if (next === 'link') setLink()
        else { setQuery(''); setOverlay('search') }
        break
      }
      case 'find': case 'replace': {
        const next = pageFindOverlay(overlay, action)
        if (next) { setQuery(''); setOverlay(next) }
        else closeFind()
        break
      }
      case 'findNext': findAt(); break
      case 'findPrevious': findAt(-1); break
      case 'bold': chain().toggleBold().run(); break
      case 'italic': chain().toggleItalic().run(); break
      case 'underline': chain().toggleUnderline().run(); break
      case 'strike': chain().toggleStrike().run(); break
      case 'code': chain().toggleCode().run(); break
      case 'link': setLink(); break
      case 'highlight': chain().toggleHighlight({ color: 'var(--tint-3)' }).run(); break
      case 'clear': chain().unsetAllMarks().clearNodes().run(); break
      case 'block0': case 'block1': case 'block2': case 'block3': case 'block4':
      case 'block5': case 'block6': case 'block7': case 'block8': case 'block9':
        blockCommands[action](chain()).run(); break
      case 'divider': chain().setHorizontalRule().run(); break
      case 'mathBlock': chain().insertContent({ type: 'mathBlock' }).run(); break
      case 'canvas': chain().insertContent({ type: 'canvas', attrs: { id: crypto.randomUUID() } }).run(); break
      case 'image': imageInput.current?.click(); break
      case 'date': case 'time': chain().insertContent(action === 'date' ? new Date().toLocaleDateString(undefined, { dateStyle: 'long' }) : new Date().toLocaleTimeString(undefined, { timeStyle: 'short' })).run(); break
      case 'outline': {
        const list = []
        editor.state.doc.descendants(node => { if (node.type.name === 'heading') list.push(node.textContent) })
        if (list.length) chain().insertContent({ type: 'bulletList', content: list.map(text => ({ type: 'listItem', content: [{ type: 'paragraph', content: [{ type: 'text', text }] }] })) }).run()
        break
      }
      case 'duplicate': case 'deleteBlock': moveBlock(action); break
      case 'moveUp': moveBlock('up'); break
      case 'moveDown': moveBlock('down'); break
      case 'checkItem': checkItem(); break
      case 'plainPaste': { const text = await send('pasteboard'); if (text) chain().insertContent({ type: 'text', text }).run(); break }
      case 'undo': case 'redo': await runHistory(action === 'redo', target); break
      case 'comment': draftComment(); break
      case 'comments':
        if (commentPaneOpen) setShowComments(false)
        else openComments()
        if (overlay === 'comment') setOverlay('')
        break
      case 'nextComment': case 'previousComment': {
        const list = comments.filter(item => !item.resolved)
        const i = list.findIndex(item => item.id === selectedComment)
        selectComment(list[(i + list.length + (action === 'nextComment' ? 1 : -1)) % list.length]?.id ?? null, 'thread')
        openComments()
        break
      }
      case 'resolveComment': if (selectedComment) updateComments(comments.map(item => item.id === selectedComment ? { ...item, resolved: !item.resolved } : item)); break
      case 'toggleTodo': if (page) await setTodo(active, !page.todo); break
      case 'trash': await trashPage(active); break
      case 'import': { const ids = await send('import'); await refresh(); if (ids.length) await open(ids[0], { newTab: true }); break }
      case 'export': setOverlay('export'); break
      case 'exportPDF': await exportAs('pdf'); break
      case 'print': await send('print'); break
      case 'reveal': await send('reveal'); break
      case 'feedback': case 'feedbackList':
        setNote(''); setFeedbackView('open'); setOverlay('feedback'); await refreshFeedback(); break
      case 'whatsNew': {
        const release = await send('installedUpdateNotes')
        setInstalledNotice({ ...release, state: 'installed', version: release?.version ?? version })
        break
      }
      case 'textColor': case 'settings': case 'shortcuts': case 'history': setOverlay(action); break
      default: break
    }
  }
  async function exportAs(format) {
    setOverlay('')
    await send('export', { format, title, text: format === 'txt' ? editor.getText() : editor.getMarkdown() })
  }
  function doRun(action) { run(action).catch(() => {}) }

  function useSlash(entry) {
    if (!slash || !entry) return
    editor.chain().focus().deleteRange({ from: slash.from, to: slash.to }).run()
    setSlash(null)
    doRun(entry[3])
  }
  function editorKey(view, event) {
    if (slash && ['ArrowDown', 'ArrowUp', 'Enter', 'Escape'].includes(event.key)) {
      if (event.key === 'Escape') { state.current.dismissedSlash = slash.from; setSlash(null) }
      else if (event.key === 'Enter') useSlash(slashItems[slashChosen])
      else setSlashChosen(i => Math.max(0, Math.min(slashItems.length - 1, i + (event.key === 'ArrowDown' ? 1 : -1))))
      event.preventDefault()
      return true
    }
    const shortcut = event.metaKey && !event.ctrlKey ? (
      event.key === 'Enter' ? event.shiftKey ? 'resolveComment' : 'checkItem'
        : event.shiftKey && event.key === 'ArrowUp' ? 'moveUp'
        : event.shiftKey && event.key === 'ArrowDown' ? 'moveDown'
        : commentNavigationShortcut(event)
    ) : null
    if (shortcut) { event.preventDefault(); doRun(shortcut); return true }
    if (event.key === 'Tab' && editor.isActive('taskItem')) {
      event.preventDefault()
      return event.shiftKey ? editor.commands.liftListItem('taskItem') : editor.commands.sinkListItem('taskItem')
    }
    if (event.key === 'Tab' && editor.isActive('listItem')) {
      event.preventDefault()
      return event.shiftKey ? editor.commands.liftListItem('listItem') : editor.commands.sinkListItem('listItem')
    }
    if (event.key === 'Escape' && !overlay && !(view.state.selection instanceof NodeSelection)) {
      const pos = view.state.selection.$from.depth ? view.state.selection.$from.before(1) : view.state.selection.from
      const node = view.state.doc.nodeAt(pos)
      if (node && NodeSelection.isSelectable(node)) {
        view.dispatch(view.state.tr.setSelection(NodeSelection.create(view.state.doc, pos)))
        return true
      }
    }
    return false
  }

  app.current = { beforeEdit, edit, inspect, editorKey, addImage, send, open, openComments, commentPaneOpen }
  const callbacks = useRef({})
  callbacks.current = { doRun, reloadFromDisk, flushForQuit }
  useEffect(() => {
    if (!editor) return
    send('bootstrap').then(async data => {
      setVersion(data.version); setPages(data.pages); setGoogle(data.google ?? {})
      setUpdateHistory(data.updateHistory ?? [])
      refreshFeedback().catch(() => {})
      const available = data.pages.filter(page => !page.id.startsWith('feedback/'))
      let saved
      try { saved = JSON.parse(localStorage.getItem('openTabs')) } catch {}
      const reopened = restoredTabs(saved, data.pages)
      const id = available.find(page => page.id === localStorage.getItem('lastPage'))?.id ?? reopened.at(-1) ?? available.sort(byRecent)[0]?.id
      if (reopened.length) assignTabs(reopened)
      if (id) await open(id, { newTab: true })
    }).catch(() => {})
    const command = e => callbacks.current.doRun(e.detail)
    const historyKey = event => handleHistoryKey(event, callbacks.current.doRun)
    const openPage = e => {
      if (e.detail !== state.current.id) app.current.open(e.detail).catch(() => {})
    }
    const reload = e => callbacks.current.reloadFromDisk(e.detail).catch(() => {})
    const flush = e => { e.detail.flush = callbacks.current.flushForQuit() }
    const googleStatus = e => setGoogle(e.detail ?? {})
    const googleConflict = e => { setConflictPage(e.detail); setOverlay('googleConflict') }
    window.addEventListener('ernest-google', googleStatus)
    window.addEventListener('ernest-google-conflict', googleConflict)
    const canvas = () => app.current.edit()
    window.addEventListener('ernest-command', command)
    window.addEventListener('keydown', historyKey, true)
    window.addEventListener('ernest-open-page', openPage)
    window.addEventListener('ernest-reload', reload)
    window.addEventListener('ernest-flush', flush)
    editor.on('canvasUpdate', canvas)
    return () => {
      window.removeEventListener('ernest-command', command)
      window.removeEventListener('keydown', historyKey, true)
      window.removeEventListener('ernest-open-page', openPage)
      window.removeEventListener('ernest-reload', reload)
      window.removeEventListener('ernest-flush', flush)
      window.removeEventListener('ernest-google', googleStatus)
      window.removeEventListener('ernest-google-conflict', googleConflict)
      editor.off('canvasUpdate', canvas)
    }
  }, [editor])

  useEffect(() => {
    document.documentElement.dataset.theme = theme
    localStorage.setItem('theme', theme)
    native('appearance', { text: theme }).catch(() => {})
  }, [theme])
  useEffect(() => {
    if (!notice) return
    const timer = setTimeout(() => setNotice(''), 2300)
    return () => clearTimeout(timer)
  }, [notice])
  useLayoutEffect(() => {
    const element = slashMenu.current
    if (!editor || !slash || !element) return
    const place = () => {
      const start = editor.view.coordsAtPos(slash.from)
      const caret = editor.view.coordsAtPos(slash.to, -1)
      element.style.maxHeight = ''
      const { width, height } = element.getBoundingClientRect()
      const { left, top, maxHeight } = slashMenuPosition(start, caret, width, height, innerWidth, innerHeight)
      Object.assign(element.style, { left: left + 'px', top: top + 'px', maxHeight: maxHeight + 'px' })
    }
    place()
    window.addEventListener('resize', place)
    return () => window.removeEventListener('resize', place)
  }, [editor, overlay, slash, slashItems])
  useEffect(() => {
    if (!slash) return
    let current = true
    setSlashChosen(0)
    if (!slash.query) setSlashItems(blocks)
    else send('rank', { text: slash.query, options: vectors(blocks) })
      .then(order => { if (current) setSlashItems(order.map(i => blocks[i]).slice(0, 8)) }).catch(() => {})
    return () => { current = false }
  }, [slash?.query])
  useEffect(() => {
    if (!['search', 'newTab'].includes(overlay)) return
    let current = true
    choose(0)
    const parsed = splitSearch(query)
    if (!query.trim()) {
      setHintLabel('')
      setResults([...visible].sort(byRecent).slice(0, 8).map(item => ({ kind: 'page', page: item.id, title: item.title })))
      return
    }
    const timer = setTimeout(() => {
      const text = parsed.query
      Promise.all([
        send('search', parsed),
        text ? send('rank', { text, options: vectors(commands) }) : Promise.resolve([]),
      ]).then(([found, order]) => {
        if (!current) return
        setHintLabel(found.hint)
        const hits = found.hits.slice(0, 24)
        const actions = order.slice(0, 4).map(i => ({ kind: 'command', title: commands[i][0], icon: commands[i][2], action: commands[i][3], keys: commands[i][4] }))
        if (!hits.length) setResults(actions)
        else setResults([...hits, ...actions])
      }).catch(() => {})
    }, 55)
    return () => { current = false; clearTimeout(timer) }
  }, [overlay, query, pages])

  useEffect(() => {
    if (!overlay) return
    const dismiss = event => {
      if (event.key !== 'Escape') return
      event.preventDefault()
      if (findOpen) closeFind()
      else { setOverlay(''); editor?.commands.focus() }
    }
    window.addEventListener('keydown', dismiss)
    return () => window.removeEventListener('keydown', dismiss)
  }, [overlay, editor])
  useEffect(() => {
    document.querySelector('.palette-row.selected, .slash-row.selected')?.scrollIntoView({ block: 'nearest' })
  }, [chosen, slashChosen])
  const draftAnchor = composingComment && editor ? commentDraftAnchor(editor, commentRange) : null
  const draftPosition = composingComment ? draftAnchor ?? commentRange?.from ?? null : null
  useLayoutEffect(() => {
    if (!editor || !hasCommentPane) return
    return observeCommentLayout(editor, scroller.current, article.current, commentsLane.current, draftPosition)
  }, [editor, active, hasCommentPane, comments, composingComment, draftPosition, fontSize, width, focus])
  useLayoutEffect(() => {
    if (!composingComment) return
    const input = draftInput.current
    const card = input?.closest('.comment-draft')
    if (commentsLane.current?.dataset.mode === 'markers') {
      card?.parentElement.querySelector('.comment-marker')?.focus({ preventScroll: true })
    }
    input?.focus({ preventScroll: true })
    card?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [composingComment])
  useLayoutEffect(() => {
    if (!commentTarget || commentsLane.current?.inert) return
    const card = document.getElementById('comment-' + commentTarget.id)
    const entry = card?.parentElement
    if (commentTarget.focusTarget && commentsLane.current?.dataset.mode === 'markers') {
      entry?.querySelector('.comment-marker')?.focus({ preventScroll: true })
    } else if (commentTarget.focusTarget === 'thread' && commentsLane.current?.contains(document.activeElement)) {
      card?.focus({ preventScroll: true })
    }
    const target = card?.offsetHeight ? card : entry
    target?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [commentTarget])

  function resultAction(result, newTab = false) {
    if (!result) return
    setOverlay('')
    if (result.action) doRun(result.action)
    else open(result.page, { newTab: newTab || overlay === 'newTab', passage: result.passage }).catch(() => {})
  }
  function chooseResult(e) {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault(); choose(i => Math.max(0, Math.min(results.length - 1, i + (e.key === 'ArrowDown' ? 1 : -1))))
    } else if (e.key === 'Enter') {
      e.preventDefault()
      if (overlay === 'newTab' && isGoogleDocLink(query)) importGoogleDoc(query.trim()).catch(() => {})
      else if (overlay === 'newTab' && !query && !e.metaKey) { setOverlay(''); doRun('newPage') }
      else resultAction(results[chosen], e.metaKey)
    } else if (e.key === 'Backspace' && query.endsWith(']')) {
      e.preventDefault(); setQuery(splitSearch(query).query)
    }
  }
  function previewTab(event) {
    const drag = tabDrag.current
    if (!drag) return
    event.preventDefault()
    event.dataTransfer.dropEffect = 'move'
    const slot = event.target.closest('.tab-slot')
    if (!slot) return
    const { left, width } = slot.getBoundingClientRect()
    const next = reorderTabs(drag.order, drag.id, slot.dataset.page, event.clientX > left + width / 2)
    if (next === drag.order) return
    tabPositions.current ??= capturePositions(tabElements(), 'left')
    drag.order = next
    setTabPreview(next)
  }
  function endTabDrag(commit = false) {
    const drag = tabDrag.current
    if (!drag) return
    tabPositions.current ??= capturePositions(tabElements(), 'left')
    if (commit && state.current.tabs === drag.original) assignTabs(drag.order)
    tabDrag.current = null
    setTabPreview(null)
    setDraggedTab('')
  }
  function startPageDrag(event, item, fromTodo, row) {
    pageDrag.current = { id: item.id, fromTodo }
    event.dataTransfer.effectAllowed = 'move'
    event.dataTransfer.setData(pageDragType, item.id)
    const { left, top, width, height } = row.getBoundingClientRect()
    const preview = document.createElement('div')
    preview.className = 'page-drag-preview'
    preview.textContent = item.title
    preview.setAttribute('aria-hidden', 'true')
    Object.assign(preview.style, { left: left + 'px', top: top + 'px', width: width + 'px', height: height + 'px' })
    document.body.append(preview)
    event.dataTransfer.setDragImage(preview, Math.max(0, Math.min(event.clientX - left, width)), height / 2)
    requestAnimationFrame(() => preview.remove())
  }
  function endPageDrag() {
    pageDrag.current = null
    setPageDropTarget(null)
  }
  function dragOverPageSection(event, enabled) {
    if (!event.dataTransfer.types.includes(pageDragType) || !todoDropPage(visible, pageDrag.current, enabled)) return
    event.preventDefault()
    event.dataTransfer.dropEffect = 'move'
    setPageDropTarget(enabled)
  }
  function leavePageSection(event) {
    if (!event.currentTarget.contains(event.relatedTarget)) setPageDropTarget(null)
  }
  function dropOnPageSection(event, enabled) {
    const id = todoDropPage(visible, pageDrag.current, enabled)
    if (!id || event.dataTransfer.getData(pageDragType) !== id) return
    event.preventDefault()
    endPageDrag()
    setTodo(id, enabled).catch(() => {})
  }
  function applyAlignment(align, image) {
    const chain = editor.chain().focus(null, { scrollIntoView: false })
    if (image) chain.setImageAlign(align).run()
    else chain.setTextAlign(align).run()
    inspect()
  }

  function openContextMenu(event) {
    event.preventDefault()
    const target = event.target
    const tab = target.closest('[data-tab-id]')?.dataset.tabId
    const pageID = target.closest('[data-page-id]')?.dataset.pageId
    const pointID = target.closest('[data-point-id]')?.dataset.pointId
    const input = target.closest('textarea, input:not([type])')
    const row = (label, action) => ({ label, action })
    const clipboard = (element, hasSelection) => {
      const perform = action => () => {
        element.focus({ preventScroll: true })
        return send('editCommand', { text: action })
      }
      return [
        ...(hasSelection ? [row('Cut', perform('cut')), row('Copy', perform('copy'))] : []),
        row('Paste', perform('paste')),
      ]
    }
    let items = []
    if (tab) {
      items = [
        row('Close tab', () => closeTab(tab)),
        ...(tabs.length > 1 ? [row('Close other tabs', () => closeOtherTabs(tab))] : []),
      ]
    } else if (pageID) {
      items = [
        row('Open page', () => open(pageID)),
        ...(!tabs.includes(pageID) ? [row('Open in new tab', () => open(pageID, { newTab: true }))] : []),
        row('New sub-page', () => create(pageID)),
        row(google[pageID] ? 'Open in Google Docs' : 'Upload to Google Docs', () => uploadToGoogle(pageID)),
        row('Delete page', () => trashPage(pageID)),
      ]
    } else if (pointID) {
      const range = outlineSelection()
      const linked = outlinePassage(editor.state, pointID)
      items = [
        ...(range ? [row(linked ? 'Relink to selection' : 'Link to selection', () => linkPoint(pointID, range))] : []),
        ...(linked ? [row('Unlink passage', () => linkPoint(pointID, null))] : []),
        row('Delete point', () => removePoint(pointID)),
        ...(input ? [null, ...clipboard(input, input.selectionStart !== input.selectionEnd)] : []),
      ]
    } else if (input && !input.disabled && !input.readOnly) {
      items = clipboard(input, input.selectionStart !== input.selectionEnd)
    } else if (editor?.isEditable && editor.view.dom.contains(target) && target.closest('.local-image-frame')) {
      const image = target.closest('.local-image')
      const view = editor.view
      const pos = view.posAtDOM(image, 0)
      if (view.state.doc.nodeAt(pos)?.type.name === 'image') {
        editor.commands.setNodeSelection(pos)
        items = [
          ...clipboard(view.dom, true),
          null, ...alignments.map(align => row(alignmentLabels[align], () => applyAlignment(align, true))),
        ]
      }
    } else if (editor?.isEditable && editor.view.dom.contains(target) && !target.closest('[contenteditable=false]')) {
      const view = editor.view
      const { from, to } = view.state.selection
      const point = view.posAtCoords({ left: event.clientX, top: event.clientY })
      if (point && (point.pos < from || point.pos > to || view.state.selection instanceof NodeSelection)) {
        editor.commands.setTextSelection(point.pos)
      }
      const selected = view.state.selection instanceof TextSelection && !view.state.selection.empty
      items = clipboard(view.dom, selected)
      if (selected) {
        items.push(null, ...[
          ['Bold', 'bold'], ['Italic', 'italic'], ['Underline', 'underline'], ['Strikethrough', 'strike'],
          ['Inline code', 'code'], ['Hyperlink', 'link'], ['Comment', 'comment'],
        ].map(([label, action]) => row(label, () => doRun(action))))
      }
      if (selectedTextAlignments(view.state).size) {
        items.push(null, ...alignments.map(align => row(alignmentLabels[align], () => applyAlignment(align, false))))
      }
    }
    setSelection(null)
    setSlash(null)
    setMenu(items.length ? { x: event.clientX, y: event.clientY, items } : null)
  }
  function tree(items, parent = '', depth = 0) {
    return items.filter(item => parentOf(item.id) === parent || (!parent && !items.some(other => other.id === parentOf(item.id)))).map(item => {
      const children = items.some(other => parentOf(other.id) === item.id)
      return <React.Fragment key={item.id}>
        <div className={'tree-row' + (item.id === active ? ' current' : '')} data-page-id={item.id} style={{ '--tree-depth': depth }}>
          <button className="tree-page" data-tooltip={item.title} aria-current={item.id === active ? 'page' : undefined} draggable
            onDragStart={event => startPageDrag(event, item, false, event.currentTarget.parentElement)}
            onDragEnd={endPageDrag} onClick={() => open(item.id).catch(() => {})}><span>{item.title}</span></button>
          {children && <button className="tree-caret" aria-label={(collapsed.has(item.id) ? 'Expand ' : 'Collapse ') + item.title} aria-expanded={!collapsed.has(item.id)}
            onClick={() => setCollapsed(old => { const set = new Set(old); if (set.has(item.id)) set.delete(item.id); else set.add(item.id); return set })}><Icon name={collapsed.has(item.id) ? 'arrow' : 'down'} size={12} /></button>}
        </div>
        {children && !collapsed.has(item.id) && tree(items, item.id, depth + 1)}
      </React.Fragment>
    })
  }

  const openSidebar = !focus && (sidebar || peek)
  const breadcrumb = pageBreadcrumbs(active, title, pages)
  const commentAnchored = draftAnchor !== null
  const hint = splitSearch(query).hint
  const updateKey = update.state === 'available' ? update.build : update.state
  const delayed = dismissedUpdate === updateKey
  const hideAutomaticUpdate = !update.manual && (focus || typing && update.state === 'available')
  const shipped = new Map()
  for (const release of updateHistory) {
    for (const item of releaseNotes(release.notes).feedback) {
      if (!shipped.has(feedbackKey(item))) shipped.set(feedbackKey(item), release.version)
    }
  }
  const shippedNotes = feedback.filter(item => shipped.has(feedbackKey(item.text)))
  const openNotes = feedback.filter(item => !shipped.has(feedbackKey(item.text)))
  const sendUpdate = action => send(action).catch(() => {})
  const openFeedback = id => { setOverlay(''); open(id, { newTab: true }).catch(() => {}) }
  const installing = update.state === 'installing'

  return <div ref={appRoot} className={'app' + (focus ? ' focus' : sidebar ? ' sidebar-open' : '') + (outlineOpen ? ' outline-open' : '')} data-context-menu-open={menu ? '' : undefined}
    onBeforeInputCapture={() => {
      setTyping(true)
      clearTimeout(typingTimer.current)
      typingTimer.current = setTimeout(() => setTyping(false), 900)
    }} onContextMenuCapture={openContextMenu} style={{
      '--writing-width': [540, 700, 880][width] + 'px', '--writing-size': fontSize + 'px',
      '--outline-width': fittedOutlineWidth + 'px', '--outline-comment-space': outlineCommentSpace + 'px',
    }}>
    <div className="update-app-content" inert={installing}>
    {!focus && <div className="left-target" onMouseEnter={() => !sidebar && setPeek(true)} />}
    <header className="topbar" onDoubleClick={event => {
      if (!event.target.closest('button, .tab-slot, .sync')) send('titlebarDoubleClick').catch(() => {})
    }}>
      <div className="window-space" />
      {!focus && <>
        <Button icon="sidebar" label="Sidebar" onClick={() => doRun('sidebar')} />
        <div ref={tabStrip} className="tabs" aria-label="Tabs" onDragOver={previewTab} onDrop={event => {
          if (!tabDrag.current) return
          event.preventDefault()
          endTabDrag(true)
        }}>
          {(tabPreview ?? tabs).map(id => {
            const tabTitle = displayTitle(id)
            return <div key={id} data-page={id} data-tab-id={id} className="tab-slot">
              <div className={'tab' + (id === active ? ' active' : '') + (id === draggedTab ? ' dragging' : '')} draggable
                onDragStart={event => {
                  event.dataTransfer.effectAllowed = 'move'
                  event.dataTransfer.setData(tabDragType, id)
                  tabDrag.current = { id, original: tabs, order: tabs }
                  setDraggedTab(id)
                }} onDragEnd={() => endTabDrag()}>
                <button className="tab-name" data-tooltip={tabTitle} onClick={() => open(id, { newTab: true }).catch(() => {})}>{tabTitle}</button>
                <Button icon="close" label="Close" onClick={() => closeTab(id).catch(() => {})} />
              </div>
            </div>
          })}
        </div>
        <Button icon="plus" label="New tab" onClick={() => doRun('newTab')} />
        <div className="topbar-status">
          <Button icon="list" label="Outline" aria-pressed={outlineOpen} disabled={!active} onClick={() => doRun('outlineSidebar')} />
          {comments.length > 0 && <Button icon="comment" label="Comments" aria-pressed={commentPaneOpen} onClick={() => doRun('comments')} />}
          {update.state === 'available' && (delayed || typing) && <Button className="icon-button update-badge" label="Update ready"
            onClick={() => { setInstalledNotice(null); dismissUpdate(undefined); setTyping(false) }}><UpdateLogo size={15} /><span /></Button>}
          {google[active] ? <GoogleSync status={google[active]} onClick={() => {
            const status = google[active]
            if (status.state === 'paused' && status.message.startsWith('Changed')) { setConflictPage(active); setOverlay('googleConflict') }
            else if (['offline', 'signedOut'].includes(status.state)) send('googleFlush', { interactive: true }).then(setGoogle).catch(() => {})
            else send('openURL', { text: status.url }).catch(() => {})
          }} /> : <span className="sync" aria-label="Offline" data-tooltip="Offline"><Icon name="cloud" size={19} /><span>×</span></span>}
        </div>
      </>}
    </header>
    <div className="workspace">
      <div className={'sidebar-shell' + (peek && !sidebar && !focus ? ' peek' : '')}>
        <aside className="sidebar" inert={!openSidebar} onMouseLeave={() => setPeek(false)}>
          <section className={'todo-section' + (pageDropTarget === true ? ' drop-target' : '')} aria-label="TODO"
            onDragOver={event => dragOverPageSection(event, true)} onDragLeave={leavePageSection} onDrop={event => dropOnPageSection(event, true)}>
            <div className="side-heading"><span>TODO</span>{page && <Button icon={page.todo ? 'check' : 'plus'} label={page.todo ? 'Remove TODO' : 'Add TODO'} onClick={() => doRun('toggleTodo')} />}</div>
            {visible.filter(item => item.todo).map(item => <div key={item.id} data-page-id={item.id} className={'side-action' + (active === item.id ? ' current' : '')}>
              <button type="button" className="side-check" role="checkbox" aria-checked="true" aria-label={item.title + ' TODO'}
                onClick={() => setTodo(item.id, false).catch(() => {})}><Icon name="checkbox" size={19} /></button>
              <button type="button" className="side-page" draggable onDragStart={event => startPageDrag(event, item, true, event.currentTarget.parentElement)}
                onDragEnd={endPageDrag} onClick={async () => {
                  await togglePin(item.id).catch(() => {})
                }} data-tooltip={pin === item.id ? item.title + ' — In menu bar' : item.title}>
                <span className="side-title">{item.title}</span>{pin === item.id && <span className="pinned" role="img" aria-label="In menu bar" />}
              </button>
            </div>)}
            {!visible.some(item => item.todo) && <p className="side-empty">No TODO pages</p>}
          </section>
          <section className={'pages-section' + (pageDropTarget === false ? ' drop-target' : '')} aria-label="Pages"
            onDragOver={event => dragOverPageSection(event, false)} onDragLeave={leavePageSection} onDrop={event => dropOnPageSection(event, false)}>
            <div className="side-heading"><span>Pages</span><Button icon="plus" label="New page" onClick={() => doRun('newPage')} /></div>
            <div className="side-list">{tree(visible)}</div>
          </section>
        </aside>
      </div>
      <div className="page-workspace">
      <main ref={scroller} className="scroll" onScroll={() => {
        if (selection instanceof TextSelection) setSelection(null)
        if (slash) setSlash(null)
      }}>
        <div className="page-area" ref={pageArea} data-comments-open={hasCommentPane ? commentPaneOpen : undefined}>
          <article ref={article}>
            {!focus && breadcrumb.length > 0 && <nav className="breadcrumbs" aria-label="Breadcrumbs">
              {breadcrumb.map((item, i) => <span className="breadcrumb-item" key={item.id}>
                {i > 0 && <span aria-hidden="true">{' / '}</span>}
                {item.id === active
                  ? <span aria-current="page" data-tooltip={item.name}>{item.name}</span>
                  : <button data-tooltip={item.name} onClick={() => open(item.id).catch(() => {})}>{item.name}</button>}
              </span>)}
            </nav>}
            <div className="page-title-field">
              <span aria-hidden="true">{(title || 'Untitled') + '\u200b'}</span>
              <textarea ref={titleInput} className="page-title" rows={1} aria-label="Page title" placeholder="Untitled"
                value={title} disabled={!active} onChange={event => setTitle(singleLineNote(event.target.value))}
                onPaste={event => pasteSingleLineText(event, text => document.execCommand('insertText', false, text))}
                onBlur={() => { state.current.titleDraftUndone = false; rename().catch(() => {}) }}
                onKeyDown={event => noteKey(event, () => { event.currentTarget.blur(); editor?.commands.focus('start') }, { singleLine: true })}
              />
            </div>
            <EditorContent editor={editor} className="writing" ref={writing}
              onClickCapture={event => handleInlineMathLinkClick(event, followLink)} />
          </article>
          {hasCommentPane && <aside className="comments-slot" ref={commentsLane} inert={!commentPaneOpen} aria-label="Comments"
            onKeyDown={event => {
              const action = commentNavigationShortcut(event)
              if (action && !event.defaultPrevented) { event.preventDefault(); doRun(action) }
            }}>
            {comments.map(item => <CommentCard key={item.id} item={item} atCaret={item.id === caretComment}
              select={() => { if (item.id !== selectedComment) selectComment(item.id) }}
              update={change => updateComments(comments.map(entry => entry.id === item.id ? { ...entry, ...change } : entry))} />)}
            {composingComment && <div className="comment-entry" data-draft>
              <CommentMarker label="Open comment draft" controls="comment-draft" />
              <div className="comment-card comment-draft" id="comment-draft" onMouseDown={focusCommentControl}>
                <div className="comment-who"><span className="avatar">S</span><strong>You</strong><Button icon="close" label="Cancel comment" onClick={() => { setOverlay(''); editor.commands.focus() }} /></div>
                <CommentInput inputRef={draftInput} label="Comment" placeholder="Leave a comment…" value={note} change={setNote} post={saveComment} />
                {!commentAnchored && <div role="status">Select text that supports comments and choose Comment again to attach this draft.</div>}
                <div className="panel-foot"><button className="comment-post" disabled={!commentAnchored || !note.trim()} onClick={saveComment}>Post <kbd>↵</kbd></button></div>
              </div>
            </div>}
          </aside>}
        </div>
      </main>
      {!focus && <footer className="word-count">{wordCount} {wordCount === 1 ? 'word' : 'words'}{wordCount > 0 && ' · ' + Math.max(1, Math.ceil(wordCount / 220)) + ' min read'}</footer>}
      </div>
      <OutlineSidebar key={active} open={outlineOpen} points={outline} activePoint={activePoint}
        width={fittedOutlineWidth} maxWidth={outlineMax} resize={setOutlineWidth}
        add={(id, after) => updateOutline(insertOutlinePoint(state.current.outline, { id, text: '' }, after))}
        edit={(id, text) => updateOutline(editOutlinePoint(state.current.outline, id, text), { typing: true })}
        remove={removePoint} move={reorderPoint}
        jump={jumpToPoint} selectedPassage={selection && outlineSelection()} link={linkPoint}
        linkedPoints={linkedPoints ?? []} finishEditing={breakEditGroup} />
    </div>
    <div className="feedback-flag"><Button icon="flag" label="Feedback" onClick={() => doRun('feedback')} /></div>
    <input type="file" ref={imageInput} accept="image/*" hidden onChange={event => { addImage(event.target.files[0]); event.target.value = '' }} />
    {notice && <div className="notice" role="status">{notice}</div>}
    {hoveredLink && <LinkPreview key={hoveredLink.page ?? hoveredLink.href} link={hoveredLink}
      pageTitle={hoveredLink.page ? displayTitle(hoveredLink.page) : undefined} card={linkPreviewCard} writing={writing}
      importing={importing} onImport={href => importGoogleDoc(href, true).catch(() => {})} />}
    <div className="update-anchor">
      <UpdateToast status={installedNotice ?? update} version={version} hidden={!installedNotice && (delayed || hideAutomaticUpdate)}
        dismiss={() => installedNotice ? setInstalledNotice(null) : dismissUpdate(updateKey)} send={sendUpdate} />
    </div>
    {!installedNotice && !delayed && update.state === 'setup' && (update.manual || !focus) &&
      <ConnectUpdates status={update} dismiss={() => dismissUpdate(updateKey)} send={sendUpdate} />}
    <div className="corner-panels">
      <div className="feedback-slot" data-open={overlay === 'feedback'} inert={overlay !== 'feedback'}>
        <div className="feedback-clip">
          <div className="feedback-pop panel" role="dialog" aria-label="Feedback">
            <div className="panel-title"><Icon name="flag" /> Feedback <Button icon="close" label="Close" onClick={() => setOverlay('')} /></div>
            <div className="feedback-split" aria-label="Feedback status">
              <button aria-pressed={feedbackView === 'open'} onClick={() => setFeedbackView('open')}>Open {openNotes.length}</button>
              <button aria-pressed={feedbackView === 'shipped'} onClick={() => setFeedbackView('shipped')}>Shipped {shippedNotes.length}</button>
            </div>
            <div className="feedback-notes">{(feedbackView === 'open' ? openNotes : shippedNotes).map(item => <button key={item.id} onClick={() => openFeedback(item.id)}>
              <span>{item.text}</span><small>{new Date(item.date).toLocaleDateString()}{feedbackView === 'shipped' && <Shipped version={shipped.get(feedbackKey(item.text))} />}</small>
            </button>)}</div>
            {feedbackView === 'open' && <>
              <CommentInput inputRef={feedbackInput} singleLine={false} label="Feedback note" placeholder="What would make Ernest better?"
                value={note} change={setNote} post={() => saveFeedback().catch(() => {})} />
              <div className="panel-foot"><span>Saved on this Mac</span><button className="filled" disabled={!note.trim()} onClick={() => saveFeedback().catch(() => {})}>Save <kbd>↵</kbd></button></div>
            </>}
          </div>
        </div>
      </div>
    </div>
    {error && <div className="error" role="alert">{error}<Button icon="close" label="Dismiss" onClick={() => setError('')} /></div>}

    <div ref={tooltip} className="hover-tooltip" aria-hidden="true" hidden />
    {menu && <ContextMenu menu={menu} dismiss={() => setMenu(null)} />}
    {toolbarSelection && <div className="selection-toolbar" ref={selectionToolbar} onMouseDown={e => e.preventDefault()}>
      {selectionCounts && <div className="selection-count">
        {selectionCounts.words} {selectionCounts.words === 1 ? 'word' : 'words'} · {selectionCounts.characters} {selectionCounts.characters === 1 ? 'character' : 'characters'}
      </div>}
      <div className="selection-actions">
        {!imageToolbar && <Dropdown label="Block style" options={blockStyles} value={selectedBlockStyle(editor.state)}
          placeholder="Block style" align="start"
          change={value => convertBlockStyle(editor, value, { scroller: typewriter ? null : scroller.current })} />}
        {!mathToolbar && !imageToolbar && <>
          <Button label="Bold" onClick={() => doRun('bold')}><b>B</b></Button>
          <Button label="Italic" onClick={() => doRun('italic')}><i>I</i></Button>
          <Button label="Underline" onClick={() => doRun('underline')}><u>U</u></Button>
          <Button label="Highlight colors" onClick={() => setOverlay('highlightColors')}>◒</Button>
          <Button icon="link" label="Hyperlink" onClick={() => doRun('link')} />
          <Button icon="comment" label="Comment" onClick={() => doRun('comment')} />
        </>}
        {(imageToolbar || (!mathToolbar && textAlignment)) && <div className="alignment-actions" role="group" aria-label="Alignment">
          {alignments.map(align => <Button key={align} label={alignmentLabels[align]}
            aria-pressed={(imageToolbar ? toolbarSelection.node.attrs.align : textAlignment) === align}
            onClick={() => applyAlignment(align, imageToolbar)}><AlignmentIcon align={align} /></Button>)}
          {imageToolbar && toolbarSelection.node.attrs.width !== null && <Button label="Reset size"
            onClick={() => editor.chain().focus(null, { scrollIntoView: false }).setImageWidth(null).run()}>↶</Button>}
        </div>}
      </div>
    </div>}
    {slash && !overlay && <div ref={slashMenu} className="slash-menu" role="listbox" aria-label="Slash commands">
      <div className="result-label">{slash.query ? 'Best matches' : 'Blocks'}</div>
      {slashItems.map((item, i) => <button key={item[3]} role="option" aria-selected={i === slashChosen}
        className={'slash-row' + (i === slashChosen ? ' selected' : '')} onMouseDown={e => e.preventDefault()} onClick={() => useSlash(item)}>
        <span className="block-icon">{item[2].startsWith('H') ? item[2] : <Icon name={item[2]} />}</span>
        <span className="result-text">{item[0]}<small>{item[1]}</small></span>
        {item[4] && <kbd>{item[4]}</kbd>}
      </button>)}
    </div>}

    {['search', 'newTab'].includes(overlay) && <div className="veil" onMouseDown={e => { if (e.target === e.currentTarget) setOverlay('') }}>
      <section className="palette" role="dialog" aria-label={overlay === 'search' ? 'Search' : 'New tab'}>
        <div className="palette-input"><Icon name="search" size={20} /><input autoFocus aria-label="Search" value={query} autoCorrect="off" autoCapitalize="off" spellCheck={false}
          placeholder={overlay === 'newTab' ? 'Open a page or create a new one…' : 'Find anything…'} onKeyDown={chooseResult} onChange={e => setQuery(e.target.value)} /><kbd>Esc</kbd></div>
        {hint && <div className="hint-row"><button onClick={() => setQuery(splitSearch(query).query)}>{hint} → {hintLabel || 'Prioritize'} <span>×</span></button></div>}
        <div className="palette-results">
          {overlay === 'newTab' && isGoogleDocLink(query) ? <button className="palette-row selected google-import" disabled={!!importing} onClick={() => importGoogleDoc(query.trim()).catch(() => {})}>
            <span className="icon" aria-hidden="true"><GoogleDocsLogo /></span>
            <span className="result-text">{importing ? 'Importing from Google Docs…' : 'Import from Google Docs'}<small>Tabs and linked docs become subpages</small></span>{!importing && <kbd>↵</kbd>}</button>
          : overlay === 'newTab' && <button className="palette-row" onClick={() => { setOverlay(''); doRun('newPage') }}><Icon name="plus" /><span className="result-text">New page</span><kbd>↵</kbd></button>}
          {!(overlay === 'newTab' && isGoogleDocLink(query)) && <>
          {!results.length && <div className="result-label">No results. Try fewer or different words.</div>}
          {results.map((result, i) => <React.Fragment key={i}>
            {(i === 0 || results[i - 1].kind !== result.kind) && <div className="result-label">{!query && result.kind === 'page' ? 'Recent pages' : groups[result.kind] ?? 'Passages'}</div>}
            <button className={'palette-row' + (chosen === i ? ' selected' : '')} onMouseEnter={() => choose(i)} onClick={event => resultAction(result, event.metaKey)}>
              {result.icon === 'googleDocs' ? <span className="icon" aria-hidden="true"><GoogleDocsLogo /></span>
                : <Icon name={result.icon ?? (result.kind === 'comment' ? 'comment' : result.kind === 'canvas' ? 'canvas' : 'page')} />}
              <span className="result-text">{result.title}{result.passage && <small><Matched text={result.passage} query={splitSearch(query).query} /></small>}</span>
              {result.keys && <kbd>{result.keys}</kbd>}
              {chosen === i && !result.keys && <kbd>↵</kbd>}
            </button>
          </React.Fragment>)}
          </>}
        </div>
        <div className="palette-footer"><span><kbd>↑</kbd> <kbd>↓</kbd> Move</span><span><kbd>↵</kbd> Open</span><span><kbd>⌘ ↵</kbd> New tab</span><span className="hint-tip">Use [brackets] to put results first</span></div>
      </section>
    </div>}

    {findOpen && <div className="find-pop panel" role="dialog" aria-label="Find in page">
      <input autoFocus aria-label="Find text" placeholder="Find in page…" value={query} autoCorrect="off" autoCapitalize="off" spellCheck={false}
        onChange={e => setQuery(e.target.value)} onKeyDown={e => { if (e.key === 'Enter' && !e.nativeEvent.isComposing) findAt(e.shiftKey ? -1 : 1) }} />
      {query && <span className="find-count" role="status">{(pageFind?.index ?? -1) + 1} of {findTotal}</span>}
      <Button label="Previous" onClick={() => findAt(-1)} disabled={!findTotal}>↑</Button><Button label="Next" onClick={() => findAt()} disabled={!findTotal}>↓</Button>
      {overlay === 'replace' && <><input aria-label="Replacement" placeholder="Replace with…" value={replacement} onChange={e => setReplacement(e.target.value)} />
        <button onClick={() => { const { ranges, index } = pageFindKey.getState(editor.state); if (ranges[index]) { editor.commands.insertContentAt(ranges[index], replacement || ''); findAt() } }}>Replace</button></>}
      <Button icon="close" label="Close find" onClick={closeFind} />
    </div>}
    {overlay && !['search', 'newTab', 'feedback', 'find', 'replace', 'comment'].includes(overlay) && <div className="veil" onMouseDown={e => { if (e.target === e.currentTarget) setOverlay('') }}>
      <section className="panel modal" role="dialog" aria-label={overlay}>
        <div className="panel-title">{({ link: 'Add hyperlink', export: 'Export page', textColor: 'Text color', highlightColors: 'Highlight', settings: 'Settings', shortcuts: 'Keyboard shortcuts', history: 'Page history', googleConflict: 'Google Doc changed' })[overlay]}
          <Button icon="close" label="Close" onClick={() => setOverlay('')} /></div>
        {overlay === 'link' && <><input autoFocus aria-label="Hyperlink address" placeholder="Paste a URL…" value={note} onChange={e => setNote(e.target.value)} onKeyDown={e => noteKey(e, commitLink)} /><div className="panel-foot"><button className="filled" onClick={commitLink}>Apply</button></div></>}
        {overlay === 'googleConflict' && <><p className="conflict-text">“{displayTitle(conflictPage)}” was edited in Google Docs since Ernest last synced it. Sync is paused so neither version is lost.</p>
          <div className="panel-foot"><button onClick={() => resolveConflict('google').catch(() => {})}>Keep Google’s version</button>
            <button className="filled" onClick={() => resolveConflict('ernest').catch(() => {})}>Overwrite with Ernest’s</button></div></>}
        {overlay === 'export' && <div className="modal-options">{[['md', 'Markdown'], ['pdf', 'PDF'], ['txt', 'Plain text']].map(([format, label]) => <button key={format} onClick={() => exportAs(format).catch(() => {})}>{label}</button>)}</div>}
        {overlay === 'settings' && <div className="modal-options"><div className="setting-row">Appearance <Dropdown label="Appearance" options={appearances} value={theme} change={setTheme} /></div>
          <div className="setting-row">Page width <Dropdown label="Page width" options={pageWidths} value={width} change={setWidth} /></div>
          <button onClick={() => doRun('reveal')}>Open local library in Finder</button>
          <button onClick={() => { setOverlay(''); send('checkForUpdates').catch(() => {}) }}>Check for Updates…</button>
          <span>Ernest {version} · Local only</span></div>}
        {overlay === 'shortcuts' && <div className="shortcut-list">{[...commands, ...blocks].filter(item => item[4]).map(item => <div key={item[3]}>{item[0]}<kbd>{item[4]}</kbd></div>)}
          {[['Sidebar', '⌘ \\'], ['New tab', '⌘ T'], ['Tabs', '⌘ 1…9'], ['Cycle tabs', '⌘ ⌥ ← / →'], ['Find in page', '⌘ F'], ['Undo / Redo', '⌘ Z / ⌘ ⇧ Z'], ['Feedback', '⌃ ⌘ N'], ['Canvas auto layout', '⌘ ⌥ L']].map(([label, key]) => <div key={label}>{label}<kbd>{key}</kbd></div>)}</div>}
        {['textColor', 'highlightColors'].includes(overlay) && <div className="colors">{colors.map((label, i) => <button className={'tint-' + i} aria-label={label} data-tooltip={label} key={label}
          onClick={() => {
            const chain = editor.chain().focus()
            if (overlay === 'textColor') chain.setColor('var(--ink-' + i + ')').run()
            else chain.toggleHighlight({ color: 'var(--tint-' + i + ')' }).run()
            setOverlay('')
          }}>{label}</button>)}</div>}
        {overlay === 'history' && <div className="modal-options">{canUseHistory() ? <button onClick={() => { history(); setOverlay('') }}>Undo last change</button> : <span>No earlier changes.</span>}</div>}
      </section>
    </div>}
    </div>
    {installing && <Updating version={update.version} />}
  </div>
}

function Matched({ text, query }) {
  const at = query ? text.toLowerCase().indexOf(query.toLowerCase()) : -1
  return at < 0 ? text : <>{text.slice(0, at)}<mark>{text.slice(at, at + query.length)}</mark>{text.slice(at + query.length)}</>
}
function ContextMenu({ menu, dismiss }) {
  const ref = useRef(null)
  useLayoutEffect(() => {
    const element = ref.current
    const { offsetWidth, offsetHeight } = element
    const { left, top, origin } = menuPosition(menu, offsetWidth, offsetHeight, innerWidth, innerHeight)
    Object.assign(element.style, { left: left + 'px', top: top + 'px', transformOrigin: origin })
  }, [menu])
  useEffect(() => {
    const closeOutside = event => { if (!ref.current.contains(event.target)) dismiss() }
    const keys = event => {
      if (!['ArrowDown', 'ArrowUp', 'Enter', 'Escape', 'Tab'].includes(event.key)) return
      if (event.key === 'Tab') { dismiss(); return }
      event.preventDefault()
      event.stopPropagation()
      const buttons = [...ref.current.querySelectorAll('button')]
      const current = buttons.indexOf(document.activeElement)
      if (event.key === 'Escape') dismiss()
      else if (event.key === 'Enter') buttons[Math.max(0, current)].click()
      else {
        const next = current < 0 ? event.key === 'ArrowUp' ? buttons.length - 1 : 0 :
          (current + buttons.length + (event.key === 'ArrowUp' ? -1 : 1)) % buttons.length
        buttons[next].focus()
      }
    }
    window.addEventListener('pointerdown', closeOutside, true)
    window.addEventListener('keydown', keys, true)
    window.addEventListener('scroll', closeOutside, true)
    window.addEventListener('resize', dismiss)
    window.addEventListener('blur', dismiss)
    return () => {
      window.removeEventListener('pointerdown', closeOutside, true)
      window.removeEventListener('keydown', keys, true)
      window.removeEventListener('scroll', closeOutside, true)
      window.removeEventListener('resize', dismiss)
      window.removeEventListener('blur', dismiss)
    }
  }, [dismiss])
  return <div ref={ref} className="menu-surface context-menu" role="menu" aria-label="Actions" onMouseDown={event => event.preventDefault()}>
    {menu.items.map((item, i) => item ?
      <button key={item.label} className="menu-row" role="menuitem" tabIndex={-1} onClick={() => {
        dismiss()
        Promise.resolve(item.action()).catch(() => {})
      }}>{item.label}</button> : <div key={i} role="separator" />)}
  </div>
}
function CommentInput({ label, placeholder, value, change, post, inputRef, singleLine = true }) {
  const localInput = useRef(null)
  const input = inputRef ?? localInput
  const pasteCaret = useRef(null)
  useLayoutEffect(() => {
    if (pasteCaret.current === null) return
    input.current.setSelectionRange(pasteCaret.current, pasteCaret.current)
    pasteCaret.current = null
  }, [input, value])
  return <div className="comment-input">
    <div aria-hidden="true">{value + ' '}</div>
    <textarea ref={input} aria-label={label} placeholder={placeholder} rows={1}
      value={value} onChange={event => change(singleLine ? singleLineNote(event.target.value) : event.target.value)}
      onPaste={singleLine ? event => pasteSingleLineNote(event, value, (next, caret) => {
        if (next === value) input.current.setSelectionRange(caret, caret)
        else {
          pasteCaret.current = caret
          change(next)
        }
      }) : undefined}
      onKeyDown={event => noteKey(event, post, { singleLine })} />
  </div>
}
function CommentMarker({ label, controls }) {
  return <button type="button" className="comment-marker" aria-label={label} aria-controls={controls}
    onClick={event => event.currentTarget.focus({ preventScroll: true })}>
    <Icon name="comment" size={14} />
  </button>
}
function focusCommentControl(event) {
  const control = event.target.closest('button, summary')
  if (control) {
    event.preventDefault()
    control.focus({ preventScroll: true })
  }
}
function CommentCard({ item, atCaret, update, select }) {
  const [reply, setReply] = useState('')
  function post() {
    if (!reply.trim()) return
    update({ replies: [...item.replies, reply.trim()] })
    setReply('')
  }
  const body = <>
    <div className="comment-text">{item.text}</div>
    {item.replies.map((text, i) => <div className="comment-reply" key={i}>{text}</div>)}
  </>
  const id = 'comment-' + item.id
  return <div className="comment-entry" data-thread={item.id} data-at-caret={atCaret || undefined} onFocus={select}>
    <CommentMarker label={'Open comment: ' + item.text} controls={id} />
    <div className="comment-card" id={id} tabIndex={-1} onMouseDown={focusCommentControl}
      onClick={event => {
        if (!event.target.closest('button, textarea, summary')) event.currentTarget.focus({ preventScroll: true })
      }}>
      {item.resolved ? <details>
        <summary><Icon name="check" size={14} /><span>{item.text}</span><small>Resolved</small><Icon name="arrow" size={12} /></summary>
        {body}
        <div className="panel-foot"><button className="comment-post" onClick={() => update({ resolved: false })}>Reopen</button></div>
      </details> : <>
        <div className="comment-who"><span className="avatar">S</span><strong>You</strong><small>{new Date(item.created).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })}</small><Button icon="check" label="Resolve" onClick={() => update({ resolved: true })} /></div>
        {body}
        <form onSubmit={e => { e.preventDefault(); post() }}>
          <CommentInput label="Reply" placeholder="Reply…" value={reply} change={setReply} post={post} />
          <button aria-label="Post reply">↵</button>
        </form>
      </>}
    </div>
  </div>
}

createRoot(document.getElementById('root')).render(<App />)
