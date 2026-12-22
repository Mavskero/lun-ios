import SwiftUI
import WebKit

// Dark pages for sites that have no dark look of their own. The Mac's Dusk,
// as it is: keep the two the same, apart from how the page is wired in.
//
// A site that answers prefers-color-scheme already goes dark with the app,
// since a web view takes the window's appearance, so this is only for the
// ones that stay white. WebKit has no switch for it: Chromium darkens as it
// paints, and the paint-time filter Mail uses (-apple-color-filter) isn't
// parsed in a web view. So a page is darkened in its own colours: each rule
// of its that sets one gets a dark twin (DuskColours.swift), and pictures
// are never touched. The twins take a moment to make, and until they are
// ready the page is turned over with a CSS filter on its root and the
// pictures on it are turned back. A page whose styles never settle would
// cost more twins than it is worth, and is left to the filter once it has
// used its budget.
//
// Whether a site needs it is measured, never read off what the site says:
// plenty declare `color-scheme: light dark` and only mean their form
// controls, and plenty more keep a dark theme behind a setting of their own.
// The page's colours are sampled across the screen as it is first drawn,
// and again whenever it changes its theme; a site already dark is left
// alone. The filter changes no computed colour, and the twins are set aside
// while it looks, so the measuring always sees the site's own colours.
//
// Off unless turned on in Settings › Appearance, and only ever while Lun is
// dark. This site has a switch for the site you're on, which is kept; in a
// private tab, for that page alone. The Mac's pause everywhere has no place
// here: it is for showing someone at your desk a site the way they see it.

@MainActor
final class Dusk: ObservableObject {
    static let shared: Dusk = {
        let dusk = Dusk()
        // Restored tabs start loading before Shell observes its first scheme.
        let look = Store.settings.string(forKey: "look").flatMap(Look.init) ?? .system
        dusk.dark = look == .dark || (look == .system && UIScreen.main.traitCollection.userInterfaceStyle == .dark)
        return dusk
    }()

    private let store: UserDefaults

    enum Engine: String { case lun, darkReader }

    @Published var engine: Engine {
        didSet {
            guard engine != oldValue else { return }
            store.set(engine.rawValue, forKey: "pages.dusk.engine")
            revision += 1
        }
    }

    /// Settings › Appearance. Off, pages get nothing at all. The Mac's key.
    var on: Bool {
        didSet {
            store.set(on, forKey: "pages.dusk")
            if on != oldValue { revision += 1 }
        }
    }

    /// Lun is dark: the iPhone's look, or Lun's own (Look), as the screen
    /// itself has it (Shell). Pages take the window's appearance, so a page
    /// is only ever darkened while this is.
    @Published var dark = false

    /// Bumped whenever what the open pages should show has changed, turned
    /// on or off or switched for a site, for the tabs to pass on.
    @Published private(set) var revision = 0

    /// The sites someone switched against what was measured: darkened on a
    /// site that measured dark, or left alone on one that measured light.
    /// A choice that agrees with the measuring isn't kept.
    private(set) var sites: [String: Bool]

    /// What each site measured this session: true, dark by itself. Only so a
    /// site's next page can be darkened before it is drawn rather than just
    /// after. Never written down: kept, it would be a list of every site
    /// visited, outside History and its Clear.
    private var seen: [String: Bool] = [:]

    init(store: UserDefaults = Store.settings) {
        self.store = store
        on = store.bool(forKey: "pages.dusk")
        engine = store.string(forKey: "pages.dusk.engine").flatMap(Engine.init(rawValue:)) ?? .lun
        sites = store.dictionary(forKey: "dusk.sites") as? [String: Bool] ?? [:]
    }

    /// Its pages run in a world of their own: the page's scripts can't see
    /// it, nor reach the handler it speaks through.
    static let world = WKContentWorld.world(name: "Lun Dusk")

    /// The same host the hidden elements are kept by: no www.
    nonisolated static func host(of url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// `native`: what the page measured, true for dark by itself, nil when it
    /// hasn't been measured yet (it is then taken for light, which is what
    /// gets it darkened).
    func choose(_ darkened: Bool, for host: String, native: Bool?) {
        let measured = !(native ?? false)
        if darkened == measured { sites[host] = nil } else { sites[host] = darkened }
        store.set(sites, forKey: "dusk.sites")
        revision += 1
    }

    func saw(_ host: String, dark: Bool) {
        seen[host] = dark
    }

    /// A new document can differ from the previous one on the same host.
    /// Measure its own colours before revealing it, including on first visit.
    func adapts(_ host: String?) -> Bool {
        guard on, dark, let host else { return false }
        return sites[host] != false
    }

    func documentScript(for host: String?) -> String? {
        guard let host, adapts(host) else { return nil }
        return page(config(for: host, newDocument: true))
    }

    /// A live page being updated after a settings change.
    func wanted(_ host: String?) -> Bool {
        guard on, dark, let host else { return false }
        if let chosen = sites[host] { return chosen }
        return seen[host] == false
    }

    /// Whether a page on `host` is still to be looked at, from outside it
    /// (see look): on, Lun dark, and neither switched nor known light.
    func unsure(_ host: String?) -> Bool {
        guard on, dark, let host, sites[host] == nil else { return false }
        return seen[host] != false
    }

    /// For a loaded page on `host`, or nil. `light`: what the page up
    /// now was just seen to be, for a private tab, which keeps nothing.
    func script(for host: String?, light: Bool = false) -> String? {
        guard let host, wanted(host) || light && on && dark && sites[host] != false else { return nil }
        return page(config(for: host, light: light))
    }

    /// For the page up now: taking it over, or letting it go.
    func update(for host: String?) -> String {
        script(for: host) ?? Dusk.letGo
    }

    static let letGo = "window.__lunDusk && window.__lunDusk.update({ on: false })"

    /// The page moved to another address of its own (history.pushState).
    static let again = "window.__lunDusk && window.__lunDusk.again()"

    /// A private tab's switch: this page, whatever it measured, kept nowhere.
    func forced(for host: String, _ on: Bool) -> String {
        on ? page(config(for: host, chosen: true)) : "window.__lunDusk && window.__lunDusk.force(false)"
    }

    /// Only the one site's answers, never the list of every site switched
    /// or measured: a page is told what it needs about itself.
    private func config(for host: String, light: Bool = false, chosen: Bool? = nil, newDocument: Bool = false) -> String {
        // "filter" keeps a page to the filter even where the browser can do
        // colours: for comparing the two, set by hand.
        let mode = store.string(forKey: "dusk.mode") ?? "colours"
        let known: Bool? = newDocument ? nil : (light ? false : seen[host])
        let config: [String: Any] = ["on": true, "host": host, "mode": mode, "filter": Dusk.filters(host),
                                     "engine": engine.rawValue,
                                     "choice": (chosen ?? sites[host]).map { $0 as Any } ?? NSNull(),
                                     "known": known.map { $0 as Any } ?? NSNull()]
        guard let data = try? JSONSerialization.data(withJSONObject: config),
              let json = String(data: data, encoding: .utf8) else { return "{\"on\":false}" }
        return json
    }

    /// Whether the filter may stand in for the colours on `host`. Not on
    /// Google's editors (Docs, Sheets, Slides): the document is drawn in a
    /// canvas and the slides in pictures the filter keeps, so it turned only
    /// the bars around them over, and the colours give up on their styles.
    /// There a page the colours can't do is left as the site made it.
    nonisolated static func filters(_ host: String) -> Bool {
        host != "docs.google.com"
    }

    /// Fallback for a document already on screen when dark mode is enabled.
    static func look(at web: WKWebView, _ answer: @escaping @MainActor (Bool?) -> Void) {
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 48
        web.takeSnapshot(with: config) { image, _ in
            MainActor.assumeIsolated {
                guard let cg = image?.cgImage, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return answer(nil) }
                let w = cg.width, h = cg.height
                var pixels = [UInt8](repeating: 0, count: w * h * 4)
                let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
                    guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                                  bytesPerRow: w * 4, space: srgb,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                    context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                    return true
                }
                answer(drawn ? Dusk.dark(pixels) : nil)
            }
        }
    }

    /// Dark when fewer than half the pixels are light. A web view here is
    /// see-through until its page has drawn (see Tab), so a picture taken
    /// too soon is mostly nothing, which would read as dark and be kept for
    /// the site: only the pixels that are there count, and with less than
    /// half the picture there is no answer.
    nonisolated static func dark(_ pixels: [UInt8]) -> Bool? {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var lit = 0, there = 0
        for i in stride(from: 0, to: pixels.count - 3, by: 4) where pixels[i + 3] >= 128 {
            there += 1
            // Premultiplied: each channel as it is with the alpha taken out.
            let a = Double(pixels[i + 3])
            let r = linear(Double(pixels[i]) / a), g = linear(Double(pixels[i + 1]) / a), b = linear(Double(pixels[i + 2]) / a)
            if 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.35 { lit += 1 }
        }
        guard there > 0, there * 2 >= pixels.count / 4 else { return nil }
        return lit * 2 < there
    }

    // The library and its API live only in the isolated Dusk world. Leave
    // it out of the default path entirely, including the first file read.
    private static let reader: String = {
        guard let url = Bundle.main.url(forResource: "darkreader", withExtension: "js"),
              let library = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return """
        if (!window.DarkReader && (window === window.top || innerWidth * innerHeight >= 40 * 40)) {
          try {
            \(library)
            DarkReader.setFetchMethod(window.fetch.bind(window));
          } catch (_) { window.DarkReader = null; }
        }
        """
    }()

    private func page(_ config: String) -> String {
        let library = engine == .darkReader ? Self.reader : ""
        return "\(library)\n(\(Self.whole))(\(config));"
    }

    /// The page script with the colour engine in its place (see DuskColours.swift).
    private static let whole = script.replacingOccurrences(of: DuskColours.slot, with: DuskColours.engine)

    /// The shade under the page, where a scroll past its end shows: the
    /// white a light page left there, turned over as the filter turns it.
    /// Behind the clock too, while the page is darkened (Tab.behindClock).
    static let underPage = UIColor(red: 0.09, green: 0.09, blue: 0.09, alpha: 1)

    /// Where the page script lives, run as a function of its settings. One
    /// per main frame: a frame inside is turned over with its page, except
    /// for the ones turned back with the pictures.
    ///
    /// A page is darkened in its own colours where the browser can (see
    /// DuskColours.swift), and by the filter until they are ready, or where
    /// it can't. The page is filtered `invert hue-rotate contrast`; what is turned back
    /// is filtered by the exact reverse, in reverse order, so a photo comes
    /// out as it went in. The contrast of .85 is what keeps white from going
    /// to pure black and black text from going to pure white.
    static let script = #"""
    function (config) {
      if (window.__lunDusk) { window.__lunDusk.update(config); return; }
      if (!config.on) return;
      // A frame darkens its own document, since nothing outside it can:
      // but only while the page around it is darkened, which Lun tells
      // it (top), and only if it measures light itself, so a light comment
      // box goes dark with its page and a video player is left alone. Until
      // it is told, it does nothing at all. An ad's pixel isn't worth it.
      var framed = window.top !== window, topOn = false;
      if (framed && innerWidth * innerHeight < 40 * 40) return;

      var doc = document, root = doc.documentElement;
      var scheme = matchMedia('(prefers-color-scheme: dark)');
      var host = location.hostname.toLowerCase().replace(/^www\./, '');
      // Lun says what it knows of this one site, and only if this is the
      // site it meant: a redirect to another lands with nothing known.
      var ours = function () { return config.host === host; };
      // true: dark by itself. false: light. undefined: not measured yet.
      // What a site measured is kept by the sites people visit, not by what
      // they embed.
      var native = !framed && ours() && typeof config.known === 'boolean' ? config.known : undefined;
      var shown = false, told = null, ground = '#fff';

      // What is kept as the site made it: the pictures, and what the page
      // marks as good as one (see scan).
      var KEEP = 'data-lun-dusk';
      var pictures = 'img, video, picture, canvas, embed, object, iframe, [style*="url("], [' + KEEP + ']';
      var turned = '@media screen {'
        + 'html { filter: invert(1) hue-rotate(180deg) contrast(.85) !important; color-scheme: light !important; }'
        + ':is(' + pictures + '):not(:is(' + pictures + ') *) { filter: contrast(1.1765) hue-rotate(180deg) invert(1) !important; }'
        + 'html:has(:fullscreen), html:has(:fullscreen) :is(' + pictures + ') { filter: none !important; }'
        + '}';
      var sheet = new CSSStyleSheet();
      // The page in its own colours, made dark: null where the browser
      // can't, or where it is kept to the filter by hand.
      var makeColours = (/*COLOURS*/);
      var reader = config.engine === 'darkReader' && !!window.DarkReader, dynamic = false;
      var paint = reader || config.mode === 'filter' ? null : makeColours(doc, [sheet]), gaveUp = null;
      // Whether the filter is what shows now: until the colours are ready,
      // and on its own without them.
      var filtering = false, written = '';

      // A sheet of the document's own rather than an element in it: nothing
      // for a page's framework to find in its markup and take out again.
      var attach = function () {
        if (doc.adoptedStyleSheets.indexOf(sheet) < 0) doc.adoptedStyleSheets = doc.adoptedStyleSheets.concat([sheet]);
      };

      var wanted = function () {
        if (framed) return config.on && scheme.matches && topOn && native === false;
        var chosen = ours() ? config.choice : null;
        if (!config.on || !scheme.matches || chosen === false) return false;
        return chosen === true || native === false;
      };

      var tell = function () {
        if (framed) return;
        var now = [native === true, native !== undefined, shown].join();
        if (now === told) return;
        told = now;
        try {
          webkit.messageHandlers.lunDusk.postMessage({ dark: native === true, known: native !== undefined, on: shown });
        } catch (e) {}
      };

      var apply = function () {
        var was = shown;
        shown = wanted();
        // Retire the previous renderer before starting the next one. The
        // native observer must never build twins of Dark Reader's sheets.
        var useReader = config.on ? config.engine === 'darkReader' && !!window.DarkReader : reader;
        if (dynamic && (!useReader || !shown)) {
          DarkReader.disable();
          dynamic = false;
        }
        if (reader !== useReader) {
          if (paint) paint.dispose();
          paint = null;
          gaveUp = null;
          scanned = false;
          reader = useReader;
          if (reader) {
            classes.disconnect();
            kept.disconnect();
            keptUntil = 0;
            classWatch = filtering = false;
            if (written) sheet.replaceSync(written = '');
          } else {
            if (config.mode !== 'filter') paint = makeColours(doc, [sheet]);
            watchKept();
          }
        }
        if (reader) {
          if (shown && !dynamic) {
            try {
              DarkReader.enable({ engine: 'dynamicTheme', mode: 1 });
              dynamic = true;
            } catch (_) {
              try { DarkReader.disable(); } catch (_) {}
              config.engine = 'lun';
              return apply();
            }
          }
          tell();
          return;
        }
        // The colours gave up on a page whose styles never settle (see
        // DuskColours): it is the filter's from here on, as where the browser
        // can't do colours. Turned over, a site's own dark look comes out
        // light, so its theme is watched, and it is measured again under it.
        if (paint && paint.over()) {
          gaveUp = paint.stats();
          paint = null;
          watchTheme(root);
          soon();
        }
        // The colours once they are ready; the filter before, from the first
        // frame, so the page is never seen white while they are made. Both
        // change here, in one go, so no frame falls between them.
        var painted = shown && !!paint && paint.ready();
        // Where the filter isn't wanted (Dusk.filters), a page the colours
        // can't do, or gave up on, is left alone; one they are still making
        // stays as it is until they are ready.
        if (shown && !paint && config.filter === false) shown = false;
        filtering = shown && !painted && config.filter !== false;
        // The classes a page sets are watched only while the filter shows
        // (see classes): a page in its own colours has no such observer.
        if (filtering !== classWatch) {
          classWatch = filtering;
          if (filtering) classes.observe(root, { attributes: true, attributeOldValue: true, subtree: true, attributeFilter: ['class'] });
          else classes.disconnect();
        }
        // The filter's sheet only while it shows: a page it doesn't darken
        // has none of ours in it.
        if (filtering) attach();
        // The ground a page left transparent is the canvas's, which the
        // filter on the root doesn't reach: it is given the page's own, so
        // that it turns over with the rest.
        // Only when it says something else: rewriting a sheet, even with what
        // it already says, has the page's whole style worked out again, and
        // this runs every frame a page grows while it loads.
        var text = filtering ? turned + '@media screen { html { background-color: ' + ground + ' !important; } }' : '';
        if (text !== written) { written = text; sheet.replaceSync(text); }
        if (paint) paint.show(painted);
        if (shown && paint && !paint.started() && ready()) paint.start(apply);
        // Once, and again whenever it is darkened anew: what came while it
        // wasn't was never looked at.
        if (shown && ready() && (!scanned || !was || scannedFor !== filtering)) everything();
        tell();
      };

      // Any colour the page can name, lab() and oklch() included, as sRGB:
      // drawn once into a pixel and read back.
      var pixel = doc.createElement('canvas');
      pixel.width = pixel.height = 1;
      var pen = pixel.getContext('2d', { willReadFrequently: true });
      var colours = {};
      var rgba = function (colour) {
        if (colours[colour]) return colours[colour];
        pen.clearRect(0, 0, 1, 1);
        pen.fillStyle = 'rgba(0, 0, 0, 0)';
        pen.fillStyle = colour;
        pen.fillRect(0, 0, 1, 1);
        var d = pen.getImageData(0, 0, 1, 1).data;
        return (colours[colour] = [d[0], d[1], d[2], d[3] / 255]);
      };
      var linear = function (c) { c /= 255; return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4); };
      // true, light; false, dark; null, not enough of a colour to say.
      var light = function (colour) {
        var p = rgba(colour);
        if (p[3] < 0.5) return null;
        return 0.2126 * linear(p[0]) + 0.7152 * linear(p[1]) + 0.0722 * linear(p[2]) > 0.35;
      };
      var opaque = function (colour) { return rgba(colour)[3] >= 0.5; };

      // What shows where nothing on the page has a ground of its own. The
      // one reading the sheet can change: it sets the root's ground and its
      // scheme while the page is darkened.
      var fellThrough = false;
      var canvas = function () {
        fellThrough = true;
        var top = getComputedStyle(root).backgroundColor;
        if (opaque(top)) return light(top);
        if (doc.body) {
          var body = getComputedStyle(doc.body).backgroundColor;
          if (opaque(body)) return light(body);
        }
        var meta = doc.querySelector('meta[name="color-scheme"]');
        var says = getComputedStyle(root).colorScheme + ' ' + (meta ? meta.content : '');
        return !(scheme.matches && /dark/.test(says));
      };

      var at = function (x, y) {
        var under = doc.elementsFromPoint(x, y);
        for (var i = 0; i < under.length; i++) {
          if (under[i] === root) break;
          var said = light(getComputedStyle(under[i]).backgroundColor);
          if (said !== null) return said;
        }
        return canvas();
      };

      // Nine points across the screen; dark by itself when most are dark.
      // Before the next frame is drawn, so nothing flickers.
      var sample = function () {
        var w = innerWidth, h = innerHeight, lit = 0, n = 0;
        fellThrough = false;
        [1 / 6, 1 / 2, 5 / 6].forEach(function (fy) {
          [1 / 6, 1 / 2, 5 / 6].forEach(function (fx) {
            n++;
            if (at(w * fx, h * fy)) lit++;
          });
        });
        return lit * 2 < n;
      };
      // The sheet only changes what the page's root reads, so it is set
      // aside, and the page's style worked out twice over, only when a point
      // came down to the root. While a page loads this runs every frame it
      // changes in, and most pages have a ground of their own under every
      // point.
      var measure = function () {
        // The colours change every colour on the page: read with them set
        // aside, always.
        if (paint && paint.showing()) return paint.aside(measureOwn);
        measureOwn();
      };
      var measureOwn = function () {
        var dark = sample();
        if (fellThrough || !filtering) {
          sheet.disabled = true;
          dark = sample();
          var top = getComputedStyle(root).backgroundColor;
          var body = doc.body ? getComputedStyle(doc.body).backgroundColor : '';
          ground = opaque(top) ? top : (body && opaque(body) ? body : '#fff');
          sheet.disabled = false;
        }
        native = dark;
      };

      // A light page is rarely light all over. Three things on it are kept
      // as the site made them, since turning them over is what breaks it:
      //
      // - A dark part: a bar, a footer, a button with a ground of its own
      //   that isn't light. Turned over, a dark bar goes pale and the white
      //   logo on it goes black.
      // - A photo drawn as a background from a stylesheet, which the
      //   selector can't see: turned over, its people are negatives. Not a
      //   small one, which is an icon in a sprite and goes with the text.
      // - A picture's frame: the box a picture all but fills, with whatever
      //   is written over it, so a headline on a photo keeps its colour.
      //
      // Each is marked where it is found; the sheet turns back only the
      // outermost of what is marked, so one inside another is left be.
      var photo = 32, big = 150 * 100;
      var tags = { IMG: 1, VIDEO: 1, PICTURE: 1, CANVAS: 1, IFRAME: 1, EMBED: 1, OBJECT: 1 };
      var skip = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEMPLATE: 1, svg: 1, HEAD: 1, LINK: 1, META: 1 };
      var frame = function (el) {
        var r = el.getBoundingClientRect(), area = r.width * r.height;
        if (area < big) return el;
        var found = el;
        for (var p = el.parentElement; p && p !== doc.body && p !== root; p = p.parentElement) {
          var q = p.getBoundingClientRect();
          if (q.width * q.height * 0.85 > area || q.height > innerHeight * 1.5) break;
          found = p;
        }
        return found;
      };
      // Whether a background drawn from a stylesheet is a photo rather than
      // an icon: by how big it is drawn, not how big its box is. A select's
      // chevron sits in a box 200 wide and is an icon all the same. At its
      // own size (auto) it can't be told without loading it, and only a
      // large box is taken for a photo. A form control's is always an icon.
      var controls = { INPUT: 1, SELECT: 1, BUTTON: 1, TEXTAREA: 1 };
      var photoIn = function (el, style) {
        if (controls[el.tagName] || style.backgroundImage.indexOf('url(') < 0) return false;
        var w = el.offsetWidth, h = el.offsetHeight;
        if (w < photo || h < photo) return false;
        var size = style.backgroundSize.split(',')[0].trim();
        if (/cover|contain/.test(size)) return true;
        var parts = size.split(/\s+/), box = [w, h], given = false, fills = true;
        for (var i = 0; i < parts.length && i < 2; i++) {
          if (parts[i] === 'auto') continue;
          given = true;
          var n = parseFloat(parts[i]);
          if ((parts[i].indexOf('%') > 0 ? n / 100 : n / box[i]) < 0.5) fills = false;
        }
        return given ? fills : w * h >= 300 * 150;
      };
      // Under the filter, "picture" for a picture's frame or a photo and
      // "dark" for a dark part, both turned back whole (see settle).
      // In the colours, only what is laid over a picture keeps the site's
      // own (DuskColours.swift): the writing and the buttons on it, found by
      // where they are drawn. A frame can't stand for them there: a caption
      // under a photo, in the same link, is the page's and goes light.
      var OVER = 'data-lun-dusk-over';
      // Where each picture sits and what lies over it, read for all of them
      // before a single mark is written: a mark changes the page's style,
      // and reading after it means working the layout out again, once per
      // picture on a page with hundreds.
      var over = function (pic, writes) {
        var r = pic.getBoundingClientRect(), area = r.width * r.height;
        if (area < big) return;
        // Near the picture: the few boxes around it no more than three
        // times its size, where what is written on it lives.
        var scope = pic;
        for (var up = 0; up < 4 && scope.parentElement && scope.parentElement !== doc.body; up++) {
          var q = scope.parentElement.getBoundingClientRect();
          if (q.width * q.height > area * 3) break;
          scope = scope.parentElement;
        }
        var near = scope.querySelectorAll('*');
        for (var i = 0; i < near.length && i < 300; i++) {
          var el = near[i];
          if (el === pic || el.contains(pic) || el.hasAttribute(OVER) || skip[el.tagName]) continue;
          var own = el.tagName === 'IMG';
          for (var t = el.firstChild; t && !own; t = t.nextSibling) own = t.nodeType === 3 && /\S/.test(t.data);
          if (!own && !opaque(getComputedStyle(el).backgroundColor)) continue;
          var b = el.getBoundingClientRect(), mine = b.width * b.height;
          var w = Math.min(r.right, b.right) - Math.max(r.left, b.left), h = Math.min(r.bottom, b.bottom) - Math.max(r.top, b.top);
          if (mine > 0 && w > 0 && h > 0 && w * h >= mine * 0.5) writes.push([el, OVER, '']);
        }
      };
      // Found as the page is walked; settled after (see settle).
      var pending = [];
      var picture = function (el, photo) { pending.push([el, photo]); };
      var settle = function () {
        var found = pending, writes = [];
        pending = [];
        found.forEach(function (p) {
          if (p[1] === 'dark') return writes.push([p[0], KEEP, 'dark']);
          if (!filtering) return over(p[0], writes);
          var f = frame(p[0]);
          if (f !== p[0] || p[1]) writes.push([f, KEEP, 'picture']);
        });
        writes.forEach(function (w) { if (!w[0].hasAttribute(w[1])) w[0].setAttribute(w[1], w[2]); });
      };
      var look = function (el) {
        // An SVG drawing a picture (a slide's thumbnail, a chart with a
        // photo in it) is one too, under the filter: marked, so it is
        // turned back whole. An icon, with no picture in it, turns with
        // the page.
        if (el.tagName === 'svg' && filtering && !el.hasAttribute(KEEP)) {
          if (el.querySelector('image')) picture(el, true);
          return NodeFilter.FILTER_REJECT;
        }
        if (skip[el.tagName] || el.hasAttribute(filtering ? KEEP : OVER)) return NodeFilter.FILTER_REJECT;
        if (tags[el.tagName]) {
          picture(el, false);
          return NodeFilter.FILTER_REJECT;
        }
        // A photo from a stylesheet needs a box big enough to be one, and a
        // box's size is had without working its style out: in the colours,
        // where nothing else here needs the style, only a big box is asked.
        if (!filtering && el.offsetWidth * el.offsetHeight < big) return NodeFilter.FILTER_SKIP;
        var style = getComputedStyle(el);
        if (photoIn(el, style)) {
          picture(el, true);
          // What is inside a photo is looked at in its own right in the
          // colours: another picture within it, say.
          return filtering ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP;
        }
        if (filtering && darkPart(el, style)) {
          pending.push([el, 'dark']);
          return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_SKIP;
      };
      // A dark part under the filter: by its own ground, or by one a
      // ::before or ::after lays under at least half of it, as a header's
      // is that is drawn that way. Only a part big enough to be one is
      // asked: a small dark ::before is a bullet or an icon, and turns
      // with the writing.
      var darkPart = function (el, style) {
        if (light(style.backgroundColor) === false) return true;
        var area = el.offsetWidth * el.offsetHeight;
        if (area < big) return false;
        for (var i = 0; i < 2; i++) {
          var its = getComputedStyle(el, i ? '::after' : '::before');
          if (its.content === 'none' || its.content === 'normal' || light(its.backgroundColor) !== false) continue;
          if (parseFloat(its.width) * parseFloat(its.height) >= area * 0.5) return true;
        }
        return false;
      };
      var scan = function (top) {
        if (!top || top.nodeType !== 1 || filtering && top.closest('[' + KEEP + ']')) return;
        if (look(top) !== NodeFilter.FILTER_SKIP) return;
        var walker = doc.createTreeWalker(top, NodeFilter.SHOW_ELEMENT, { acceptNode: look });
        while (walker.nextNode()) {}
      };
      // The whole page, while it is darkened: when it first has its look,
      // at its load, and a moment after for what came late. Then only
      // what is added, as it is added, before it is drawn.
      var passes = 0, spent = 0, scanned = false, scannedFor = null;
      var everything = function () {
        var t = performance.now();
        scan(doc.body);
        settle();
        spent += performance.now() - t;
        passes++;
        scanned = true;
        scannedFor = filtering;
      };
      // What is added is looked at as it comes, for a while (see watchKept)
      // rather than for the page's life.
      // In a batch once a frame, as the colours take theirs, so the page's
      // style is worked out once for everything added.
      var arrived = [], gathering = false;
      var gather = function (node) {
        arrived.push(node);
        if (gathering) return;
        gathering = true;
        var frame = 0, timer = 0;
        var go = function () {
          cancelAnimationFrame(frame);
          clearTimeout(timer);
          if (!gathering) return;
          gathering = false;
          var batch = arrived;
          arrived = [];
          if (!shown || !scanned) return;
          var t = performance.now();
          batch.forEach(function (n) {
            if (n.nodeType !== 1 || !n.isConnected) return;
            if (n.tagName === 'IMG') { if (!(filtering && n.closest('[' + KEEP + ']'))) picture(n, false); }
            else scan(n);
          });
          settle();
          spent += performance.now() - t;
        };
        frame = requestAnimationFrame(go);
        timer = setTimeout(go, 100);
      };
      var kept = new MutationObserver(function (records) {
        if (!shown || !scanned) return;
        records.forEach(function (r) {
          for (var i = 0; i < r.addedNodes.length; i++) gather(r.addedNodes[i]);
        });
      }), keptUntil = 0;
      var watchKept = function () {
        if (reader) return;
        var fresh = !keptUntil;
        keptUntil = performance.now() + 10000;
        if (!fresh) return;
        kept.observe(root, { childList: true, subtree: true });
        var check = function () {
          if (performance.now() < keptUntil) return setTimeout(check, keptUntil - performance.now());
          kept.disconnect();
          keptUntil = 0;
        };
        setTimeout(check, 10000);
      };
      watchKept();
      // Under the filter, a class the page sets later can make a part dark,
      // or light again, as a header does once it sticks to the top of the
      // page: it turned pale there, or stayed turned back, light on a dark
      // page. The element whose class changed is looked at again before
      // the frame is drawn, for as long as the filter shows; it alone, not
      // what is under it, so a page that sets a class on its body at every
      // scroll has one element read, not the page. A mark it no longer
      // earns goes, and only then is what it held looked at, never having
      // been. No more than CAP in a frame: the rest wait for the next.
      var reclassed = new Set(), reclassing = false, classWatch = false, CAP = 200;
      var reclass = function () {
        if (reclassing) return;
        reclassing = true;
        var frame = 0, timer = 0;
        var go = function () {
          cancelAnimationFrame(frame);
          clearTimeout(timer);
          if (!reclassing) return;
          reclassing = false;
          if (!shown || !filtering || !scanned) return reclassed.clear();
          var t = performance.now(), n = 0;
          reclassed.forEach(function (el) {
            if (n >= CAP) return;
            n++;
            reclassed.delete(el);
            if (!el.isConnected) return;
            if (el.getAttribute(KEEP) === 'dark') {
              if (darkPart(el, getComputedStyle(el))) return;
              el.removeAttribute(KEEP);
              return scan(el);
            }
            if (!el.closest('[' + KEEP + ']')) look(el);
          });
          settle();
          spent += performance.now() - t;
          if (reclassed.size) reclass();
        };
        frame = requestAnimationFrame(go);
        timer = setTimeout(go, 100);
      };
      var classes = new MutationObserver(function (records) {
        if (!shown || !filtering || !scanned) return;
        records.forEach(function (r) {
          // Set to what it already was, as classList.add of one it has.
          if (r.oldValue !== r.target.getAttribute('class')) reclassed.add(r.target);
        });
        if (reclassed.size) reclass();
      });
      // A picture that comes in late has no size until it loads, and its
      // frame is only found then.
      doc.addEventListener('load', function (e) {
        var el = e.target;
        if (shown && scanned && el.tagName === 'IMG') gather(el);
      }, true);
      addEventListener('load', function () {
        if (shown && !reader) everything();
        // Under the filter, once more for what came late; in the colours,
        // what comes late is taken as it comes (see gather).
        setTimeout(function () { if (shown && filtering) everything(); }, 2000);
        watchKept();
      });

      // A page is ready to be read once it has a body and the stylesheets in
      // its head have come; before that, what it shows is not its look.
      var ready = function () {
        if (!doc.body) return false;
        if (doc.readyState !== 'loading') return true;
        var links = doc.querySelectorAll('link[rel~="stylesheet"]');
        for (var i = 0; i < links.length; i++) {
          var link = links[i];
          if (!link.sheet && !link.disabled && (!link.media || matchMedia(link.media).matches)) return false;
        }
        return true;
      };

      // In the next frame, before it is drawn: a page on screen is measured
      // and darkened with nothing seen in between. A page in the background
      // gets no frames until it is shown, so a timer stands in, and a tab
      // opened behind this one is already right when you go to it.
      var waiting = false, watchedBody = null, themed = false;
      var soon = function () {
        if (waiting) return;
        waiting = true;
        var frame = 0, timer = 0;
        var go = function () {
          cancelAnimationFrame(frame);
          clearTimeout(timer);
          if (!waiting) return;
          step();
        };
        frame = requestAnimationFrame(go);
        timer = setTimeout(go, 100);
      };
      var step = function () {
        waiting = false;
        if (!ready()) { soon(); return; }
        if (doc.body !== watchedBody && !paint && !reader) {
          watchedBody = doc.body;
          watchTheme(watchedBody);
        }
        if (!config.on || !scheme.matches || framed && !topOn) { apply(); return; }
        // Once the page shows in its own colours, it isn't measured again.
        // Measuring sets our sheets aside and back, which has the page's whole
        // style worked out four times over, and sites change the classes on
        // <html> all the time. The colours keep a dark part dark and light
        // writing light, so a site that turns to its own dark look, or an
        // app that draws itself dark after its first frame, looks as it
        // should without it; its next page is measured afresh.
        if (dynamic || paint && paint.showing()) { apply(); return; }
        themed = false;
        measure();
        apply();
      };

      // A theme switched by the site itself: a class, a style or a data-
      // attribute on <html> or <body>. Watched for as long as the page is up.
      // Our own colours on <html> or <body> (see DuskColours.paint) are
      // no theme of the site's.
      var own = function (style) { return (style || '').replace(/--lun-dusk-[a-z]+:[^;]*;?\s*/g, '').trim(); };
      var themes = new MutationObserver(function (records) {
        if (!records.some(function (r) {
          return r.attributeName !== 'style' || own(r.oldValue) !== own(r.target.getAttribute('style'));
        })) return;
        themed = true;
        soon();
      });
      var watchTheme = function (el) {
        themes.observe(el, { attributes: true, attributeOldValue: true, attributeFilter: ['class', 'style', 'data-theme', 'data-color-mode', 'data-mode'] });
      };
      // Only the filter needs it: turned over, a site's own dark look comes
      // out light.
      if (!paint && !reader) watchTheme(root);
      // And a page that draws itself after it loads, as an app does: its
      // look is only there once it has drawn. Watched until a few seconds
      // after the load, when it has.
      var growing = new MutationObserver(soon);
      growing.observe(root, { childList: true, subtree: true });
      addEventListener('load', function () {
        soon();
        setTimeout(function () { growing.disconnect(); }, 3000);
      });
      // A page whose load never comes (a stream, a request left hanging).
      setTimeout(function () { growing.disconnect(); }, 15000);
      doc.addEventListener('DOMContentLoaded', soon);
      // Restoring the back-forward cache doesn't run document-start scripts.
      addEventListener('pageshow', function (e) {
        if (e.persisted) { told = null; apply(); soon(); }
      });
      // A change of look or of settings is taken at once, frame or no frame:
      // a tab in the background gets none until it is shown, and should be
      // right when it is. The measuring after can wait for one.
      scheme.addEventListener('change', function () { themed = true; apply(); soon(); });

      window.__lunDusk = {
        update: function (next) { config = next; apply(); soon(); },
        // A frame: whether the page around it is darkened now.
        top: function (on) { topOn = on; apply(); soon(); },
        // The page moved to another address of its own (history.pushState):
        // what it drew for it is looked at, for a while, as at a load.
        again: function () {
          if (paint) paint.again();
          watchKept();
          if (shown && !reader) everything();
          soon();
        },
        // A private tab's switch in This site: this page only, kept nowhere.
        force: function (on) { config.host = host; config.choice = on; apply(); },
        state: function () {
          return { native: native, shown: shown, mode: !shown ? 'none' : dynamic ? 'darkReader' : filtering ? 'filter' : 'colours',
                   kept: doc.querySelectorAll('[' + KEEP + ']').length, passes: passes, ms: Math.round(spent),
                   colours: paint ? paint.stats() : gaveUp };
        }
      };

      // A site known to be light is darkened before anything is drawn; the
      // measuring after only confirms it.
      if (wanted()) apply();
      soon();
      // A frame asks whether its page is darkened, and waits to be told.
      if (framed) try { webkit.messageHandlers.lunDusk.postMessage({ frame: true }); } catch (e) {}
    }
    """#
}

/// A page saying whether it is darkened, and what it measured.
final class DuskRelay: NSObject, WKScriptMessageHandler {
    static let name = "lunDusk"

    weak var browser: Browser?

    init(_ browser: Browser) { self.browser = browser }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let said = message.body as? [String: Any] else { return }
        let frame = message.frameInfo
        MainActor.assumeIsolated {
            guard let web = message.webView, let tab = browser?.duskTab(for: web) else { return }
            // A frame asking whether its page is darkened: kept, to be told
            // again whenever that changes, and told now.
            guard frame.isMainFrame else {
                guard said["frame"] as? Bool == true else { return }
                tab.duskFrames.append(frame)
                DuskRelay.tell(frame, tab.dusked, in: web) { gone in if gone { tab.duskFrames.removeAll { $0 === frame } } }
                return
            }
            let on = said["on"] as? Bool ?? false
            let dark = said["dark"] as? Bool ?? false
            if said["known"] as? Bool == true {
                tab.duskNative = dark
                // A private tab remembers nothing, not even this.
                if !tab.isPrivate, let host = Dusk.host(of: web.url) { Dusk.shared.saw(host, dark: dark) }
            }
            if tab.dusked != on {
                tab.dusked = on
                // Every frame on the page follows it.
                for frame in tab.duskFrames {
                    DuskRelay.tell(frame, on, in: web) { gone in if gone { tab.duskFrames.removeAll { $0 === frame } } }
                }
            }
            if tab.duskPending {
                if on || said["known"] as? Bool == true { tab.revealDuskAfterPaint() }
            } else {
                web.underPageBackgroundColor = on ? Dusk.underPage : nil
            }
        }
    }

    /// A frame's page is darkened, or not. A frame that has gone since
    /// (its page moved on, or it was taken out) answers with an error, and
    /// is forgotten.
    @MainActor static func tell(_ frame: WKFrameInfo, _ on: Bool, in web: WKWebView, gone: @escaping @MainActor (Bool) -> Void) {
        web.evaluateJavaScript("window.__lunDusk && window.__lunDusk.top(\(on))", in: frame, in: Dusk.world) { result in
            if case .failure = result { gone(true) }
        }
    }
}

// MARK: - dark pages, the tabs' side

extension Browser {
    /// Whether This site's switch has anything to do: on, and Lun dark,
    /// since a light frame darkens nothing.
    func canDusk(_ tab: Tab?) -> Bool {
        Dusk.shared.on && Dusk.shared.dark && Dusk.host(of: tab?.address) != nil
    }

    /// The site the tab is on, darkened or left as it is. Kept for the
    /// site; in a private tab, for this page alone.
    func dusk(_ on: Bool, _ tab: Tab) {
        guard canDusk(tab), let host = Dusk.host(of: tab.address) else { return }
        if tab.isPrivate {
            tab.duskOverride = on
            applyDusk(Dusk.shared.forced(for: host, on), to: tab)
        } else {
            Dusk.shared.choose(on, for: host, native: tab.duskNative)
        }
    }

    /// The tab a page is in: one of the tabs, or the page peeked.
    func duskTab(for web: WKWebView) -> Tab? {
        tabs.first { $0.web === web } ?? peek.flatMap { $0.tab.web === web ? $0.tab : nil }
    }

    /// The darkening as it now stands, into every tab's next page and the
    /// page each is showing: taken over, let go, or, for a site not known
    /// yet, looked at.
    func redusk() {
        for tab in tabs + [peek?.tab].compactMap({ $0 }) {
            armHiding(tab.web, for: tab.address)
            if !Dusk.shared.adapts(Dusk.host(of: tab.address)) { tab.endDuskWait() }
            guard tab.web.url != nil else { continue }
            let host = Dusk.host(of: tab.web.url)
            if canDusk(tab), let host, let choice = tab.duskOverride {
                applyDusk(Dusk.shared.forced(for: host, choice), to: tab)
            } else if tab.isPrivate, tab.duskNative == false,
                      let script = Dusk.shared.script(for: host, light: true) {
                applyDusk(script, to: tab)
            } else if Dusk.shared.unsure(host), !tab.dusked, !tab.duskPending {
                duskLook(tab)
            } else if !tab.duskPending {
                applyDusk(Dusk.shared.update(for: host), to: tab)
            }
        }
    }

    // Switching engines can leave the page dark throughout. Frames need
    // the new renderer even when the relay's on/off bit hasn't changed.
    private func applyDusk(_ script: String, to tab: Tab) {
        tab.web.evaluateJavaScript(script, in: nil, in: Dusk.world)
        for frame in tab.duskFrames {
            tab.web.evaluateJavaScript(script, in: frame, in: Dusk.world)
        }
    }

    /// A page on a site not known to be light, looked at from outside as it
    /// is drawn (see Dusk.look). Light, and it is darkened now, and every
    /// page of the site after it from its first frame; dark, and it is left
    /// with nothing in it.
    func duskLook(_ tab: Tab) {
        let web = tab.web
        guard !tab.duskPending, let url = web.url, let host = Dusk.host(of: url), Dusk.shared.unsure(host), !tab.dusked, tab.duskOverride == nil,
              tab.failure == nil else { return }
        Dusk.look(at: web) { [weak self, weak tab] dark in
            guard let self, let tab, !tab.duskPending, let dark, web.url == url, Dusk.shared.unsure(host), !tab.dusked, tab.duskOverride == nil else { return }
            tab.duskNative = dark
            // A private tab remembers nothing, not even this.
            if !tab.isPrivate { Dusk.shared.saw(host, dark: dark) }
            guard !dark, let script = Dusk.shared.script(for: host, light: true) else { return }
            self.applyDusk(script, to: tab)
            // And into the next page's scripts, now that the site is known.
            self.armHiding(web, for: tab.address)
        }
    }
}
