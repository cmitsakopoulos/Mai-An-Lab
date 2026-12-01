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
  const web = $.WKWebView.alloc.initWithFrameConfiguration(rect, $.WKWebViewConfiguration.alloc.init);
  web.appearance = ap;
  win.contentView = web;
  web.loadRequest($.NSURLRequest.requestWithURL($.NSURL.URLWithString(url)));
  const until = d => $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(d));
  until(4);
  let done = false;
  web.takeSnapshotWithConfigurationCompletionHandler($.WKSnapshotConfiguration.alloc.init, (img, err) => {
    const rep = $.NSBitmapImageRep.imageRepWithData(img.TIFFRepresentation);
    rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $()).writeToFileAtomically(out, true);
    done = true;
  });
  for (let i = 0; i < 50 && !done; i++) until(0.1);
  return done ? 'ok' : 'failed';
}
