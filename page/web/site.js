(() => {
  'use strict';
  const root = document.documentElement;
  const main = document.getElementById('main');
  const footer = document.getElementById('footer');
  const desktop = document.getElementById('desktop-nav');
  const mobile = document.getElementById('mobile-nav');
  const menu = document.getElementById('menu-button');
  const theme = document.getElementById('theme');
  const language = document.getElementById('language');
  const routes = ['home', 'quest', 'features', 'architecture', 'setup', 'protocol', 'roadmap', 'community', 'download'];
  const productRoutes = ['quest', 'features', 'architecture', 'roadmap', 'community'];
  const guideRoutes = ['setup', 'protocol'];
  const labels = {
    home: 'navHome',
    quest: 'questSectionTitle',
    features: 'navFeatures',
    architecture: 'navArchitecture',
    setup: 'gettingStartedTitle',
    protocol: 'navProtocol',
    roadmap: 'navRoadmap',
    community: 'navCommunity',
    download: 'navDownload'
  };
  const productLabels = {
    quest: 'Meta Quest',
    features: 'navFeatures',
    architecture: 'navArchitecture',
    roadmap: 'navRoadmap',
    community: 'navCommunity'
  };
  const guideLabels = {
    setup: 'gettingStartedTitle',
    protocol: 'navProtocol'
  };
  const github = 'https://github.com/wilsonborba/parallax';
  const install = 'curl -fsSL https://parallax.asodya.com/install.sh | bash';
  let strings = {};
  let metadata = {
    version: '',
    deployed_at: ''
  };
  let assets = null;
  let current = route();
  const escape = value => String(value ?? '').replace(/[&<>"']/g, c => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;'
  } [c]));
  const t = key => escape(strings[key] || key);
  const deploymentTime = value => {
    const match = typeof value === 'string' && value.match(/^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2}:\d{2})\+07:00$/);
    return match ? `${match[1]} ${match[2]} ICT` : '';
  };
  const link = (r, label, attrs = '') => `<a href="/v1/${r}" ${attrs}>${label}</a>`;
  const card = (title, desc) => `<article class="card"><h2>${title}</h2><p>${desc}</p></article>`;
  const iconArrowUpRight = '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 17L17 7"/><path d="M7 7h10v10"/></svg>';
  const iconArrowRight = '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12h14"/><path d="m12 5 7 7-7 7"/></svg>';
  const groupLinks = (group, names) => group.map(r => {
    const name = names[r];
    const label = name.startsWith('nav') || name === 'gettingStartedTitle' ? t(name) : escape(name);
    return link(r, label, r === current ? 'aria-current="page"' : '');
  }).join('');

  function route() {
    let path = location.pathname.replace(/\/+$/, '');
    if (!path || path === '/v1') return 'home';
    if (path === '/v1/downloads') return 'download';
    const name = path.split('/').pop();
    return routes.includes(name) ? name : 'home';
  }

  function nav() {
    const items = [
      ['home', t('navHome')],
      ['features', t('siteProduct')],
      ['setup', t('siteGuides')],
      ['download', t('navDownload')]
    ];
    const html = items.map(([r, label]) => {
      const active = current === r || (r === 'features' && productRoutes.includes(current)) || (r === 'setup' && guideRoutes.includes(current));
      return link(r, label, active ? 'aria-current="page"' : '');
    }).join('');
    desktop.innerHTML = html;
    mobile.innerHTML = html;
    language.setAttribute('aria-label', strings.navLanguage || 'Language');
    document.querySelector('.skip-link').textContent = strings.siteSkip || 'Skip to content';
    menu.setAttribute('aria-label', mobile.hidden ? strings.siteMenuOpen : strings.siteMenuClose);
    const themeLabel = root.dataset.theme === 'light' ? strings.siteThemeDark : strings.siteThemeLight;
    theme.setAttribute('aria-label', themeLabel);
    theme.title = themeLabel;
  }

  function heading(title, subtitle, eyebrow) {
    return `<div class="page-heading">
      ${eyebrow ? `<p class="eyebrow">${eyebrow}</p>` : ''}
      <h1>${title}</h1>
      ${subtitle ? `<p>${subtitle}</p>` : ''}
    </div>`;
  }

  function subnav(group, names, label) {
    return `<nav class="subnav" aria-label="${label}">${groupLinks(group, names)}</nav>`;
  }

  function home() {
    const highlights = [
      ['siteHighlight1', 'siteHighlight1Desc', 'quest'],
      ['siteHighlight2', 'siteHighlight2Desc', 'setup'],
      ['siteHighlight3', 'siteHighlight3Desc', 'community'],
    ].map(([title, description, target]) => `
      <article class="highlight">
        <h2>${t(title)}</h2>
        <p>${t(description)}</p>
        ${link(target, `${t('siteMore')} ${iconArrowUpRight}`)}
      </article>`).join('');
    return `<div class="home grid">
      <section class="hero-copy">
        <h1>${t('siteHeroLine1')} <em>${t('siteHeroLine2')}</em></h1>
        <p>${t('siteHeroIntro')}</p>
        <div class="actions">
          ${link('download#install', `${t('siteHeroCta')} ${iconArrowUpRight}`, 'class="button primary"')}
        </div>
      </section>
      <div class="hero-visual">
        <img src="/assets/quest/quest_3s_headset.webp" alt="${t('siteQuestAlt')}">
        <div class="visual-caption">Meta Quest 3 / 3S</div>
      </div>
      <section class="home-highlights" aria-label="${t('siteExplore')}">${highlights}</section>
    </div>`;
  }

  function product() {
    const featureCards = ['featUdp', 'featPairing', 'featProtocol', 'featHostUi', 'featAndroidClient']
      .map(key => card(t(key + 'Title'), t(key + 'Desc'))).join('');
    const architectureCards = ['archX11', 'archEncode', 'archUdpStream', 'archAndroid', 'archQr', 'archTcp']
      .map(key => card(t(key + 'Title'), t(key + 'Tooltip'))).join('');
    const roadmapCards = [1, 2, 3, 4]
      .map(n => card(t(`roadmapItem${n}Title`), t(`roadmapItem${n}Desc`))).join('');
    const communityCards = [
      card(t('communityItem1'), t('communityDescription')),
      card(t('communityItem2'), `<a href="${github}/tree/main/proto">${t('navProtocol')} ${iconArrowUpRight}</a>`),
      card(t('communityItem3'), `<a href="${github}">GitHub ${iconArrowUpRight}</a>`),
    ].join('');
    const content = {
      features: [t('featuresTitle'), t('featuresSubtitle'), featureCards],
      quest: [t('questSectionTitle'), t('questSectionSubtitle'), [
        card(t('siteHighlight1'), t('siteHighlight1Desc')),
        card(t('siteHighlight2'), t('siteHighlight2Desc')),
        card(t('questCard3Title'), t('questCard3Desc')),
      ].join('')],
      architecture: [t('architectureTitle'), t('architectureSubtitle'), architectureCards],
      roadmap: [t('roadmapTitle'), t('roadmapSubtitle'), roadmapCards],
      community: [t('communityTitle'), t('communityDescription'), communityCards],
    }[current];
    return `<div class="content grid">
      ${heading(content[0], content[1], t('siteProduct'))}
      ${subnav(productRoutes, productLabels, t('siteProductPages'))}
      <div class="content-body"><div class="cards">${content[2]}</div></div>
    </div>`;
  }

  function guides() {
    const isSetup = current === 'setup';
    const body = isSetup ? `
      <article class="article">
        <h2>${t('navDownload')}</h2>
        <p>${t('siteSetupDownloads')}</p>
        <p>${link('download', `${t('navDownload')} ${iconArrowRight}`, 'class="button"')}</p>
        <p>${link('download#install', `${t('siteTerminalLink')} ${iconArrowRight}`)}</p>
        <h2>${t('siteConnect')}</h2><p>${t('siteConnectDesc')}</p>
        <h2>${t('siteSecurity')}</h2><p>${t('siteSecurityDesc')}</p>
      </article>` : `
      <article class="article">
        <ul>${[1, 2, 3, 4, 5].map(n => `<li>${t(`protocolHighlight${n}`)}</li>`).join('')}</ul>
        <h2>${t('protocolPayloadNotesTitle')}</h2>
        <p>${t('protocolNote1')}</p><p>${t('protocolNote2')}</p>
        <p><a href="${github}/tree/main/proto">${t('communityItem2')} ${iconArrowUpRight}</a></p>
      </article>`;
    return `<div class="content grid">
      ${heading(t(isSetup ? 'gettingStartedTitle' : 'protocolTitle'),
        t(isSetup ? 'gettingStartedSubtitle' : 'protocolSubtitle'), t('siteGuides'))}
      ${subnav(guideRoutes, guideLabels, t('siteGuidePages'))}
      <div class="content-body">${body}</div>
    </div>`;
  }

  function downloads() {
    const version = encodeURIComponent(assets?.native_version || '');
    const release = `${github}/releases/download/v${version}`;
    const entries = [
      ['siteReceiver', 'sitePlatformQuest', assets?.quest_apk, 'siteGetApk', 'apk'],
      ['siteHost', 'sitePlatformLinux', assets?.linux_deb, 'siteGetDeb', 'linux'],
      ['siteHost', 'sitePlatformMacArm', assets?.macos_arm64_archive, 'siteGetMacArm', 'mac-arm'],
      ['siteHost', 'sitePlatformMacIntel', assets?.macos_x86_64_archive, 'siteGetMacIntel', 'mac-intel'],
      ['siteHost', 'siteWindows', null, 'siteUnavailable', 'windows'],
    ];
    const cards = entries.map(([kind, label, file, action, platform]) => `
      <article class="card">
        <p class="eyebrow">${t(kind)}</p>
        <h2>${t(label)}</h2>
        <p class="download-description">${platform === 'mac-arm' ? t('siteMacArmNote') :
          platform === 'mac-intel' ? t('siteMacIntelNote') :
          platform === 'windows' ? t('siteWindowsNote') : `${t('siteRelease')} ${escape(assets?.native_version || '')}`}</p>
        ${file ? `<a class="button primary" href="${release}/${escape(file)}">
          ${t(action)} ${iconArrowUpRight}
        </a>` : `<span class="unavailable">${t('siteUnavailable')}</span>`}
      </article>`).join('');
    return `<div class="content grid">
      ${heading(t('navDownload'), t('siteDownloadIntro'), '')}
      <div class="content-body">
        <div class="download-list">${cards}</div>
        <section class="linux-install" id="install">
          <h2>${t('siteInstallTerminal')}</h2>
          <p>${t('siteInstallHostSystems')}</p>
          <pre class="code"><code>${escape(install)}</code></pre>
          <button class="button copy" data-copy="install">${t('siteCopy')}</button>
        </section>
      </div>
    </div>`;
  }

  function render() {
    document.documentElement.lang = language.value;
    nav();
    main.innerHTML = current === 'home' ? home() : productRoutes.includes(current) ? product() :
      guideRoutes.includes(current) ? guides() : downloads();
    document.title = current === 'home' ? strings.siteMetaTitle : `${strings[labels[current]] || 'Parallax'} — Parallax`;
    for (const selector of ['meta[name="description"]', 'meta[property="og:description"]', 'meta[name="twitter:description"]']) {
      document.querySelector(selector).content = strings.siteMetaDesc;
    }
    for (const selector of ['meta[property="og:title"]', 'meta[name="twitter:title"]']) {
      document.querySelector(selector).content = strings.siteMetaTitle;
    }
    const deployed = deploymentTime(metadata.deployed_at);
    footer.innerHTML = `<div class="grid"><div class="footer-inner">
      <div><div class="footer-brand">PARALLAX</div><p class="footer-note">${t('siteBuiltBy')}</p></div>
      <nav class="footer-links" aria-label="${t('siteAllPages')}">
        ${routes.map(r => link(r, t(labels[r]))).join('')}
      </nav>
      <div class="footer-meta">
        ${metadata.version && deployed ? `<div><span class="footer-version">v${escape(metadata.version)}</span> · <span class="footer-deployed">${escape(deployed)}</span></div>` : ''}
        <div>${t('footerCopyright')}</div>
      </div>
    </div></div>`;
  }
  async function setLanguage(lang) {
    if (!['en', 'pt', 'th'].includes(lang)) lang = 'en';
    try {
      strings = await fetch(`/locales/${lang}.json`).then(r => {
        if (!r.ok) throw new Error('locale');
        return r.json();
      });
    } catch (_) {
      if (lang !== 'en') return setLanguage('en');
      return;
    }
    language.value = lang;
    try {
      localStorage.setItem('parallax-language', lang);
    } catch (_) {}
    render();
    if (location.hash === '#install') document.getElementById('install')?.scrollIntoView();
  }

  function setTheme(value) {
    root.dataset.theme = value;
    try {
      localStorage.setItem('parallax-theme', value);
    } catch (_) {}
    nav();
  }
  let savedLanguage, savedTheme;
  const oldPreference = key => {
    const value = localStorage.getItem(key);
    if (!value) return null;
    try {
      return JSON.parse(value);
    } catch (_) {
      return value;
    }
  };
  try {
    savedLanguage = localStorage.getItem('parallax-language') || oldPreference('flutter.parallax_locale');
    savedTheme = localStorage.getItem('parallax-theme') || oldPreference('flutter.parallax_theme_mode');
    if (savedLanguage) savedLanguage = savedLanguage.slice(0, 2);
  } catch (_) {}
  root.dataset.theme = savedTheme === 'light' || savedTheme === 'dark' ? savedTheme : 'dark';
  language.addEventListener('change', () => setLanguage(language.value));
  theme.addEventListener('click', () => setTheme(root.dataset.theme === 'light' ? 'dark' : 'light'));
  menu.addEventListener('click', () => {
    mobile.hidden = !mobile.hidden;
    menu.setAttribute('aria-expanded', String(!mobile.hidden));
    menu.setAttribute('aria-label', mobile.hidden ? strings.siteMenuOpen : strings.siteMenuClose);
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !mobile.hidden) {
      mobile.hidden = true;
      menu.setAttribute('aria-expanded', 'false');
      menu.setAttribute('aria-label', strings.siteMenuOpen);
      menu.focus();
    }
  });
  window.addEventListener('resize', () => {
    if (matchMedia('(min-width: 761px)').matches && !mobile.hidden) {
      mobile.hidden = true;
      menu.setAttribute('aria-expanded', 'false');
      menu.setAttribute('aria-label', strings.siteMenuOpen);
    }
  });
  document.addEventListener('click', async event => {
    const button = event.target.closest('button[data-copy]');
    if (button) {
      try {
        await navigator.clipboard.writeText(install);
        button.textContent = strings.siteCopied;
      } catch (_) {
        /* The command remains selectable if clipboard access is denied. */ }
      return;
    }
    const anchor = event.target.closest('a');
    if (!anchor || event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || anchor.target || anchor.origin !== location.origin || !anchor.pathname.startsWith('/v1/')) return;
    event.preventDefault();
    history.pushState({}, '', anchor.pathname + anchor.search + anchor.hash);
    current = route();
    mobile.hidden = true;
    menu.setAttribute('aria-expanded', 'false');
    render();
    if (location.hash === '#install') document.getElementById('install')?.scrollIntoView();
    else window.scrollTo(0, 0);
    main.focus({
      preventScroll: true
    });
  });
  window.addEventListener('popstate', () => {
    current = route();
    mobile.hidden = true;
    menu.setAttribute('aria-expanded', 'false');
    render();
    window.scrollTo(0, 0);
  });
  if ('serviceWorker' in navigator) navigator.serviceWorker.getRegistrations().then(registrations => registrations.filter(r => r.active?.scriptURL.endsWith('/flutter_service_worker.js')).forEach(r => r.unregister())).catch(() => {});
  fetch('/release-assets.json').then(r => {
    if (!r.ok) throw new Error('manifest');
    return r.json();
  }).then(data => {
    assets = data;
    if (Object.keys(strings).length) render();
  }).catch(() => {});
  fetch('/version.json').then(r => r.ok ? r.json() : metadata).then(data => {
    metadata = data;
    if (Object.keys(strings).length) render();
  }).catch(() => {});
  setLanguage(savedLanguage || 'en');
})();
