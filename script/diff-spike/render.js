import { FileDiff, parsePatchFiles, registerCustomTheme } from '@pierre/diffs'

// Map Mooring's Gypsum syntax roles to Shiki scopes for this Swift fixture.
function gypsum(mode) {
  const dark = mode === 'dark'
  const name = 'gypsum-' + mode
  const foreground = dark ? '#cccccc' : '#3b3b3b'
  const blue = dark ? '#569cd6' : '#0000ff'
  const purple = dark ? '#c586c0' : '#af00db'
  const scope = (scope, foreground) => ({scope, settings: {foreground}})
  registerCustomTheme(name, async () => ({
    name, type: mode, colors: {'editor.foreground': foreground, 'editor.background': dark ? '#1e1e1e' : '#ffffff'},
    tokenColors: [
      scope(['keyword','storage','entity.name','support.function','support.type'], blue),
      scope(['constant','variable.other.property','constant.character.escape'], purple),
      scope('comment', dark ? '#ce9178' : '#a31515'),
      scope('string', dark ? '#6a9955' : '#008000')
    ]
  }))
  return name
}

const files = []
let current, anchor, cursor, draft
const rows = item => [...item.host.shadowRoot.querySelectorAll('[data-line]')]
const point = row => ({
  line: Number(row.dataset.line),
  side: row.dataset.lineType === 'change-deletion' ? 'deletions' : 'additions'
})

function select(item, start, end) {
  if (current !== item) current?.view.setSelectedLines(null)
  current = item
  anchor = start
  cursor = end
  const lines = rows(item)
  const a = point(lines[start]), b = point(lines[end])
  item.view.setSelectedLines({start:a.line, side:a.side, end:b.line, endSide:b.side})
  lines[end].scrollIntoView({block:'nearest'})
}

function compose() {
  const lines = rows(current).slice(Math.min(anchor,cursor), Math.max(anchor,cursor)+1)
  const end = point(lines.at(-1))
  const input = document.createElement('textarea')
  input.placeholder = 'Comment · ⌘ Return to save'
  draft = {path:current.fileDiff.name, start:point(lines[0]), end, code:lines.map(l => l.textContent).join('\n')}
  const annotation = {lineNumber:end.line, side:end.side, metadata:input}
  const redraw = () => current.view.render({fileDiff:current.fileDiff, lineAnnotations:[...current.notes, annotation], forceRender:true})
  input.onkeydown = event => {
    event.stopPropagation()
    if (event.key === 'Escape') {
      current.view.render({fileDiff:current.fileDiff, lineAnnotations:current.notes, forceRender:true})
      draft = null
    } else if (event.metaKey && event.key === 'Enter' && input.value.trim()) {
      event.preventDefault()
      const note = document.createElement('article')
      note.textContent = input.value
      note.title = draft.path + ':' + draft.start.line + '-' + draft.end.line
      input.replaceWith(note)
      annotation.metadata = note
      current.notes.push(annotation)
      current.saved = {...draft, text:input.value}
      draft = null
    }
  }
  redraw()
  input.focus()
}

window.showPatch = (patch, mode) => {
  document.documentElement.style.colorScheme = mode
  const theme = gypsum(mode)
  for (const fileDiff of parsePatchFiles(patch).flatMap(p=>p.files)) {
    const section = document.body.appendChild(document.createElement('section'))
    const item = {fileDiff, section, notes:[]}
    item.view = new FileDiff({
      theme, themeType:mode, diffStyle:'unified', overflow:'wrap', stickyHeader:true,
      enableLineSelection:true, lineDiffType:'word-alt',
      renderAnnotation: annotation => annotation.metadata,
      onLineSelectionEnd(range) {
        if (!range || draft) return
        const index = (line,side) => rows(item).findIndex(row=>point(row).line===line && point(row).side===side)
        const start = index(range.start,range.side)
        const end = index(range.end,range.endSide ?? range.side)
        if (start < 0 || end < 0) return
        current = item
        anchor = start
        cursor = end
        compose()
      }
    })
    item.view.render({fileDiff, containerWrapper:section})
    item.host = section.firstElementChild
    files.push(item)
  }
  window.spike = {files, rows, get draft(){return draft}}
}

let visual = false
window.onkeydown = event => {
  if (draft || event.metaKey || event.ctrlKey || !files.length) return
  const item = current || files[0]
  const index = cursor ?? 0
  switch (event.key) {
    case 'v': visual = true; select(item,index,index); break
    case 'j': case 'k': {
      const next = Math.max(0,Math.min(rows(item).length-1,index+(event.key==='j'?1:-1)))
      select(item,visual ? anchor : next,next)
      break
    }
    case 'c':
      if (!current) select(item,0,0)
      visual = false
      compose()
      break
    case 'Escape':
      if (visual) { visual=false; select(item,index,index) }
      else window.webkit.messageHandlers.terminal.postMessage('focus')
      break
    default: return
  }
  event.preventDefault()
}
