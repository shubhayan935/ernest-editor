export function handleHistoryKey(event, run) {
  if (event.defaultPrevented || event.isComposing || event.nativeEvent?.isComposing ||
      event.keyCode === 229 || event.nativeEvent?.keyCode === 229 ||
      !event.metaKey || event.ctrlKey || event.altKey ||
      event.key.toLowerCase() !== 'z' || event.target.closest?.('input:not(.page-title), textarea:not(.outline-input), select')) return
  event.preventDefault()
  run(event.shiftKey ? 'redo' : 'undo')
}
