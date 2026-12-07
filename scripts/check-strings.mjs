// The texts of the MatPhoto code (Text, Button, Label, String(localized:) …) that have no German translation; an interpolation matches any format
// specifier of the key (%lld, %@). Run before a commit: node scripts/check-strings.mjs [Apps/MatPhoto]
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = process.argv[2] ?? join(dirname(fileURLToPath(import.meta.url)), '..', 'Apps', 'MatPhoto');

function keysOf(file) {
  const keys = new Set();
  if (!existsSync(file)) return keys;
  const text = readFileSync(file, 'utf8');
  if (file.endsWith('.stringsdict')) {
    for (const m of text.matchAll(/^\t<key>(.*?)<\/key>/gm)) keys.add(m[1].replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>'));
    return keys;
  }
  for (const m of text.matchAll(/^"((?:[^"\\]|\\.)*)"\s*=/gm)) keys.add(m[1].replace(/\\"/g, '"').replace(/\\n/g, '\n'));
  return keys;
}

function swiftFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) out.push(...swiftFiles(path));
    else if (name.endsWith('.swift')) out.push(path);
  }
  return out;
}

// an interpolation \(…) with parentheses inside it, three deep
const interpolation = String.raw`\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)`;
const interpolations = new RegExp(interpolation);

// call sites whose first string literal is a LocalizedStringKey (SwiftUI) or a localized String
const call = new RegExp(String.raw`(?:\bText|\bButton|\bLabel|\bToggle|\bSection|\bLabeledContent|\bTextField|\bSecureField|\bPicker|\bMenu|\bContentUnavailableView|\.navigationTitle|\.alert|\.confirmationDialog|\.accessibilityLabel|\.accessibilityHint|\.accessibilityValue|String\(localized:|LocalizedStringKey\(|\bStepper|\bDatePicker|\bLink|\bProgressView|\bchoose|\.badge|\bGroupBox|\bDisclosureGroup|\.help|\.searchable\(text:[^,]+,\s*prompt:)\s*\(?\s*"((?:`
  + interpolation + String.raw`|[^"\\]|\\.)*)"`, 'g');

function toPattern(literal) {
  // \(x) becomes any format specifier; the rest is literal
  const parts = literal.split(interpolations);
  const esc = (s) => s.replace(/\\"/g, '"').replace(/\\n/g, '\n').replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return new RegExp('^' + parts.map(esc).join('%(?:lld|ld|d|@|\\.\\d+f|f|u|llu)') + '$');
}

let missing = 0;
for (const [folder, tables] of [
  ['App', ['Resources/de.lproj/Localizable.strings', 'Resources/de.lproj/Localizable.stringsdict']],
  ['Shared', ['Resources/de.lproj/Localizable.strings', 'Resources/de.lproj/Localizable.stringsdict']],
  ['ShareExtension', ['ShareExtension/de.lproj/Localizable.strings', 'ShareExtension/de.lproj/Localizable.stringsdict']],
]) {
  const keys = [...tables.map((t) => [...keysOf(join(root, t))]).flat()];
  const seen = new Set();
  for (const file of swiftFiles(join(root, folder))) {
    const text = readFileSync(file, 'utf8');
    for (const m of text.matchAll(call)) {
      const literal = m[1];
      if (!/[A-Za-z]/.test(literal.split(interpolations).join('')) || seen.has(literal)) continue;
      seen.add(literal);
      const pattern = toPattern(literal);
      if (!keys.some((k) => pattern.test(k))) {
        missing++;
        const line = text.slice(0, m.index).split('\n').length;
        console.log(`${file.slice(root.length + 1)}:${line}: ${literal}`);
      }
    }
  }
}
console.log(`${missing} without German (placeholders such as photo.example.com may be meant)`);
