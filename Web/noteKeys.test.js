import test from 'node:test'
import assert from 'node:assert/strict'
import { noteKey, pasteSingleLineNote, pasteSingleLineText, singleLineNote } from './noteKeys.js'

function press(overrides = {}, options) {
  let commits = 0
  const event = {
    key: 'Enter',
    preventDefault() { this.defaultPrevented = true },
    ...overrides,
  }
  noteKey(event, () => commits++, options)
  return [!!event.defaultPrevented, commits]
}

test('Enter submits notes and Shift+Enter inserts a newline', () => {
  assert.deepEqual(press(), [true, 1])
  assert.deepEqual(press({ shiftKey: true }), [false, 0])
  assert.deepEqual(press({ metaKey: true, shiftKey: true }), [true, 1])
})

test('Enter leaves IME confirmation alone, including WebKit key code 229', () => {
  for (const overrides of [
    { isComposing: true },
    { nativeEvent: { isComposing: true } },
    { keyCode: 229, nativeEvent: { isComposing: false } },
    { nativeEvent: { isComposing: false, keyCode: 229 } },
  ]) assert.deepEqual(press(overrides), [false, 0])
})

test('Enter and Shift+Enter both submit single-line notes without interrupting IME', () => {
  const options = { singleLine: true }
  assert.deepEqual(press({}, options), [true, 1])
  assert.deepEqual(press({ shiftKey: true }, options), [true, 1])
  assert.deepEqual(press({ shiftKey: true, nativeEvent: { isComposing: false, keyCode: 229 } }, options), [false, 0])
})

test('single-line notes replace pasted line breaks with spaces', () => {
  assert.equal(singleLineNote('first\r\nsecond\nthird\rfourth\u2028fifth\u2029last'), 'first second third fourth fifth last')
})

test('single-line title paste inserts normalized text without overriding ordinary or failed paste', () => {
  for (const [pasted, inserted, succeeds, prevented] of [
    ['short title', [], true, false],
    ['', [], true, false],
    ['first\r\nsecond\nthird', ['first second third'], true, true],
    ['first\nsecond', ['first second'], false, false],
  ]) {
    const inserts = []
    const event = {
      clipboardData: { getData: type => type === 'text/plain' ? pasted : '' },
      preventDefault() { this.defaultPrevented = true },
    }
    pasteSingleLineText(event, text => { inserts.push(text); return succeeds })
    assert.deepEqual(inserts, inserted)
    assert.equal(!!event.defaultPrevented, prevented)
  }
})

test('multiline comment paste replaces the selection and places the caret after the insertion', () => {
  const input = Object.freeze({ value: 'Before old after', selectionStart: 7, selectionEnd: 10 })
  let replacement
  const event = {
    clipboardData: { getData: () => 'new\nwords' },
    currentTarget: input,
    preventDefault() { this.defaultPrevented = true },
  }
  pasteSingleLineNote(event, input.value, (...args) => { replacement = args })
  assert.equal(event.defaultPrevented, true)
  assert.deepEqual(replacement, ['Before new words after', 16])
})

test('multiline paste leaves the textarea value for React to update so edits back to the original are detected', () => {
  const original = 'Before after'
  const input = {
    value: original, selectionStart: 7, selectionEnd: 7,
    setRangeText() { assert.fail('paste must not mutate the controlled value') },
  }
  let trackedValue = original
  let draft = original
  pasteSingleLineNote({
    clipboardData: { getData: () => 'new\nwords ' },
    currentTarget: input,
    preventDefault() {},
  }, draft, next => { draft = next })
  // React updates its tracker when it writes a controlled value to the DOM.
  if (draft !== input.value) input.value = trackedValue = draft
  assert.equal(trackedValue, 'Before new words after')
  input.value = original
  if (input.value !== trackedValue) draft = input.value
  assert.equal(draft, original)
})
