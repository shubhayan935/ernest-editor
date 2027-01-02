import test from 'node:test'
import assert from 'node:assert/strict'
import { handleHistoryKey } from './historyKeys.js'

function press(key, overrides = {}) {
  const actions = []
  const event = {
    key, metaKey: true,
    target: { closest: selector => selector === '.tiptap' },
    preventDefault() { this.defaultPrevented = true },
    ...overrides,
  }
  handleHistoryKey(event, action => actions.push(action))
  return [!!event.defaultPrevented, actions]
}

test('editing shortcuts consume Cmd+Z and Cmd+Shift+Z and dispatch history once', () => {
  assert.deepEqual(press('z'), [true, ['undo']])
  assert.deepEqual(press('Z', { shiftKey: true }), [true, ['redo']])
})

test('history shortcuts leave text controls, composition, and other chords alone', () => {
  for (const overrides of [
    { target: { closest: () => true } },
    { isComposing: true }, { metaKey: false }, { ctrlKey: true }, { altKey: true },
  ]) assert.deepEqual(press('z', overrides), [false, []])
  assert.deepEqual(press('x'), [false, []])
})

test('undo and redo dispatch from the title, sidebar, and bare document', () => {
  for (const target of [
    { closest: selector => selector === '.page-title' },
    { closest: () => false },
    {},
  ]) {
    assert.deepEqual(press('z', { target }), [true, ['undo']])
    assert.deepEqual(press('Z', { target, shiftKey: true }), [true, ['redo']])
  }
})

test('history shortcuts ignore native IME composition and IME key codes', () => {
  for (const overrides of [
    { nativeEvent: { isComposing: true } },
    { keyCode: 229 },
    { nativeEvent: { keyCode: 229 } },
  ]) {
    assert.deepEqual(press('z', overrides), [false, []])
    assert.deepEqual(press('Z', { ...overrides, shiftKey: true }), [false, []])
  }
})

test('outline text fields use page history instead of native textarea history', () => {
  const textarea = {
    closest(selector) {
      return selector.includes('textarea') && !selector.includes('textarea:not(.outline-input)')
    },
  }
  assert.deepEqual(press('z', { target: textarea }), [true, ['undo']])
  assert.deepEqual(press('Z', { target: textarea, shiftKey: true }), [true, ['redo']])
})

test('the page title textarea uses page history while ordinary textareas keep native history', () => {
  function textarea(className) {
    return {
      closest(selector) {
        return selector.split(', ').some(part => part.startsWith('textarea') && !part.includes(`:not(.${className})`))
      },
    }
  }
  assert.deepEqual(press('z', { target: textarea('page-title') }), [true, ['undo']])
  assert.deepEqual(press('Z', { target: textarea('page-title'), shiftKey: true }), [true, ['redo']])
  assert.deepEqual(press('z', { target: textarea('other') }), [false, []])
})
