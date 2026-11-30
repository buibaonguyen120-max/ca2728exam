// Runs the Word importer that is inside index.html on .docx files and prints what it recognised.
// usage: node tools/docx-check.js [file.docx …]      (default: every .docx in exams/)
//        node tools/docx-check.js file.docx --json out.json   (write the exam JSON the Import page would send)
const fs = require('fs'), path = require('path');
const root = path.join(__dirname, '..'), html = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
const m = html.match(/<script id="docx-js">([\s\S]*?)<\/script>/);
if (!m) { console.error('index.html has no <script id="docx-js"> block'); process.exit(1); }
const DX = new Function('$', 'impErr', 'impRead', 'esc', m[1] + '\nreturn DX;')(() => null, () => {}, () => {}, s => s);
const args = process.argv.slice(2), jo = args.indexOf('--json'), out = jo >= 0 ? args.splice(jo, 2)[1] : null;
const files = args.length ? args : fs.readdirSync(path.join(root, 'exams')).filter(f => /\.docx$/i.test(f)).map(f => path.join(root, 'exams', f));
(async () => {
  for (const f of files) {
    const L = await DX.read(fs.readFileSync(f), DX.inflate), r = DX.parse(L, path.basename(f));
    console.log('\n=== ' + path.basename(f) + '\nTitle: ' + r.exam.title);
    for (const P of r.exam.parts) {
      console.log(P.title);
      for (const S of P.sections) console.log('  ' + S.title.padEnd(26) + S.questions.map(q => q.type + ' ' + q.title + (q.key ? '' : ' (NO ANSWER)')).join(', ').slice(0, 160));
    }
    console.log('Questions: ' + r.report.questions + ', missing answers: ' + (r.report.missingKeys.join(', ') || 'none'));
    r.warnings.forEach(w => console.log('  ! ' + w));
    if (out) fs.writeFileSync(out, JSON.stringify(r.exam, null, 1));
  }
})().catch(e => { console.error(e); process.exit(1); });
