// Remove Service Workers antigos e caches do Flutter que poderiam reter versão/orientação antiga
(function () {
  try {
    if ('caches' in window) {
      caches.keys().then(function (names) {
        names
          .filter(function (name) {
            return name.indexOf('flutter-') === 0 || name.indexOf('workbox-') === 0;
          })
          .forEach(function (name) {
            caches.delete(name);
          });
      }).catch(function () {});
    }
    if ('serviceWorker' in navigator) {
      var hadController = !!navigator.serviceWorker.controller;
      navigator.serviceWorker.getRegistrations().then(function (registrations) {
        if (!registrations || registrations.length === 0) return;
        Promise.all(registrations.map(function (reg) {
          return reg.unregister();
        })).then(function (results) {
          var anyUnregistered = results.some(Boolean);
          if ((hadController || anyUnregistered) && !sessionStorage.getItem('pmach_sw_cleared_v2')) {
            sessionStorage.setItem('pmach_sw_cleared_v2', '1');
            window.location.reload();
          }
        }).catch(function () {});
      }).catch(function () {});
    }
  } catch (_) {}
})();

// Libera a rotação para retrato e paisagem caso o navegador tenha bloqueio anterior
try {
  if (window.screen && window.screen.orientation && typeof window.screen.orientation.unlock === 'function') {
    window.screen.orientation.unlock();
  }
} catch (_) {}

// Detecta se o app está aberto já instalado como aplicativo standalone
window.isRunningStandalone = function () {
  try {
    var standaloneMatch = window.matchMedia && window.matchMedia('(display-mode: standalone)').matches;
    return Boolean(standaloneMatch || window.navigator.standalone === true);
  } catch (_) {
    return false;
  }
};

// Solicita orientação ao navegador (quando suportado pelo contexto)
window.requestBrowserOrientation = function (mode) {
  try {
    if (!window.screen || !window.screen.orientation) return;
    if (mode === 'any') {
      if (typeof window.screen.orientation.unlock === 'function') {
        window.screen.orientation.unlock();
      }
    } else if (typeof window.screen.orientation.lock === 'function') {
      var lockPromise = window.screen.orientation.lock(mode);
      if (lockPromise && typeof lockPromise.catch === 'function') {
        lockPromise.catch(function () {});
      }
    }
  } catch (_) {}
};

// Gerenciador do evento nativo de instalação do PWA (beforeinstallprompt)
window.pwaInstallPrompt = null;
window.addEventListener('beforeinstallprompt', function (event) {
  event.preventDefault();
  window.pwaInstallPrompt = event;
  window.dispatchEvent(new Event('pwa-prompt-ready'));
});

window.addEventListener('appinstalled', function () {
  window.pwaInstallPrompt = null;
});

// Função utilitária para acionar o prompt nativo de instalação
window.promptPwaInstallation = function () {
  if (window.pwaInstallPrompt) {
    try {
      window.pwaInstallPrompt.prompt();
      window.pwaInstallPrompt.userChoice.then(function () {
        window.pwaInstallPrompt = null;
      });
      return true;
    } catch (_) {
      return false;
    }
  }
  return false;
};

// WEB-06: Remove parâmetro ?token= da barra de endereço via history.replaceState
window.clearUrlTokenFromAddressBar = function () {
  try {
    if (!window.history || typeof window.history.replaceState !== 'function') return;
    var url = new URL(window.location.href);
    var changed = false;
    if (url.searchParams.has('token')) {
      url.searchParams.delete('token');
      changed = true;
    }
    if (url.hash && url.hash.indexOf('token=') !== -1) {
      var hashParts = url.hash.split('?');
      if (hashParts.length > 1) {
        var hp = new URLSearchParams(hashParts[1]);
        if (hp.has('token')) {
          hp.delete('token');
          var rest = hp.toString();
          url.hash = rest ? (hashParts[0] + '?' + rest) : hashParts[0];
          changed = true;
        }
      }
    }
    if (changed) {
      window.history.replaceState(null, '', url.pathname + url.search + url.hash);
    }
  } catch (_) {}
};

// WEB-06: Aplica meta tag noindex em rotas públicas com token
window.applyNoIndexMetaTag = function () {
  try {
    if (!document || !document.head) return;
    var existing = document.querySelector('meta[name="robots"]');
    if (!existing) {
      existing = document.createElement('meta');
      existing.setAttribute('name', 'robots');
      document.head.appendChild(existing);
    }
    existing.setAttribute('content', 'noindex, nofollow');
  } catch (_) {}
};

// Limpa parâmetros ?code= e ?recovery= da barra de endereço após recuperação de senha
window.clearAuthParamsFromAddressBar = function () {
  try {
    if (!window.history || typeof window.history.replaceState !== 'function') return;
    var url = new URL(window.location.href);
    var changed = false;
    ['code', 'recovery', 'type'].forEach(function (param) {
      if (url.searchParams.has(param)) {
        url.searchParams.delete(param);
        changed = true;
      }
    });
    if (changed) {
      window.history.replaceState(null, '', url.pathname + url.search + url.hash);
    }
  } catch (_) {}
};
