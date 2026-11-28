// Experiment S2b: does an Electron app started with TZ in its environment use that zone
// in the main process (Node) and in a renderer (Chromium)?
//
// Usage: Electron.app --args <this directory> <verify page URL>
// The main process sends one beacon with the zone it sees; the renderer loads the verify
// page, which posts its own result. Both go to the loopback beacon server only.
const { app, BrowserWindow } = require('electron');

const pageURL = process.argv.find((a) => /^http:\/\/127\.0\.0\.1:\d+\//.test(a));

function mainZone() {
  return {
    zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    offsetMinutes: new Date().getTimezoneOffset(),
    tzEnv: process.env.TZ || null,
  };
}

app.whenReady().then(async () => {
  if (!pageURL) {
    console.error('no verify page URL given');
    app.exit(2);
    return;
  }
  const url = new URL(pageURL);
  const base = url.origin + url.pathname.replace(/[^/]*$/, '');
  const run = url.searchParams.get('run') || '';
  const seen = mainZone();
  const name = `electron-main|${seen.zone}|${seen.offsetMinutes}|${seen.tzEnv}`;
  try {
    await fetch(`${base}t/${encodeURIComponent(name)}?run=${encodeURIComponent(run)}`);
  } catch (error) {
    console.error('beacon failed', error);
  }
  const window = new BrowserWindow({ show: false, webPreferences: { sandbox: true } });
  window.webContents.on('console-message', (_event, _level, message) => console.log('renderer:', message));
  await window.loadURL(pageURL);
  // The page posts its result by itself; give it time, then quit.
  setTimeout(() => app.quit(), 25000);
});

app.on('window-all-closed', () => app.quit());
