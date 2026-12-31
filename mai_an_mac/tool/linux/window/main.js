// gjs -m main.js <page url> <data folder> [application id]
// gjs -m main.js --check
//
// Opens the Companion's page in its own window. A second start brings the
// first one's window forward, at the page asked for. --check only says, by
// its exit code, whether this computer has what the window needs (the
// imports below fail where it doesn't).

import Gio from 'gi://Gio';
import Gtk from 'gi://Gtk?version=3.0';
import GLib from 'gi://GLib';
import system from 'system';
import {openWindow} from './window.js';
import {pageIn} from './args.js';

if (ARGV[0] === '--check') system.exit(0);
const [url, dataDir, id] = ARGV;
if (!url || !dataDir) {
  printerr('gjs -m main.js <page url> <data folder> [application id]');
  system.exit(64);
}
// What the desktop and its sound settings call it.
GLib.set_prgname('mai-an-companion');
GLib.set_application_name('Mai An');

const app = new Gtk.Application({
  application_id: id || 'com.mitsakopoulos.maian.Companion',
  flags: Gio.ApplicationFlags.HANDLES_COMMAND_LINE,
});
let open = null;
// Runs in the first one's process, with the later one's arguments.
app.connect('command-line', (_, cmd) => {
  const to = pageIn(cmd.get_arguments()) || url;
  if (open) {
    open.show(to);
  } else {
    open = openWindow(app, {url: to, dataDir});
    open.window.connect('destroy', () => { open = null; });
  }
  // Lets the later one end now, not when this one next frees its memory.
  cmd.done?.();
  return 0;
});
app.run([system.programInvocationName, url]);
