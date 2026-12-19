ObjC.import('AppKit'); ObjC.import('WebKit');
function run(argv) {
  const url = argv[0], out = argv[1], w = +(argv[2] || 1400), h = +(argv[3] || 1000), dark = (argv[4] || 'dark') === 'dark';
  const app = $.NSApplication.sharedApplication;
  app.setActivationPolicy($.NSApplicationActivationPolicyProhibited);
  const ap = $.NSAppearance.appearanceNamed(dark ? $.NSAppearanceNameDarkAqua : $.NSAppearanceNameAqua);
  app.appearance = ap;
  const rect = $.NSMakeRect(0, 0, w, h);
  const win = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer(rect, 0, 2, false);
  win.appearance = ap;
  // The window is never on screen, so WebKit calls the page hidden: pages
  // that skip work while hidden (the Hub graph) would show their fallback.
  const cfg = $.WKWebViewConfiguration.alloc.init;
  cfg.userContentController.addUserScript($.WKUserScript.alloc.initWithSourceInjectionTimeForMainFrameOnly(
    "Object.defineProperty(document,'hidden',{get:()=>false});Object.defineProperty(document,'visibilityState',{get:()=>'visible'});", 0, true));
  const web = $.WKWebView.alloc.initWithFrameConfiguration(rect, cfg);
  web.appearance = ap;
  win.contentView = web;
  web.loadRequest($.NSURLRequest.requestWithURL($.NSURL.URLWithString(url)));
  const until = d => $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(d));
  until(4);
  // Optional: a script to run first (open a drawer, select rows), with
  // transitions off so the shot shows the end state.
  // Offscreen, Web Animations never tick: end them, so entering nodes show.
  web.evaluateJavaScriptCompletionHandler("document.getAnimations().forEach(a=>{try{a.finish()}catch(e){a.cancel()}})", (r, e) => {});
  until(0.3);
  if (argv[5]) {
    web.evaluateJavaScriptCompletionHandler("(()=>{const st=document.createElement('style');st.textContent='*{animation:none!important;transition:none!important}';document.head.append(st);" + argv[5] + "})()", (r, e) => {});
    until(2);
  }
  let done = false;
  web.takeSnapshotWithConfigurationCompletionHandler($.WKSnapshotConfiguration.alloc.init, (img, err) => {
    const rep = $.NSBitmapImageRep.imageRepWithData(img.TIFFRepresentation);
    rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $()).writeToFileAtomically(out, true);
    done = true;
  });
  for (let i = 0; i < 50 && !done; i++) until(0.1);
  return done ? 'ok' : 'failed';
}
