{{flutter_js}}
{{flutter_build_config}}
async function prepareShell() {
  if (!('serviceWorker' in navigator)) return;
  const workers = navigator.serviceWorker;
  const shellVersion = {{flutter_service_worker_version}};
  const url = new URL('koottu-offline.js?v=' + encodeURIComponent(shellVersion), document.baseURI);
  const current = workers.controller;
  const registration = workers.register(url.href, {scope: './', updateViaCache: 'none'});
  // A fresh install has no stale assets. Don't delay first launch or a
  // normal restart while the browser checks for an updated worker.
  if (!current || current.scriptURL === url.href) {
    registration.catch(() => {});
    return;
  }

  // A worker from an older build can serve its old translations and its
  // subset of Material Icons to the new main.dart.js. On upgrade, wait for
  // the matching shell to control this page before starting Flutter.
  const progress = document.getElementById('koottu-update');
  if (progress) progress.hidden = false;
  await new Promise(resolve => {
    function finish() {
      clearTimeout(limit);
      workers.removeEventListener('controllerchange', changed);
      if (progress) progress.hidden = true;
      resolve();
    }
    function changed() {
      if (workers.controller?.scriptURL === url.href) finish();
    }
    // Keep the last installed shell usable on slow or interrupted updates.
    const limit = setTimeout(finish, 8000);
    workers.addEventListener('controllerchange', changed);
    registration.catch(finish);
    changed();
  });
}
prepareShell().catch(() => {}).then(() => _flutter.loader.load());

