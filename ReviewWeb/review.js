import { FileDiff, parsePatchFiles, registerCustomTheme } from '@pierre/diffs'

// Map Mooring's Gypsum syntax roles to Shiki scopes for the unified diff.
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

const themes = {light:gypsum('light'), dark:gypsum('dark')}
const main = document.querySelector('main')
const tree = document.querySelector('aside')
const dialog = document.querySelector('dialog')
let settings, review, current, anchor, cursor, draft, visual = false
let files = []
const collapsed = new Set()
const rows = item => [...(item?.host?.shadowRoot?.querySelectorAll('[data-line]') ?? [])]
const side = row => row.dataset.lineType === 'change-deletion' ? 'deletions' : 'additions'
const number = row => Number(row.dataset.line)
const post = (action, data={}) => window.webkit.messageHandlers.review.postMessage({action,generation:settings.generation,...data})

function element(tag,text,cls) {
  const node = document.createElement(tag)
  if (text != null) node.textContent = text
  if (cls) node.className = cls
  return node
}

function button(label, title, action) {
  const node = element('button',label)
  node.type = 'button'
  node.title = title
  node.onclick = action
  return node
}

function fold(item, closed) {
  if (draft && closed && item.section.contains(draft)) return
  if (closed) collapsed.add(item.path)
  else collapsed.delete(item.path)
  item.body.hidden = closed
  item.arrow.textContent = closed ? '▶' : '▼'
}

function reveal(item) {
  fold(item,false)
  item.section.scrollIntoView({block:'start'})
  current = item
  cursor = anchor = 0
  visual = false
}

function commentCard(note, overview=false) {
  const card = element('article')
  const label = note.path + (note.start ? ':' + note.start + (note.end!==note.start ? '–'+note.end : '') : '')
    + (note.removed ? ' · removed' : '') + (note.outdated ? ' · outdated' : '')
  card.append(element('small',label),element('div',note.text))
  if (overview && note.code) card.append(element('pre',note.diffExcerpt ?? note.code))
  card.append(button('Edit','Edit comment',()=>editor(card,{id:note.id},note.text)),
              button('Delete','Delete comment',()=>{ if (!draft) post('delete',{id:note.id}) }))
  return card
}

function editor(container, info, text='') {
  if (draft) return
  post('edit')
  const form = element('form')
  draft = form
  const input = element('textarea')
  input.placeholder = 'Add a review comment…'
  input.value = text
  const finish = save => {
    if (save && !input.value.trim()) return
    draft = null
    if (save) post('save',{...info,text:input.value.trim()})
    else { post('cancel'); renderNotes() }
  }
  input.onkeydown = event => {
    event.stopPropagation()
    if (event.key === 'Escape' || event.metaKey && event.key === 'Enter') {
      event.preventDefault()
      finish(event.key === 'Enter')
    }
  }
  form.append(input,button('Cancel','Escape',()=>finish(false)),button('Save ⌘↩','Save comment',()=>finish(true)))
  container.replaceChildren(form)
  input.focus()
  form.scrollIntoView({block:'nearest'})
}

function redraw(item, extra) {
  const notes = review.comments.filter(note => note.path === item.path ||
    (note.removed && note.path === item.oldPath))
  item.check.checked = Object.hasOwn(review.viewed,item.path)
  item.notes.replaceChildren(...notes.filter(n=>!n.start).map(n=>commentCard(n)))
  if (!item.view) return
  const lines = rows(item)
  const annotations = notes.filter(n=>n.start && !n.outdated && (!n.removed || n.base===settings.base)
    && lines.some(row=>number(row)===n.end && (side(row)==='deletions')===n.removed))
    .map(n=>({lineNumber:n.end,side:n.removed?'deletions':'additions',metadata:commentCard(n)}))
  if (extra) annotations.push(extra)
  item.view.render({fileDiff:item.diff,lineAnnotations:annotations,forceRender:true})
}

function renderNotes() {
  files.forEach(item=>redraw(item))
  if (dialog.open && dialog.dataset.kind==='overview') showDialog('overview')
}

function compose(item, start, end) {
  if (draft) return
  current = item
  visual = false
  const holder = element('div')
  if (start == null) {
    item.notes.append(holder)
    editor(holder,{path:item.path})
    return
  }
  anchor = start
  cursor = end
  const lines = rows(item).slice(Math.min(start,end),Math.max(start,end)+1)
  if (!lines.length) return
  const last = lines.at(-1)
  const removed = lines.every(row=>side(row)==='deletions')
  const selected = lines.filter(row=>(side(row)==='deletions')===removed)
  const info = {path:item.path,start:number(selected[0]),end:number(selected.at(-1)),removed,
    code:selected.map(row=>row.textContent).join('\n')}
  if (selected.length !== lines.length) {
    const deleted = lines.filter(row=>side(row)==='deletions')
    info.removedStart = number(deleted[0])
    info.removedEnd = number(deleted.at(-1))
    info.diffExcerpt = lines.map(row=>{
      const prefix = side(row)==='deletions' ? '-' : row.dataset.lineType==='change-addition' ? '+' : ' '
      return prefix + row.textContent
    }).join('\n')
  }
  redraw(item,{lineNumber:number(last),side:side(last),metadata:holder})
  editor(holder,info)
}

function renderFile(file) {
  const section = element('section')
  const header = element('header')
  const body = element('div')
  const notes = element('div')
  const check = element('input')
  check.type = 'checkbox'
  check.title = 'Viewed'
  const toggle = () => fold(item,!body.hidden)
  const arrow = button('▼','Collapse or expand',toggle)
  const item = {...file,section,header,body,notes,check,arrow}
  const name = file.oldPath ? file.oldPath+' → '+file.path : file.path
  const path = button('\u202a'+name+'\u202c',name,toggle)
  path.className = 'path'
  header.append(arrow,path)
  if (file.added != null) header.append(element('span','+'+file.added,'plus'),element('span','−'+file.deleted,'minus'))
  header.append(button('＋','Comment on file (C)',()=>{fold(item,false);compose(item)}),check)
  check.onchange = () => {
    if (draft) {check.checked=!check.checked;return}
    fold(item,check.checked)
    post('viewed',{path:file.path})
  }
  body.append(notes)
  section.append(header,body)
  main.append(section)
  const status = text => body.append(element('div',text,'status'))
  if (file.added == null) status('Binary file')
  else if (file.problem) status(file.problem)
  else if (file.patch == null) body.append(button('Load diff','Load large or generated file',()=>post('load',{path:file.path})))
  else {
    try {
      item.diff = parsePatchFiles(file.patch).flatMap(p=>p.files)[0]
      if (!item.diff?.hunks.length) status(file.oldPath ? 'Renamed' : 'No text changes')
      else mount(item)
    } catch (error) {
      item.view = null
      status('Could not render diff · '+error.message)
    }
  }
  fold(item,collapsed.has(file.path))
  return item
}

function mount(item) {
  function rangeSelected(range) {
    if (!range || draft || selecting) return
    const lines = rows(item)
    const index = (n,s) => lines.findIndex(row=>number(row)===n && side(row)===s)
    const a = index(range.start,range.side)
    const b = index(range.end,range.endSide ?? range.side)
    if (a>=0 && b>=0) compose(item,a,b)
  }
  item.view = new FileDiff({
    theme:themes[settings.mode],themeType:settings.mode,diffStyle:'unified',overflow:settings.wrap?'wrap':'scroll',
    disableFileHeader:true,enableGutterUtility:true,enableLineSelection:true,lineDiffType:'word-alt',
    renderAnnotation: annotation=>annotation.metadata,
    onLineSelectionEnd:rangeSelected,onGutterUtilityClick:rangeSelected,
    onLineClick:({lineNumber,side:s})=>{
      if (draft) return
      const index = rows(item).findIndex(row=>number(row)===lineNumber && side(row)===s)
      if (index>=0) {current=item;anchor=cursor=index;visual=false}
    }
  })
  item.view.render({fileDiff:item.diff,containerWrapper:item.body})
  item.host = item.body.querySelector('diffs-container')
  item.host.addEventListener('click',event=>{
    if (!item.expanded && event.composedPath().some(node=>node.hasAttribute?.('data-separator')))
      post('expand',{path:item.path})
  })
  if (!item.expanded && !item.untracked && !item.patch.includes('--- /dev/null'))
    item.body.append(button('Show full context','Expand unchanged lines',()=>post('expand',{path:item.path})))
}

function renderTree() {
  tree.hidden = !settings.tree
  tree.replaceChildren()
  if (tree.hidden) return
  const dirs = new Map()
  for (const item of files) {
    let parent = tree, path = ''
    const parts = item.path.split('/')
    const name = parts.pop()
    for (const part of parts) {
      path += '/'+part
      if (!dirs.has(path)) {
        const dir = element('details')
        dir.open = true
        dir.append(element('summary',part))
        parent.append(dir)
        dirs.set(path,dir)
      }
      parent = dirs.get(path)
    }
    parent.append(button(name,item.path,()=>reveal(item)))
  }
}

function showDialog(kind) {
  dialog.dataset.kind = kind
  const close = button('Done','Close',()=>{ if (!draft) dialog.close() })
  close.style.float = 'right'
  dialog.replaceChildren(close,element('h3',kind==='help'?'Keyboard shortcuts':'Review comments'))
  if (kind==='help') dialog.append(element('pre',[
    'Navigation','j / k       Next / previous line','Ctrl d / u  Half page down / up','[ / ]       Previous / next hunk','{ / }       Previous / next file',
    '', 'Review','v           Select lines','c / C       Comment on selection / file','⌘ Return    Save comment','m / M       Next / previous comment','y           Copy review','Esc         Cancel / return to terminal'
  ].join('\n')))
  else if (!review.comments.length) dialog.append(element('div','No comments yet','status'))
  else dialog.append(...review.comments.map(note=>commentCard(note,true)))
  if (!dialog.open) dialog.showModal()
}
dialog.oncancel = event=>{if(draft) event.preventDefault()}

let selecting = false
function select(item,index) {
  const lines = rows(item)
  if (!lines[index] || !item) return
  selecting = true
  try {
    if (current!==item) {current?.view?.setSelectedLines(null); visual=false}
    current=item
    cursor=index
    if (!visual) anchor=index
    const a=lines[anchor] ?? lines[index], b=lines[index]
    item.view.setSelectedLines({start:number(a),side:side(a),end:number(b),endSide:side(b)})
    b.scrollIntoView({block:'nearest'})
  } finally { selecting=false }
}

function move(step,hunk=false) {
  const visible = files.filter(item=>item.view && !item.body.hidden)
  let i=visible.indexOf(current)
  if (i<0) return select(visible[0],0)
  const lines=rows(current)
  let next=cursor+step
  if (hunk) {
    const starts = current.diff.hunks.map(h=>h.unifiedLineStart)
    const indices = starts.map(n=>lines.findIndex(row=>Number(row.dataset.lineIndex.split(',')[0])===n))
    next = step>0 ? indices.find(n=>n>cursor) ?? lines.length : indices.findLast(n=>n>=0 && n<cursor) ?? -1
  }
  if (lines[next]) return select(current,next)
  if (visual) return
  const item=visible[i+Math.sign(step)]
  if (item) select(item,step>0?0:rows(item).length-1)
  else select(current,step>0?lines.length-1:0)
}

let noteIndex = -1
window.onkeydown = event=>{
  if (draft || event.metaKey || event.altKey || dialog.open || !settings) return
  const item = current || files.find(f=>!f.body.hidden) || files[0]
  if (event.ctrlKey && !['u','d'].includes(event.key)) return
  switch (event.key) {
    case 'Escape':
      if (visual) {visual=false;select(item,cursor)}
      else post('focus')
      break
    case '?': showDialog('help');break
    case 'y': post('copy');break
    case 'j': case 'k': move(event.key==='j'?1:-1);break
    case '[': case ']': move(event.key===']'?1:-1,true);break
    case 'u': case 'd':
      if (!event.ctrlKey) return
      move((event.key==='d'?1:-1)*Math.max(1,Math.floor(main.clientHeight/(settings.size*3))))
      break
    case '{': case '}': {
      const file=files[files.indexOf(item)+(event.key==='}'?1:-1)]
      if (file) {reveal(file);select(file,0)}
      break
    }
    case 'v':
      if (!rows(item).length) return
      visual=!visual
      anchor=cursor
      select(item,cursor)
      break
    case 'c': case 'C':
      if (!item) return
      fold(item,false)
      if (event.key==='C' || !item.view) compose(item)
      else compose(item,visual?anchor:cursor,cursor)
      break
    case 'm': case 'M': {
      const count=review.comments.length
      if (!count) return
      noteIndex = noteIndex<0 ? (event.key==='m'?0:count-1) : (noteIndex+(event.key==='m'?1:-1)+count)%count
      const note=review.comments[noteIndex]
      const file=files.find(f=>f.path===note.path || f.oldPath===note.path)
      if (!file || note.outdated) {showDialog('overview');break}
      reveal(file)
      const index=rows(file).findIndex(row=>number(row)===note.end && (side(row)==='deletions')===note.removed)
      if (index>=0) select(file,index)
      else if (note.start) showDialog('overview')
      break
    }
    default:return
  }
  event.preventDefault()
}

function display(data) {
  const same = data.generation===settings?.generation
  const position=same?main.scrollTop:0
  const oldPath=same?current?.path:null
  const oldCursor=cursor
  const oldAnchor=anchor
  const wasVisual=visual
  if (!same) {
    collapsed.clear()
    Object.keys(data.review.viewed).forEach(path=>collapsed.add(path))
    noteIndex=-1
    dialog.close()
  }
  if (same) {
    for (const path of Object.keys(review.viewed)) {
      if (!Object.hasOwn(data.review.viewed,path)) collapsed.delete(path)
    }
  }
  settings=data
  review=data.review
  const style=document.documentElement.style
  style.colorScheme=data.mode
  style.setProperty('--diffs-font-family',JSON.stringify(data.font)+', monospace')
  style.setProperty('--diffs-font-size',data.size+'px')
  style.setProperty('--diffs-line-height',Math.ceil(data.size*1.5)+'px')
  files.forEach(f=>f.view?.cleanUp())
  main.replaceChildren()
  files=data.files.map(renderFile)
  if (!files.length) main.append(element('div','No changes','status'))
  renderTree()
  renderNotes()
  current=files.find(f=>f.path===oldPath) || files.find(f=>f.view && !f.body.hidden)
  cursor=anchor=0
  visual=false
  if (current && current.path===oldPath && rows(current)[oldCursor]) {
    visual=wasVisual
    anchor=oldAnchor
    select(current,oldCursor)
  }
  main.scrollTop=position
}

window.review=(action,data)=>{
  if (action==='display') display(data)
  else if (action==='notes') {
    for (const file of files) {
      if (Object.hasOwn(review.viewed,file.path) && !Object.hasOwn(data.review.viewed,file.path)) fold(file,false)
    }
    review=data.review
    renderNotes()
  }
  else if (action==='help'||action==='overview') showDialog(action)
  else if (action==='collapse'||action==='expandAll') files.forEach(item=>fold(item,action==='collapse'))
}
