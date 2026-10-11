/* Shared prototype controls. Hidden native inputs retain form values only. */
(() => {
  'use strict';
  const chevron = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="m7 10 5 5 5-5"/></svg>';
  const check = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="m5 12 4 4 10-10"/></svg>';
  const folder = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 5h6l2 2h10v13H3Z"/></svg>';
  let sequence = 0;
  let openControl = null;
  let pointerInput = false;
  let searchBuffer = '';
  let searchTimer;
  const controllers = new WeakMap();

  function close(restore = false) {
    if (!openControl) return;
    const c = openControl;
    c.trigger.setAttribute('aria-expanded', 'false');
    c.trigger.removeAttribute('aria-activedescendant');
    c.menu.remove();
    openControl = null;
    if (restore && c.trigger.isConnected) c.trigger.focus({ preventScroll: true });
  }

  function positionMenu(c) {
    if (!c.trigger.isConnected) return close();
    const r = c.trigger.getBoundingClientRect();
    const viewport = window.visualViewport;
    const width = viewport?.width || innerWidth;
    const height = viewport?.height || innerHeight;
    const leftEdge = viewport?.offsetLeft || 0;
    const topEdge = viewport?.offsetTop || 0;
    const menuWidth = Math.min(Math.max(r.width, 184), width - 24);
    const below = height + topEdge - r.bottom - 18;
    const above = r.top - topEdge - 18;
    const desired = Math.min(c.menu.scrollHeight, 280);
    const upward = below < desired && above > below;
    const available = Math.max(44, upward ? above : below);
    c.menu.style.width = `${menuWidth}px`;
    c.menu.style.maxHeight = `${Math.min(280, available)}px`;
    c.menu.style.left = `${Math.max(leftEdge + 12, Math.min(r.left, leftEdge + width - menuWidth - 12))}px`;
    c.menu.style.top = `${upward ? Math.max(topEdge + 12, r.top - Math.min(desired, available) - 7) : r.bottom + 7}px`;
    c.menu.dataset.direction = upward ? 'up' : 'down';
  }

  function activate(c, index) {
    const options = Array.from(c.select.options);
    if (!options[index] || options[index].disabled) return;
    c.active = index;
    c.menu.querySelectorAll('[role=option]').forEach((el, i) => el.classList.toggle('highlighted', i === index));
    const active = c.menu.children[index];
    c.trigger.setAttribute('aria-activedescendant', active.id);
    if (active.offsetTop < c.menu.scrollTop) c.menu.scrollTop = active.offsetTop;
    else if (active.offsetTop + active.offsetHeight > c.menu.scrollTop + c.menu.clientHeight) c.menu.scrollTop = active.offsetTop + active.offsetHeight - c.menu.clientHeight;
  }

  function open(c, direction = 0) {
    close();
    if (c.select.disabled) return;
    const menu = document.createElement('div');
    menu.className = 'select-menu';
    menu.id = c.trigger.getAttribute('aria-controls');
    menu.setAttribute('role', 'listbox');
    menu.setAttribute('aria-label', c.label);
    Array.from(c.select.options).forEach((option, index) => {
      const el = document.createElement('div');
      el.id = `${menu.id}-option-${index}`;
      el.className = 'select-option';
      el.setAttribute('role', 'option');
      el.setAttribute('aria-selected', String(option.selected));
      el.setAttribute('aria-disabled', String(option.disabled));
      const label = document.createElement('span');
      label.textContent = option.textContent;
      el.append(label);
      const mark = document.createElement('span');
      mark.className = 'option-mark';
      mark.innerHTML = check;
      el.append(mark);
      el.addEventListener('pointermove', () => activate(c, index));
      el.addEventListener('pointerdown', event => event.preventDefault());
      el.addEventListener('click', () => choose(c, index));
      menu.append(el);
    });
    c.menu = menu;
    const dialog = c.trigger.closest('dialog[open]');
    (dialog || document.body).append(menu);
    c.trigger.setAttribute('aria-expanded', 'true');
    c.trigger.focus({ preventScroll: true });
    if (pointerInput) c.trigger.classList.add('pointer-focus');
    openControl = c;
    positionMenu(c);
    const enabled = Array.from(c.select.options).map((o, i) => o.disabled ? -1 : i).filter(i => i >= 0);
    const initial = c.select.selectedIndex >= 0 && !c.select.options[c.select.selectedIndex].disabled
      ? c.select.selectedIndex : enabled[0];
    activate(c, direction === 1 ? enabled[0] : direction === -1 ? enabled.at(-1) : initial);
  }

  function choose(c, index) {
    if (c.select.options[index]?.disabled) return;
    const changed = c.select.selectedIndex !== index;
    c.select.selectedIndex = index;
    c.trigger.querySelector('.select-value').textContent = c.select.options[index].textContent;
    close(true);
    if (changed) c.select.dispatchEvent(new Event('change', { bubbles: true }));
    // Some application changes re-render the page. Preserve the keyboard location.
    const replacement = document.querySelector(`[data-select-for="${c.select.id}"]`);
    replacement?.focus({ preventScroll: true });
    if (pointerInput) replacement?.classList.add('pointer-focus');
  }

  function step(c, offset) {
    const opts = Array.from(c.select.options);
    let index = c.active;
    do { index += offset; } while (index >= 0 && index < opts.length && opts[index].disabled);
    if (index >= 0 && index < opts.length) activate(c, index);
  }

  function selectControl(select) {
    if (controllers.has(select)) return;
    if (!select.id) select.id = `prototype-select-${++sequence}`;
    const wrapper = document.createElement('span');
    wrapper.className = 'custom-select';
    if (select.classList.contains('push')) wrapper.classList.add('push');
    const field = select.closest('label');
    const label = select.getAttribute('aria-label') || select.labels?.[0]?.childNodes[0]?.textContent.trim() || '选择选项';
    const trigger = document.createElement('button');
    trigger.type = 'button';
    trigger.className = 'select-trigger';
    trigger.dataset.selectFor = select.id;
    trigger.setAttribute('role', 'combobox');
    trigger.setAttribute('aria-haspopup', 'listbox');
    trigger.setAttribute('aria-expanded', 'false');
    trigger.setAttribute('aria-controls', `${select.id}-options`);
    trigger.setAttribute('aria-label', label);
    trigger.disabled = select.disabled;
    trigger.innerHTML = '<span class="select-value"></span>' + chevron;
    trigger.querySelector('.select-value').textContent = select.selectedOptions[0]?.textContent || '请选择';
    select.before(wrapper);
    wrapper.append(select, trigger);
    select.hidden = true;
    select.tabIndex = -1;
    select.setAttribute('aria-hidden', 'true');
    // The combobox is labeled directly; the wrapping field continues to label its input visually.
    if (field) field.classList.add('select-field');
    const c = { select, trigger, label, active: select.selectedIndex, menu: null };
    controllers.set(select, c);
    trigger.addEventListener('click', () => openControl === c ? close() : open(c));
    trigger.addEventListener('blur', () => { if (openControl === c) close(); });
    trigger.addEventListener('keydown', event => {
      trigger.classList.remove('pointer-focus');
      const key = event.key;
      // With the menu closed, Escape belongs to the enclosing dialog.
      if (key === 'Escape' && openControl !== c) return;
      if (['ArrowDown', 'ArrowUp', 'Home', 'End', 'Enter', ' ', 'Escape'].includes(key)) {
        event.preventDefault();
        event.stopPropagation();
        if (key === 'Escape') return close(true);
        if (key === 'Enter' || key === ' ') {
          if (openControl === c) choose(c, c.active);
          else open(c);
          return;
        }
        if (openControl !== c) open(c);
        if (key === 'ArrowDown') step(c, 1);
        if (key === 'ArrowUp') step(c, -1);
        if (key === 'Home') activate(c, Array.from(select.options).findIndex(o => !o.disabled));
        if (key === 'End') activate(c, Array.from(select.options).map((o, i) => o.disabled ? -1 : i).filter(i => i >= 0).at(-1));
      } else if (key === 'Tab') {
        close();
      } else if (key.length === 1 && !event.ctrlKey && !event.metaKey && !event.altKey) {
        event.preventDefault();
        clearTimeout(searchTimer);
        searchBuffer += key.toLocaleLowerCase();
        searchTimer = setTimeout(() => searchBuffer = '', 700);
        if (openControl !== c) open(c);
        const index = Array.from(select.options).findIndex(o => !o.disabled && o.textContent.toLocaleLowerCase().startsWith(searchBuffer));
        if (index >= 0) activate(c, index);
      }
    });
  }

  function fileControl(input) {
    if (input.dataset.customFile) return;
    input.dataset.customFile = 'true';
    input.hidden = true;
    input.tabIndex = -1;
    input.setAttribute('aria-hidden', 'true');
    const picker = document.createElement('button');
    picker.type = 'button';
    picker.className = 'btn outline file-picker';
    picker.dataset.fileFor = input.id;
    picker.setAttribute('aria-label', input.getAttribute('aria-label') || '选择文件');
    picker.innerHTML = folder + '<span>选择文件</span>';
    picker.addEventListener('click', event => { event.preventDefault(); input.click(); });
    input.after(picker);
    input.addEventListener('change', () => {
      picker.querySelector('span').textContent = input.files.length ? '重新选择' : '选择文件';
      const summary = input.id === 'upload-input' ? document.querySelector('#selected-file') : document.querySelector('#image-name');
      if (summary) {
        summary.setAttribute('aria-live', 'polite');
        summary.classList.add('file-summary');
      }
    });
  }

  function enhance(root = document) {
    root.querySelectorAll('select').forEach(selectControl);
    root.querySelectorAll('input[type=file]').forEach(fileControl);
    root.querySelectorAll('input[type=range]').forEach(range => {
      const paint = () => range.style.setProperty('--played', `${100 * (Number(range.value) - Number(range.min)) / (Number(range.max) - Number(range.min) || 1)}%`);
      paint();
      if (!range.dataset.customRange) {
        range.dataset.customRange = 'true';
        range.addEventListener('input', paint);
      }
    });
  }

  document.addEventListener('pointerdown', event => {
    pointerInput = true;
    document.querySelectorAll('.pointer-focus').forEach(el => el.classList.remove('pointer-focus'));
    event.target.closest('.select-trigger')?.classList.add('pointer-focus');
    if (openControl && !openControl.trigger.contains(event.target) && !openControl.menu.contains(event.target)) close();
  }, true);
  document.addEventListener('keydown', () => {
    pointerInput = false;
    document.querySelectorAll('.pointer-focus').forEach(el => el.classList.remove('pointer-focus'));
  }, true);
  window.addEventListener('resize', () => openControl && positionMenu(openControl));
  window.visualViewport?.addEventListener('resize', () => openControl && positionMenu(openControl));
  document.addEventListener('scroll', event => {
    if (openControl && !openControl.menu.contains(event.target)) close();
  }, true);
  window.prototypeControls = { enhance, close };
})();
