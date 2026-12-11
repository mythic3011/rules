import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const SITE_DIR = path.resolve('web/site');

test('web/site HTML files do not use dangerous innerHTML string interpolation', () => {
  const htmlFiles = fs.readdirSync(SITE_DIR).filter(file => file.endsWith('.html'));

  for (const file of htmlFiles) {
    const fullPath = path.join(SITE_DIR, file);
    const content = fs.readFileSync(fullPath, 'utf8');

    // Assert innerHTML is not used for dynamic string template or concatenation assignment
    assert.doesNotMatch(
      content,
      /\.innerHTML\s*=/,
      `File ${file} contains innerHTML assignment which can introduce XSS risks.`
    );
  }
});

test('web/site report page sanitizes dynamic URL schemes before setting href', () => {
  const htmlContent = fs.readFileSync(path.join(SITE_DIR, 'report.html'), 'utf8');
  let jsContent = '';
  const assetsDir = path.join(SITE_DIR, 'assets');
  if (fs.existsSync(assetsDir)) {
    jsContent = fs
      .readdirSync(assetsDir)
      .filter((f) => f.endsWith('.js'))
      .map((f) => fs.readFileSync(path.join(assetsDir, f), 'utf8'))
      .join('\n');
  }
  const content = htmlContent + '\n' + jsContent;

  assert.match(
    content,
    /safeUrl\s*\(/,
    'report page should use a URL scheme sanitizer for dynamic upstream links.'
  );

  assert.match(
    content,
    /\/\^https\?:\\\/\\\//i,
    'report page URL sanitizer should require http:// or https:// schemes.'
  );
});

test('web/site report page sets rel="noopener noreferrer" and target="_blank" on dynamic links', () => {
  const jsContent = fs.readFileSync(path.join(SITE_DIR, 'assets', 'report.js'), 'utf8');

  assert.match(
    jsContent,
    /link\.rel\s*=\s*['"]noopener noreferrer['"]/,
    'report page should set rel="noopener noreferrer" on dynamic upstream links.'
  );

  assert.match(
    jsContent,
    /link\.target\s*=\s*['"]_blank['"]/,
    'report page should set target="_blank" on dynamic upstream links.'
  );
});

test('web/site HTML files include Pico CSS framework', () => {
  const htmlFiles = fs.readdirSync(SITE_DIR).filter(file => file.endsWith('.html'));

  for (const file of htmlFiles) {
    const fullPath = path.join(SITE_DIR, file);
    const content = fs.readFileSync(fullPath, 'utf8');

    assert.match(
      content,
      /pico(?:\.min)?\.css/,
      `File ${file} should reference the Pico CSS framework stylesheet.`
    );
  }
});

test('web/site common helpers sanitize relative asset paths and validate CIDRs strictly', async () => {
  const commonPath: string = '../web/site/assets/common.js';
  const { safeRelativeAssetPath, parseCidrLine, safeUrl } = (await import(commonPath)) as {
    safeRelativeAssetPath: (assetPath: unknown) => string | null;
    parseCidrLine: (line: unknown) => string | null;
    safeUrl: (url: unknown) => string | null;
  };

  assert.equal(safeRelativeAssetPath('dns/adblock.hosts.txt'), './dns/adblock.hosts.txt');
  assert.equal(safeRelativeAssetPath('./rule/Clash/OpenAI.yaml'), './rule/Clash/OpenAI.yaml');
  assert.equal(safeRelativeAssetPath('../secret.txt'), null);
  assert.equal(safeRelativeAssetPath('javascript:alert(1)'), null);
  assert.equal(safeRelativeAssetPath('/abs/path.txt'), null);

  assert.equal(parseCidrLine('- IP-CIDR,1.2.3.0/24,no-resolve'), '1.2.3.0/24');
  assert.equal(parseCidrLine('- IP-CIDR,1.2.3.4/249'), null);
  assert.equal(parseCidrLine('- IP-CIDR,999.2.3.0/24'), null);

  assert.equal(safeUrl('https://example.com/a?b=1'), 'https://example.com/a?b=1');
  assert.equal(safeUrl('javascript:alert(1)'), null);
  assert.equal(safeUrl('http://[invalid'), null);
});
