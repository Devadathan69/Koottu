/* Only public application assets enter this cache. Authenticated calls stay online. */
const cacheName = 'koottu-shell-' + new URL(self.location.href).searchParams.get('v');
const scopeUrl = self.registration.scope;
const staticFiles = [
  './', 'index.html', 'flutter_bootstrap.js', 'main.dart.js', 'device_voice.js',
  'manifest.json', 'drift_worker.js', 'sqlite3.wasm',
  'assets/FontManifest.json', 'assets/AssetManifest.bin.json', 'assets/fonts/MaterialIcons-Regular.otf',
  'assets/packages/cupertino_icons/assets/CupertinoIcons.ttf',
  'assets/assets/mark.webp', 'assets/assets/community.webp', 'assets/assets/backwaters.webp',
  ...['welcome','assisted','bag','landscape'].map(name => 'assets/assets/'+name+'_v2.png'),
  ...['-Regular','-Bold','Malayalam','Devanagari','Tamil','Kannada','Telugu'].map(name => 'assets/assets/fonts/NotoSans'+name+'.ttf'),
  ...['en','ml','hi','ta','kn','te'].map(code => 'assets/lib/l10n/app_'+code+'.arb'),
  ...['', 'chromium/'].flatMap(dir => ['canvaskit.js', 'canvaskit.wasm'].map(file => 'canvaskit/'+dir+file))
];
async function installShell() {
  const cache = await caches.open(cacheName);
  // Revalidate reused URLs, including locales and the tree-shaken icon
  // font. Unchanged large assets can still use a conditional response.
  const files = staticFiles.map(file => new Request(new URL(file, scopeUrl), {cache: 'no-cache'}));
  try {
    await cache.addAll(files);
  } catch (error) {
    // Cache.addAll rejects the whole install if a single request drops.
    // Retry that atomic operation once, keeping the last working shell
    // active if installation still fails or the device is out of space.
    if (error.name !== 'TypeError' && error.name !== 'NetworkError') throw error;
    await new Promise(resolve => setTimeout(resolve, 750));
    await cache.addAll(files);
  }
  await self.skipWaiting();
}
self.addEventListener('install', event => event.waitUntil(installShell()));
self.addEventListener('activate', event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => k.startsWith('koottu-shell-') && k !== cacheName).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', event => {
  const request = event.request;
  if (request.method !== 'GET' || !request.url.startsWith(scopeUrl) || request.headers.has('Authorization')) return;
  // Chromium includes the Flutter route fragment on navigations. Only the
  // public file path belongs in the shell cache, never a route or invite code.
  const file = request.url.slice(scopeUrl.length).split(/[?#]/, 1)[0];
  if (file && !staticFiles.includes(file) && !/^(assets|canvaskit|icons)\//.test(file)) return;
  event.respondWith((async () => {
    const cache = await caches.open(cacheName);
    const key = new URL(file || 'index.html', scopeUrl).href;
    const cached = await cache.match(key);
    // Only the entry pages and bootstrap discover a new version online.
    // Keep main.dart.js, its fonts and dictionaries from one installation.
    const refresh = ['', 'index.html', 'flutter_bootstrap.js'].includes(file);
    if (cached && !refresh) return cached;
    let response;
    try { response = await fetch(request, refresh ? { cache: 'no-cache' } : undefined); }
    catch (error) { if (cached) return cached; throw error; }
    if (!response.ok && cached) return cached;
    // An interrupted upgrade must also retain the old offline bootstrap.
    if (response.ok && !refresh) await cache.put(key, response.clone());
    return response;
  })());
});

