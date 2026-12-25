// Playwright serializes this function into the editor. Walk visible content
// only, without invoking controls or following links. Compos splits single
// words over several face/key elements, so join runs before formatting rows.
'use strict';

module.exports = function describe() {
  const editor = document.getElementById('editor');
  const online = !!editor?.dataset.frame && !!document.querySelector('.phx-connected') &&
    !editor.closest('.phx-error,.phx-loading');
  if (!online) return { online: false };

  const visible = el => !el.closest('[hidden],[aria-hidden="true"]') &&
    el.checkVisibility({ visibilityProperty: true, opacityProperty: true });
  const first = selector => Array.prototype.find.call(editor.querySelectorAll(selector), visible);
  const windows = editor.querySelectorAll('.window[data-buffer]');
  const selected = first('.window[data-buffer]:is(.active,[active=true])') ||
    Array.prototype.find.call(windows, visible);
  const panel = first('.mb-panel,.transient-panel,.which-key,.app-menu,[role=dialog][aria-modal=true]');
  const input = panel?.querySelector('.mb-input-row');
  const selectedRow = '.hl-line,.selected,[aria-selected=true],[data-current="1"],.anchor-current,.lt-current';
  const flat = str => str.replace(/\s+/g, ' ').trim();
  const ignore = 'script,style,template,noscript,link,meta,[hidden],[aria-hidden=true],input[type=hidden],' +
    'c-linenum,.linenum,.dismiss-action,c-modeline,.dseg-chat-title,.c-tabs-arrow';
  const rows = '.lg-row,tr,c-tr,c-stat,[role=row],.c-kv-row,.mb-cand,.wk-item,.pc-row,.lt-tile,' +
    '.transient-item,.app-menu-item';
  const actions = 'button,[role=button],c-action,.c-keymap-row,.keys-more,a[href]';
  const blocks = 'c-line,c-row,c-item,c-title,c-headline,c-meta,c-toolbar,c-headerline,c-footerline,' +
    'c-group,c-tabs,c-minibuffer-head,c-minibuffer-input,c-which-key-title,pre,p,li,dt,dd,' +
    'c-prose,c-bullet,c-callout,c-quote,c-card,c-empty,c-audio,c-video,c-header,' +
    'div,section,summary,h1,h2,h3,h4,h5,h6,[role=listitem],[role=option],[role=heading]';

  let visits = 30000;
  function read(root, limit) {
    if (!root) return '';
    let remaining = limit * 2, nodes = Math.min(limit, 12000);
    function take(str) {
      const run = str.slice(0, remaining);
      remaining -= run.length;
      return run;
    }
    function visit(el, depth) {
      if (--nodes < 0 || --visits < 0 || remaining <= 0 || depth > 48) return '';
      if (el.nodeType === 3) {
        const run = take(el.data);
        return run.includes('\n') && !run.trim() ? '' : run;
      }
      if (el.nodeType !== 1 || el.matches(ignore) || (el !== root && (el === panel || el === input))) return '';
      const style = el.ownerDocument.defaultView.getComputedStyle(el);
      if (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') return '';
      let label = (el.getAttribute('aria-label') || '').slice(0, 512);
      if (!label && el.hasAttribute('aria-labelledby')) {
        const ids = el.getAttribute('aria-labelledby').slice(0, 256).split(/\s+/, 4);
        label = ids.map(id => el.ownerDocument.getElementById(id)).filter(ref => ref && visible(ref))
          .map(ref => ref.firstChild?.nodeValue?.slice(0, 128) || '').join(' ').trim();
      }
      const tag = el.localName;
      if (tag === 'br') return '\n';
      if (tag === 'iframe') {
        // contentDocument is null for sandboxed and cross-origin previews.
        const body = el.contentDocument?.body;
        return '\n' + ((body && visit(body, depth + 1)) || take(label || el.title || 'Embedded page')) + '\n';
      }
      if (el.matches('img,svg,video,audio,canvas,[role=img]')) {
        const name = label || el.getAttribute('alt') || el.getAttribute('title') ||
          el.querySelector('title')?.firstChild?.nodeValue || '';
        return name ? ' [' + flat(take(name.slice(0, 512))) + '] ' : '';
      }
      if (el.matches('input,textarea,select')) {
        const value = el.type === 'password' ? '••••' : el.type === 'checkbox' || el.type === 'radio' ?
          (el.checked ? 'checked' : 'unchecked') : el.selectedOptions?.[0]?.label || el.value;
        return ' [' + flat(take(label + ' ' + (value || el.placeholder || '').slice(0, 1024))) + '] ';
      }
      const row = el.matches(rows);
      const tab = el.matches('c-tab,[role=tab]');
      const action = el.matches(actions);
      const parts = [];
      for (let n = el.firstChild; n && nodes > 0 && visits > 0 && remaining > 0; n = n.nextSibling) {
        if (tag === 'details' && !el.open && n.localName !== 'summary') { nodes--; continue; }
        const part = visit(n, depth + 1);
        if (part && (!row || part.trim())) parts.push(row ? flat(part) : part);
      }
      const value = parts.join(row ? '  ' : '');
      if (tab) {
        const name = label ? take(label) : flat(value);
        return el.matches('.c-tab-on,[aria-selected=true],[aria-current=page]') ? ' [' + name + '] ' : ' ' + name + ' ';
      }
      let line = value.trim() ? value : take(label) || value;
      if (el === panel && label && !flat(line).startsWith(flat(label))) line = take(label) + '\n' + line;
      if (action) {
        const name = (label && value.trim() ? take(label) : flat(line)) || take(el.title || '');
        line = name ? ' [' + name + '] ' : '';
        if (!row) return line;
      }
      if (el.matches('.c-action-key,.c-keymap-key,.c-title-text,.mb-input,.ml-menu-key-apart')) return value + ' ';
      if (tag === 'c-status') return ' ' + value + ' ';
      if (!row && !el.matches(blocks)) return line;
      return '\n' + (line.trim() && el.matches(selectedRow) ? '› ' : '') + line + '\n';
    }
    return visit(root, 0).replace(/[\u0000-\u0009\u000b-\u001f\u007f\u00a0]/g, ' ')
      .replace(/[━─]{3,}/g, '').split('\n').map(line => line.trim().replace(/ {3,}/g, '  ').replace(/^› +/, '› '))
      .filter(Boolean).join('\n').slice(0, limit);
  }

  // Long virtualized lists and completion panels can still keep the selected
  // row beyond our budget. Surface that row even when the surrounding list is cut.
  function withSelection(root, limit) {
    const body = read(root, limit);
    if (/^› /m.test(body)) return body;
    const focus = root.querySelector(selectedRow);
    if (!focus || !visible(focus) || focus.closest('c-tabs,[role=tablist]')) return body;
    const current = read(focus, 1024);
    return current && !body.includes(current) ? (current + '\n' + body).slice(0, limit) : body;
  }
  const output = [];
  if (panel) output.push(read(input, 1024), withSelection(panel, 6000));
  // Put the focused pane first so a long listing cannot bury the active app.
  if (selected) {
    output.push(read(first('c-echo'), 1000));
    let budget = 54000;
    const panes = [selected];
    for (const w of windows) {
      if (w !== selected && visible(w)) panes.push(w);
      if (panes.length === 12) break;
    }
    for (const w of panes) {
      const title = (w === selected ? '▸ ' : '') + flat(w.dataset.buffer.slice(0, 128));
      const body = withSelection(w, Math.min(budget, w === selected ? 36000 : 12000));
      const pane = title + '\n' + body;
      output.push(pane);
      budget -= pane.length;
      if (budget <= 0 || visits <= 0) break;
    }
    output.push(read(first('c-menubar'), 640));
  } else {
    output.push(read(editor, 48000));
  }
  return {
    online, id: editor.dataset.frame, prompt: !!panel?.matches('.mb-panel'),
    title: flat((selected?.dataset.buffer || 'Compos').slice(0, 128)),
    text: output.filter(Boolean).join('\n\n').slice(0, 64000)
  };
};
