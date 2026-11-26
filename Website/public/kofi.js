// Ko-fi floating widget. The footer link stays available if the CDN is blocked.
const data = document.getElementById('site-i18n');
if (data) {
  const { kofi } = JSON.parse(data.textContent);
  const load = () => {
    const script = document.createElement('script');
    script.src = 'https://storage.ko-fi.com/cdn/scripts/overlay-widget.js';
    script.async = true;
    script.addEventListener('load', () => {
      if (!window.kofiWidgetOverlay) return;
      window.kofiWidgetOverlay.draw(kofi.handle, {
        type: 'floating-chat',
        'floating-chat.donateButton.text': kofi.label,
        'floating-chat.donateButton.background-color': kofi.background,
        'floating-chat.donateButton.text-color': kofi.textColor,
      });
    }, { once: true });
    document.head.append(script);
  };
  if ('requestIdleCallback' in window) window.requestIdleCallback(load, { timeout: 2500 });
  else window.setTimeout(load, 0);
}
