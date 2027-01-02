export function noteKey(event, commit, { singleLine = false } = {}) {
  if (event.key === 'Enter' && (singleLine || event.metaKey || !event.shiftKey) &&
      !event.isComposing && !event.nativeEvent?.isComposing &&
      event.keyCode !== 229 && event.nativeEvent?.keyCode !== 229) {
    event.preventDefault()
    commit()
  }
}

export function singleLineNote(text) {
  return text.replace(/\r\n|[\r\n\u2028\u2029]/g, ' ')
}

export function pasteSingleLineText(event, insertText) {
  const pasted = event.clipboardData.getData('text/plain')
  const text = singleLineNote(pasted)
  if (text !== pasted && insertText(text)) event.preventDefault()
}

export function pasteSingleLineNote(event, value, replace) {
  const pasted = event.clipboardData.getData('text/plain')
  const text = singleLineNote(pasted)
  if (text === pasted) return
  event.preventDefault()
  const { selectionStart, selectionEnd } = event.currentTarget
  replace(value.slice(0, selectionStart) + text + value.slice(selectionEnd), selectionStart + text.length)
}
