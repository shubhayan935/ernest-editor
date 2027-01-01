import React, { useLayoutEffect, useRef, useState } from 'react'
import { animatePositions, capturePositions } from './motion'
import { clampOutlineWidth, outlineMinWidth } from './outline'
import { Icon } from './icons'

const dragType = 'text/x-ernest-outline'

export function OutlineSidebar({ open, points, activePoint, width, maxWidth, resize, add, edit, remove, move,
  jump, selectedPassage, link, linkedPoints, finishEditing }) {
  const list = useRef(null)
  const addButton = useRef(null)
  const inputs = useRef(new Map())
  const positions = useRef(null)
  const pendingFocus = useRef(null)
  const resizing = useRef(null)
  const dragged = useRef(null)
  const [drop, setDrop] = useState(null)

  function entries() {
    return Array.from(list.current.children, element => [element.dataset.pointId, element])
  }

  useLayoutEffect(() => {
    const id = pendingFocus.current
    if (id !== null) {
      pendingFocus.current = null
      const input = inputs.current.get(id)
      if (input) {
        input.focus()
        input.setSelectionRange(input.value.length, input.value.length)
      } else addButton.current?.focus()
    }
    if (positions.current) {
      animatePositions(positions.current, entries(), 'top')
      positions.current = null
    }
  }, [points])

  function addPoint(after) {
    const id = crypto.randomUUID()
    pendingFocus.current = id
    add(id, after)
  }

  function pointKey(event, point, index) {
    if (event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229 || event.metaKey || event.altKey || event.ctrlKey) return
    if (event.key === 'Enter') {
      event.preventDefault()
      addPoint(point.id)
    } else if (event.key === 'Backspace' && !point.text) {
      event.preventDefault()
      pendingFocus.current = (points[index - 1] ?? points[index + 1])?.id ?? ''
      remove(point.id)
    }
  }

  function startResize(event) {
    if (!event.isPrimary || event.button !== 0) return
    event.preventDefault()
    const handle = event.currentTarget
    handle.setPointerCapture(event.pointerId)
    resizing.current = { x: event.clientX, width }
    handle.closest('.app').setAttribute('data-outline-resizing', '')
  }

  function stopResize(event) {
    resizing.current = null
    event.currentTarget.closest('.app').removeAttribute('data-outline-resizing')
  }

  function endDrag() {
    dragged.current = null
    setDrop(null)
  }

  function dropTarget(event) {
    const rows = entries()
    for (const [id, row] of rows) {
      const { top, height } = row.getBoundingClientRect()
      if (event.clientY <= top + height / 2) return { id, after: false }
    }
    return { id: rows.at(-1)?.[0], after: true }
  }

  return <div className="outline-shell">
    <aside className="outline-sidebar" aria-label="Outline" tabIndex={-1} inert={!open}>
      <div className="outline-resize" role="separator" tabIndex={0} aria-label="Resize outline" aria-orientation="vertical"
        aria-valuemin={outlineMinWidth} aria-valuemax={maxWidth} aria-valuenow={width}
        onPointerDown={startResize} onLostPointerCapture={stopResize}
        onPointerMove={event => {
          const start = resizing.current
          if (start && event.currentTarget.hasPointerCapture(event.pointerId)) resize(clampOutlineWidth(start.width + start.x - event.clientX, maxWidth))
        }}
        onKeyDown={event => {
          if (!['ArrowLeft', 'ArrowRight'].includes(event.key)) return
          event.preventDefault()
          resize(clampOutlineWidth(width + (event.key === 'ArrowLeft' ? 16 : -16), maxWidth))
        }} />
      <h2>Outline</h2>
      <div className="outline-scroll"
        onDragOver={event => {
          if (!dragged.current || !event.dataTransfer.types.includes(dragType)) return
          event.preventDefault()
          event.dataTransfer.dropEffect = 'move'
          const target = dropTarget(event)
          setDrop(current => current?.id === target.id && current?.after === target.after ? current : target)
        }}
        onDragLeave={event => { if (!event.currentTarget.contains(event.relatedTarget)) setDrop(null) }}
        onDrop={event => {
          if (!dragged.current || event.dataTransfer.getData(dragType) !== dragged.current) return
          event.preventDefault()
          const { id, after } = dropTarget(event)
          if (id && id !== dragged.current) {
            positions.current = capturePositions(entries(), 'top')
            if (!move(dragged.current, id, after)) positions.current = null
          }
          endDrag()
        }}>
        <ul ref={list} className="outline-points">
          {points.map((point, index) => {
            const linked = linkedPoints[index]
            return <li className="outline-point" key={point.id} data-point-id={point.id}
              data-active={linked && activePoint === point.id || undefined}
              data-drop={drop?.id === point.id && point.id !== dragged.current ? (drop.after ? 'after' : 'before') : undefined}>
              <div className="outline-grip" aria-hidden="true" draggable
                onDragStart={event => {
                  dragged.current = point.id
                  event.dataTransfer.effectAllowed = 'move'
                  event.dataTransfer.setData(dragType, point.id)
                  event.dataTransfer.setDragImage(event.currentTarget.parentElement, event.nativeEvent.offsetX, event.nativeEvent.offsetY)
                }} onDragEnd={endDrag} />
              <div className="outline-field">
                <span aria-hidden="true">{point.text + '\u200b'}</span>
                <textarea className="outline-input" rows={1} aria-label={`Outline point ${index + 1}`} placeholder="Write a point…"
                  ref={input => { if (input) inputs.current.set(point.id, input); else inputs.current.delete(point.id) }}
                  value={point.text} onChange={event => edit(point.id, event.target.value.replace(/[\r\n]+/g, ' '))}
                  onKeyDown={event => pointKey(event, point, index)} onFocus={finishEditing} onBlur={finishEditing}
                  onClick={() => jump(point.id)} />
              </div>
              {selectedPassage && <button className="outline-link" type="button" onMouseDown={event => event.preventDefault()}
                aria-label={linked ? 'Relink to selection' : 'Link to selection'}
                data-tooltip={linked ? 'Relink to selection' : 'Link to selection'} onClick={() => link(point.id, selectedPassage)}><Icon name="link" size={14} /></button>}
            </li>
          })}
        </ul>
        <button type="button" ref={addButton} className="outline-add" data-empty={!points.length} onClick={() => addPoint(null)}>
          {points.length ? 'Add another' : 'Add a point…'}
        </button>
      </div>
    </aside>
  </div>
}
