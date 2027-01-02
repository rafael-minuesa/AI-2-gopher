/* Writes what the extension makes of its test pages to test/web_page/, where
   the app's converter (lib/services/web_page.dart) is tested against it.
   Run `node scripts/reading-copies.mjs` after a change to src/extract.js or
   src/core.js, then `flutter test test/web_page_test.dart`.

   Style sheets are removed first: the app's converter has none to go by, so
   both sides are given the page without them. */
import {mkdir, readdir, writeFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {capture, fixture, root} from '../test/helpers.mjs';

const target = resolve(root, '..', 'test', 'web_page');
await mkdir(target, {recursive: true});
for (const file of (await readdir(resolve(root, 'test', 'fixtures'))).sort()) {
  if (!file.endsWith('.html')) continue;
  const name = file.slice(0, -5);
  const html = (await fixture(file)).replace(/<style[\s\S]*?<\/style>/gi, '');
  const {dom, doc, core} = capture(html);
  for (const view of ['article', 'page', 'links']) {
    await writeFile(resolve(target, `${name}.${view}.txt`), core.plainText(doc, view));
  }
  await writeFile(resolve(target, `${name}.json`), JSON.stringify({
    url: doc.source.url, title: doc.source.title, byline: doc.source.byline,
    lang: doc.source.lang, dir: doc.source.dir, fallback: doc.article.fallback,
    links: doc.links, notices: doc.notices,
    article: doc.article.blocks.map(block => block.kind),
    page: doc.page.blocks.map(block => block.kind)
  }, null, 2) + '\n');
  dom.window.close();
}
