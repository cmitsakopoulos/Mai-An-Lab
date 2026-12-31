// The Companion's own window on Linux: its page in the system's web view
// (WebKitGTK 4.1), with nothing of a browser around it. main.js opens it.
//
// Run by gjs, so there is nothing to compile and no new package on a GNOME
// desktop: gjs and WebKitGTK come with it.

import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import Gdk from 'gi://Gdk?version=3.0';
import Gtk from 'gi://Gtk?version=3.0';
import WebKit2 from 'gi://WebKit2?version=4.1';

const LEAST = {width: 480, height: 480}, FIRST = {width: 1280, height: 820};

function readJson(path) {
  try {
    return JSON.parse(new TextDecoder().decode(GLib.file_get_contents(path)[1]));
  } catch (_) {
    return {};
  }
}

/// The part of [uri] that says whose page it is: "http://localhost:8960".
function originOf(uri) {
  try {
    const u = GLib.Uri.parse(uri, GLib.UriFlags.NONE);
    return `${u.get_scheme()}://${u.get_host()}:${u.get_port()}`;
  } catch (_) {
    return null;
  }
}

/// The page at [url] in a window of [app]. What it keeps (the page's own
/// settings, the window's size) is in [dataDir].
export function openWindow(app, {url, dataDir}) {
  GLib.mkdir_with_parents(dataDir, 0o700);
  const sizeFile = `${dataDir}/window.json`;
  let home = originOf(url);

  const view = new WebKit2.WebView({
    web_context: new WebKit2.WebContext({
      website_data_manager: new WebKit2.WebsiteDataManager({
        base_data_directory: `${dataDir}/page`,
        base_cache_directory: `${dataDir}/cache`,
      }),
    }),
    // Songs start when the queue goes on, not only on a click.
    website_policies: new WebKit2.WebsitePolicies({autoplay: WebKit2.AutoplayPolicy.ALLOW}),
    settings: new WebKit2.Settings({
      media_playback_requires_user_gesture: false,
      enable_back_forward_navigation_gestures: false,
      enable_developer_extras: GLib.getenv('MAIAN_WINDOW_DEBUG') === '1',
      enable_smooth_scrolling: true,
    }),
  });
  // Until the page paints: its own dark or light, not a white flash.
  const dark = Gio.Settings.new('org.gnome.desktop.interface').get_string('color-scheme') === 'prefer-dark';
  const ground = new Gdk.RGBA();
  ground.parse(dark ? '#0b0b0d' : '#f3f3f6');
  view.set_background_color(ground);

  // Links to elsewhere open in the browser; the window stays Mai An.
  const elsewhere = uri => {
    try { Gio.AppInfo.launch_default_for_uri(uri, null); } catch (e) { logError(e, uri); }
  };
  view.connect('decide-policy', (_, decision, type) => {
    if (type !== WebKit2.PolicyDecisionType.NAVIGATION_ACTION) return false;
    const action = decision.get_navigation_action(), uri = action.get_request().get_uri();
    if (!/^(https?|mailto):/.test(uri) || originOf(uri) === home) return false;
    decision.ignore();
    // A page can't send the listener to a browser without a click.
    if (action.is_user_gesture()) elsewhere(uri);
    return true;
  });
  view.connect('create', (_, action) => {
    elsewhere(action.get_request().get_uri());
    return null;
  });
  // No Back, Reload or Inspect; Cut, Copy and Paste stay where one types.
  view.connect('context-menu', (_, _menu, _event, hit) => !hit.context_is_editable() && !hit.context_is_selection());

  // The Companion isn't up yet, or is starting again.
  let again = 0;
  view.connect('load-failed', (_, _event, _uri, error) => {
    if (error.matches(WebKit2.NetworkError, WebKit2.NetworkError.CANCELLED) ||
        error.matches(WebKit2.PolicyError, WebKit2.PolicyError.FRAME_LOAD_INTERRUPTED_BY_POLICY_CHANGE)) return true;
    if (!again) again = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 700, () => { again = 0; view.load_uri(url); return GLib.SOURCE_REMOVE; });
    return true;
  });
  view.connect('web-process-terminated', () => view.load_uri(url));

  const was = readJson(sizeFile);
  const window = new Gtk.ApplicationWindow({
    application: app,
    title: 'Mai An',
    icon_name: 'mai-an-companion',
    default_width: Math.max(LEAST.width, was.width || FIRST.width),
    default_height: Math.max(LEAST.height, was.height || FIRST.height),
  });
  window.set_size_request(LEAST.width, LEAST.height);
  if (was.maximized) window.maximize();
  window.add(view);

  const size = {width: was.width, height: was.height};
  window.connect('size-allocate', () => {
    if (!window.is_maximized) [size.width, size.height] = window.get_size();
  });
  window.connect('delete-event', () => {
    try {
      GLib.file_set_contents(sizeFile, JSON.stringify({...size, maximized: window.is_maximized}));
    } catch (e) { logError(e); }
    // The page may ask first (a build is running).
    view.try_close();
    return true;
  });
  view.connect('close', () => window.destroy());

  view.load_uri(url);
  window.show_all();
  // Forward, and at [to] when that names a page of its own or a Companion
  // that came back on another port. Otherwise the page stays as it is.
  const show = to => {
    if (originOf(to) !== originOf(url) || to.includes('#')) {
      url = to;
      home = originOf(to);
      view.load_uri(to);
    }
    window.present();
  };
  return {window, view, show};
}
