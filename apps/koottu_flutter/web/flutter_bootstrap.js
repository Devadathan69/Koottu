{{flutter_js}}
{{flutter_build_config}}
_flutter.loader.load();
if ('serviceWorker' in navigator) {
  const shellVersion = {{flutter_service_worker_version}};
  navigator.serviceWorker.register('koottu-offline.js?v=' + encodeURIComponent(shellVersion), {scope: './'})
    .catch(() => { /* The online app still works when storage is restricted. */ });
}

