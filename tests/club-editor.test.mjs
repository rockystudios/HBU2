import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../club/index.html", import.meta.url), "utf8");
const script = page.match(/<script>([\s\S]*?)<\/script>/)[1];

function editor() {
  class Element {
    constructor() { this.children = []; this.events = {}; this.value = ''; this.textContent = ''; }
    addEventListener(type, handler) { this.events[type] = handler; }
    append(child) { this.children.push(child); }
    replaceChildren() { this.children = []; }
  }
  const elements = Object.fromEntries(['file-list', 'code-editor', 'editor-label', 'live-preview', 'status', 'new-file', 'delete-file', 'open-folder'].map(id => [id, new Element()]));
  const files = new Map([['index.html', '<h1>Original</h1>']]);
  const folder = {
    name: 'project',
    async *values() { for (const name of files.keys()) yield { name, kind: 'file' }; },
    async getFileHandle(name, options) {
      if (!files.has(name)) {
        if (!options?.create) throw Object.assign(new Error('Missing file'), { name: 'NotFoundError' });
        files.set(name, '');
      }
      return {
        name,
        async getFile() { return { text: async () => files.get(name) }; },
        async createWritable() {
          let text;
          return { async write(value) { text = value; }, async close() { files.set(name, text); } };
        }
      };
    },
    async removeEntry(name) { files.delete(name); }
  };
  const context = vm.createContext({
    document: { getElementById: id => elements[id], createElement: () => new Element() },
    window: { showDirectoryPicker: async () => folder },
    prompt: () => 'new.html', confirm: () => true,
    console: { error() {} }
  });
  vm.runInContext(script, context);
  return { elements, files, context };
}

test('scratch preview, folder access, file creation, saving and deletion work', async () => {
  const { elements: e, files, context } = editor();
  e['code-editor'].value = '<h1>Scratch</h1>';
  e['code-editor'].events.input();
  assert.equal(e['live-preview'].srcdoc, '<h1>Scratch</h1>');
  await e['open-folder'].events.click();
  assert.equal(e['file-list'].children.length, 1);
  await e['new-file'].events.click();
  assert.equal(files.get('new.html'), '');
  assert.equal(e['file-list'].children.length, 2);
  e['code-editor'].value = 'first';
  e['code-editor'].events.input();
  e['code-editor'].value = 'latest';
  e['code-editor'].events.input();
  await vm.runInContext('pendingWrites', context);
  assert.equal(files.get('new.html'), 'latest');
  await e['delete-file'].events.click();
  assert.equal(files.has('new.html'), false);
  assert.equal(e['file-list'].children.length, 1);
  assert.equal(e['live-preview'].srcdoc, '');
});

test('existing files are not overwritten on creation and can be opened', async () => {
  const { elements: e, files, context } = editor();
  await e['open-folder'].events.click();
  context.prompt = () => 'index.html';
  await e['new-file'].events.click();
  assert.equal(files.get('index.html'), '<h1>Original</h1>');
  assert.match(e.status.textContent, /already exists/);
  await e['file-list'].children[0].children[0].events.click();
  assert.equal(e['code-editor'].value, '<h1>Original</h1>');
});

test('editor uses a black background and isolates preview scripts', () => {
  assert.match(page, /body\s*\{[^}]*background:\s*#000/);
  assert.match(page, /<iframe[^>]+sandbox="allow-scripts"/);
});
