window.probe = async () => {
  const {files, rows} = spike
  const item = files[0]
  const root = item.host.shadowRoot
  const frame = () => new Promise(resolve=>requestAnimationFrame(resolve))
  const check = (ok, message) => { if (!ok) throw Error(message) }
  const key = (key, metaKey=false) => document.activeElement.dispatchEvent(
    new KeyboardEvent('keydown',{key,metaKey,composed:true,bubbles:true,cancelable:true}))
  const numbers = [...root.querySelectorAll('[data-column-number]')]
  function pointer(type,index) {
    const node = numbers[index]
    const rect = node.getBoundingClientRect()
    node.dispatchEvent(new PointerEvent(type, {
      pointerType:'mouse', pointerId:2, buttons:type==='pointerup'?0:1, button:0,
      clientX:rect.right-6,clientY:rect.top+9, bubbles:true, composed:true, cancelable:true
    }))
  }
  pointer('pointerdown',1)
  pointer('pointermove',3)
  await frame()
  pointer('pointerup',3)
  await frame()
  const mouse = spike.draft
  check(mouse,'no drag')
  key('Escape')
  key('k'); key('k'); key('v'); key('j'); key('j'); key('c')
  check(JSON.stringify(spike.draft)===JSON.stringify(mouse),'range mismatch '+JSON.stringify([mouse,spike.draft]))
  check(mouse.start.line===18 && mouse.end.line===20 && mouse.path==='Martty/Terminal/GhosttyRuntime.swift','wrong coordinates')
  check(document.activeElement.matches('textarea'),'editor focus')
  for (const letter of 'jkvcy') {
    key(letter)
    document.execCommand('insertText',false,letter)
  }
  key('Enter',true)
  check(item.saved?.text==='jkvcy','save')
  await frame()
  const expected = document.documentElement.style.colorScheme === 'dark' ? '#569cd6' : '#0000ff'
  check(rows(item)[0].innerHTML.toLowerCase().includes(expected),'missing Gypsum keyword')
  let wrapped = 0, headers = 0
  for (const file of files) {
    const shadow = file.host.shadowRoot
    const gutters = [...shadow.querySelectorAll('[data-column-number]')]
    const lines = rows(file)
    for (const [i,row] of lines.entries()) {
      const box = row.getBoundingClientRect()
      if (box.height > 30) wrapped++
      check(Math.abs(gutters[i].getBoundingClientRect().top-box.top)<1,'misaligned '+file.fileDiff.name+':'+row.dataset.line)
    }
    const bounds = file.section.getBoundingClientRect()
    if (bounds.height < innerHeight || headers >= 4) continue
    scrollBy(0,bounds.top+100)
    await frame()
    const header = shadow.querySelector('[data-diffs-header]')
    check(Math.abs(header.getBoundingClientRect().top)<1,'sticky '+header.getBoundingClientRect().top)
    headers++
  }
  check(headers>=3 && wrapped>0,'insufficient sample')
  scrollTo(0,0)
  const timings = []
  const distance = document.documentElement.scrollHeight-innerHeight
  let last = await frame()
  for (let i=1;i<=60;i++) {
    scrollTo(0,distance*i/60)
    const now = await frame()
    timings.push(now-last)
    last = now
  }
  scrollTo(0,0)
  await frame()
  check(item.host.querySelector('article')?.textContent==='jkvcy','lost note')
  check(rows(item).slice(1,4).map(n=>n.textContent).join('\n')===mouse.code,'lost selection')
  key('Escape')
  await frame()
  return JSON.stringify({files:files.length,headers,wrapped,mouse,distance,p95:timings.sort((a,b)=>a-b)[56],worst:timings.at(-1)})
}
