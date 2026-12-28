const fs = require('fs');
const path = require('path');

const repoRoot = path.resolve(__dirname, '..', '..', '..');
const extRoot = path.resolve(__dirname, '..');
const assets = [
  ['schemas/chiib.schema.json', 'chiib.schema.json'],
  ['luau/chiib.d.luau', 'chiib.d.luau'],
  ['LICENSE', 'LICENSE'],
];
for (const [src, dst] of assets) {
  fs.copyFileSync(path.join(repoRoot, src), path.join(extRoot, dst));
}
