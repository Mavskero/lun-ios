import WebKit

// Floating ads (飘窗): the boxes a page pins over itself, fixed to a corner or
// drifting across it, that hold another site's banner or a frame of ad
// network. The lists (Shield.swift, Sources/Blocklists) know the ad networks
// and the classes the big sites use; a small site's own float, named nothing
// a list knows, is caught here by what it is rather than by what it is called.
//
// Conservative on purpose. A box is hidden only when it floats (fixed, sticky,
// or an absolutely placed child of body stacked high) AND what it holds is an
// ad's: a frame from another site, or a link to another site whose picture
// fills much of the box, or another site's animated GIF. A site's own bars,
// back-to-top buttons, menus, players with controls and anything with a field
// to type in stay; so do sign-in, captcha and payment frames.
//
// Runs in an isolated world: the page can't see it or undo it.

enum FloatingAds {
    static let key = "shield.floating"

    @MainActor static var on: Bool {
        get { Store.settings.object(forKey: key) as? Bool ?? true }
        set { Store.settings.set(newValue, forKey: key) }
    }

    @MainActor static let script = WKUserScript(
        source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: PageShield.world
    )

    private static let source = """
    (() => {
      if (window.__lunFloating) return;
      window.__lunFloating = true;
      const twoPart = /^(com|net|org|gov|edu|co|ac|or|ne|go)$/;
      const site = name => {
        const parts = name.toLowerCase().split('.').filter(Boolean);
        if (parts.length > 2 && twoPart.test(parts[parts.length - 2])) return parts.slice(-3).join('.');
        return parts.slice(-2).join('.');
      };
      const mine = site(location.hostname);
      const foreign = address => {
        try {
          const url = new URL(address, location.href);
          return /^https?:$/.test(url.protocol) && site(url.hostname) !== mine;
        } catch { return false; }
      };
      const trusted = /captcha|turnstile|challenges\\.cloudflare|stripe|paypal|alipay|appleid|accounts\\.google|login|signin|auth|pay\\./i;
      const area = rect => Math.max(0, rect.width) * Math.max(0, rect.height);
      const hide = element => {
        element.style.setProperty('display', 'none', 'important');
        element.setAttribute('data-lun-floating', '');
      };
      const floats = element => {
        const style = getComputedStyle(element);
        if (style.display === 'none' || style.visibility === 'hidden') return false;
        if (style.position === 'fixed' || style.position === 'sticky') return true;
        return style.position === 'absolute' && element.parentElement === document.body
          && (parseInt(style.zIndex, 10) || 0) >= 100;
      };
      const kept = element => element.matches('nav, header, [role=navigation], dialog, [aria-modal=true]')
        || element.querySelector('input:not([type=hidden]), textarea, select, [contenteditable=""], [contenteditable=true], video[controls], form');
      const adLike = element => {
        const box = element.getBoundingClientRect();
        if (box.width < 30 || box.height < 24) return false;
        // Covering nearly the whole screen: a page's own overlay or menu, left to the lists.
        if (box.width > innerWidth * 0.98 && box.height > innerHeight * 0.9) return false;
        for (const frame of element.querySelectorAll('iframe')) {
          const src = frame.getAttribute('src') || '';
          if (trusted.test(src) || trusted.test(frame.title || '')) return false;
          if (!src || src === 'about:blank' || foreign(src)) {
            if (area(frame.getBoundingClientRect()) >= area(box) * 0.25) return true;
          }
        }
        for (const link of element.querySelectorAll('a[href]')) {
          if (!foreign(link.href)) continue;
          const media = link.querySelector('img, picture, canvas, video, svg');
          const target = media || (getComputedStyle(link).backgroundImage !== 'none' ? link : null);
          if (target && area(target.getBoundingClientRect()) >= area(box) * 0.3) return true;
        }
        for (const image of element.querySelectorAll('img')) {
          const src = image.currentSrc || image.src || '';
          if (/\\.gif(\\?|#|$)/i.test(src) && foreign(src) && area(image.getBoundingClientRect()) >= area(box) * 0.3) {
            return true;
          }
        }
        return false;
      };
      const seen = new WeakSet();
      const check = element => {
        if (!(element instanceof HTMLElement) || element === document.body || element === document.documentElement) return;
        if (element.hasAttribute('data-lun-floating')) return;
        if (!floats(element) || kept(element)) return;
        if (adLike(element)) hide(element);
      };
      // Floating boxes sit near the top of the tree: body's children and a
      // couple of levels below, which keeps a pass cheap on a long page.
      const pass = () => {
        if (!document.body) return;
        const shallow = document.body.querySelectorAll(':scope > *, :scope > * > *, :scope > * > * > *');
        for (const element of shallow) { try { check(element); } catch {} }
      };
      let queued = false;
      const later = () => {
        if (queued) return;
        queued = true;
        setTimeout(() => { queued = false; pass(); }, 400);
      };
      pass();
      // New boxes only: a drifting float restyles itself every frame, and
      // watching styles would run a pass just as often.
      new MutationObserver(later).observe(document.documentElement, { childList: true, subtree: true });
      // Floats that wait for a scroll or a timer before they show.
      [1000, 3000, 6000].forEach(delay => setTimeout(pass, delay));
      addEventListener('load', later, { once: true });
      addEventListener('scroll', later, { passive: true });
    })();
    """
}
