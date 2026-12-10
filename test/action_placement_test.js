// Browser-free regression test for direct POST action location and confirmation.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(__dirname + '/../assets/javascripts/amanat_migration.js', 'utf8');

function run({hasToolbar = true, hasSource = true, confirm = true} = {}) {
  const bar = {children: [], querySelectorAll: () => bar.children, appendChild: node => {
    bar.children.push(node);
    node.parent = bar;
  }, closest: () => null};
  const copy = {className: 'icon icon-copy', getAttribute: () => '/issues/30/copy', parent: bar};
  const edit = {className: 'icon icon-edit', getAttribute: () => '/issues/30/edit', parent: bar};
  bar.children.push(edit, copy);
  const form = {id: 'amanat-migration-form', className: 'amanat-form', listeners: {},
    addEventListener(name, f) {this.listeners[name] = f; }};
  const button = {id: 'amanat-migration-action', disabled: false, listeners: {},
    addEventListener(name, f) {this.listeners[name] = f; }};
  copy.insertAdjacentElement = (_position, node) => {
    bar.children.splice(bar.children.indexOf(copy) + 1, 0, node);
    node.parent = bar;
  };
  edit.insertAdjacentElement = (_position, node) => {
    bar.children.splice(bar.children.indexOf(edit) + 1, 0, node);
    node.parent = bar;
  };
  const wrapper = {remove() {this.removed = true; }};
  const doc = {
    readyState: 'complete', addEventListener() {},
    getElementById(name) {
      if (name === 'content') return {querySelectorAll: () => hasToolbar ? [bar] : []};
      if (!hasSource) return null;
      return name === 'amanat-action-source' ? wrapper : name === 'amanat-migration-form' ? form : name === 'amanat-migration-action' ? button : null;
    }
  };
  vm.runInNewContext(source, {document: doc, window: {confirm: () => confirm}});
  return {bar, wrapper, form, button};
}
const normal = run();
assert.deepEqual(normal.bar.children.map(n => n.id || n.className), ['icon icon-edit','icon icon-copy','amanat-migration-form']);
assert.equal(normal.wrapper.removed, true);
normal.form.listeners.submit({preventDefault() {throw new Error('first submit unexpectedly prevented');}});
let secondPrevented = false;
normal.form.listeners.submit({preventDefault() {secondPrevented = true;}});
assert.equal(secondPrevented, true);
const cancel = run({confirm: false});
let prevented = false;
cancel.button.listeners.click({preventDefault() {prevented = true;}});
assert.equal(prevented, true);
const tender = run({hasSource: false});
assert.equal(tender.bar.children.length, 2);
const customTheme = run({hasToolbar: false});
assert.equal(customTheme.wrapper.removed, undefined);
console.log('5 placement and direct submission checks passed');
