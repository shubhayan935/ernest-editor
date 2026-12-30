export function createTabScroll() {
  let positions = new Map()
  return {
    show(scroller, from, to, load, focus) {
      const previous = Math.max(0, scroller?.scrollTop ?? 0)
      load()
      focus?.()
      if (!scroller) return
      if (from) positions.set(from, previous)
      scroller.scrollTop = positions.get(to) ?? 0
    },
    retain(tabs, replace) {
      if (replace) positions = new Map(Array.from(positions, ([id, top]) => [replace(id), top]))
      for (const id of positions.keys()) {
        if (!tabs.includes(id)) positions.delete(id)
      }
    },
  }
}
