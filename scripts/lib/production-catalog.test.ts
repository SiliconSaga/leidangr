import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { parse } from 'yaml';

// Array config replaces rather than merges, so app-config.production.yaml has
// to restate the catalog list (docs/adrs/0015). Without this test an example
// added to the base file is silently absent from every deployed instance.

type Location = { type: string; target: string; rules?: unknown };

const root = join(__dirname, '..', '..');
const locationsOf = (file: string): Location[] =>
  parse(readFileSync(join(root, file), 'utf8')).catalog.locations;

// The create-app scaffold entities: development-only, dropped on purpose.
const SCAFFOLD = new Set([
  '../../examples/entities.yaml',
  '../../examples/template/template.yaml',
  '../../examples/org.yaml',
]);

const SOURCE = 'https://github.com/SiliconSaga/leidangr/blob/main/';

// What a base location becomes in the image: examples/ is copied in, the rest
// of the source tree is not and is read from GitHub.
const deployed = (loc: Location): Location => {
  if (loc.type !== 'file') return loc;
  const path = loc.target.replace(/^\.\.\/\.\.\//, '');
  return path.startsWith('examples/')
    ? { ...loc, target: `./${path}` }
    : { ...loc, type: 'url', target: `${SOURCE}${path}` };
};

describe('production catalog locations', () => {
  it('are the base locations, rebased for the image, minus the scaffold', () => {
    const expected = locationsOf('app-config.yaml')
      .filter(loc => !SCAFFOLD.has(loc.target))
      .map(deployed);
    expect(locationsOf('app-config.production.yaml')).toEqual(expected);
  });

  it('point at nothing outside the image or the network', () => {
    for (const loc of locationsOf('app-config.production.yaml')) {
      if (loc.type === 'file') {
        expect(loc.target).toMatch(/^\.\/examples\//);
      }
    }
  });
});
