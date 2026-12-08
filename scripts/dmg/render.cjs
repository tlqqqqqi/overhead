// Renders background.html to background.png (1x) and background@2x.png with headless Chrome.
const puppeteer = require(process.env.PUPPETEER || 'puppeteer');
(async () => {
  const b = await puppeteer.launch({ headless: true });
  for (const [scale, name] of [[1, 'background.png'], [2, 'background@2x.png']]) {
    const p = await b.newPage();
    await p.setViewport({ width: 660, height: 400, deviceScaleFactor: scale });
    await p.goto('file://' + __dirname + '/background.html');
    await p.screenshot({ path: __dirname + '/' + name });
  }
  await b.close();
})();
