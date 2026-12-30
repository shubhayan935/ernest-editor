import test from 'node:test'
import assert from 'node:assert/strict'
import { createTabScroll } from './tabScroll.js'

test('switching tabs restores each viewport after loading the destination', () => {
  const scroll = createTabScroll()
  const scroller = { scrollTop: 640 }
  const load = () => { scroller.scrollTop = 0 }

  scroll.show(scroller, 'one', 'two', load)
  assert.equal(scroller.scrollTop, 0)
  scroller.scrollTop = 185

  scroll.show(scroller, 'two', 'one', load)
  assert.equal(scroller.scrollTop, 640)
  scroll.show(scroller, 'one', 'two', load)
  assert.equal(scroller.scrollTop, 185)
  scroll.show(scroller, 'two', 'two', load)
  assert.equal(scroller.scrollTop, 185)
})

test('closed tabs reopen at the top and renamed tabs keep their position', () => {
  const scroll = createTabScroll()
  const scroller = { scrollTop: 640 }
  const load = () => {}

  scroll.show(scroller, 'old', 'two', load)
  scroll.retain(['renamed', 'two'], id => id === 'old' ? 'renamed' : id)
  scroll.show(scroller, 'two', 'renamed', load)
  assert.equal(scroller.scrollTop, 640)

  scroll.show(scroller, 'renamed', 'two', load)
  scroll.retain(['two'])
  scroll.show(scroller, 'two', 'renamed', load)
  assert.equal(scroller.scrollTop, 0)
})

test('clicking back to a tab restores its viewport after refocusing the editor', () => {
  const scroll = createTabScroll()
  const scroller = { scrollTop: 640 }
  let page = 'one'
  let focused = false

  scroll.show(scroller, 'one', 'two', () => { page = 'two' })
  scroller.scrollTop = 185
  scroll.show(scroller, 'two', 'one', () => { page = 'one' }, () => {
    assert.equal(page, 'one')
    focused = true
    scroller.scrollTop = 0
  })
  assert.equal(focused, true)
  assert.equal(scroller.scrollTop, 640)
  scroll.show(scroller, 'one', 'two', () => { page = 'two' })
  assert.equal(scroller.scrollTop, 185)
})

test('opening with no previous tab resets the viewport and works without a scroller', () => {
  const scroll = createTabScroll()
  const scroller = { scrollTop: 640 }

  scroll.show(scroller, '', 'one', () => {})
  assert.equal(scroller.scrollTop, 0)
  let loaded = false
  scroll.show(null, 'one', 'two', () => { loaded = true })
  assert.equal(loaded, true)
})

test('a failed load leaves the current viewport alone', () => {
  const scroll = createTabScroll()
  const scroller = { scrollTop: 640 }

  assert.throws(() => scroll.show(scroller, 'one', 'two', () => {
    throw new Error('Could not load page')
  }), /Could not load page/)
  assert.equal(scroller.scrollTop, 640)
})
