/// Shared reactive UI state and late-bound page/component hooks (`/js/state.js`).
const uiStateJs = r'''
// Mutable application state shared across ES modules without circular imports.
export const app = {
  S: null,
  live: null,
  NP: null,
  qdOpen: false,
  repSig: '',
  sub: '',
  events: null,

  // Late-bound cross-module actions registered at boot in /js/app.js.
  render: () => {},
  showPage: () => {},
  setFilter: () => {},
  paintNowRow: () => {},
  libPlayFrom: () => {},
  addToPlaylist: () => {},
  newPlaylistPop: () => {},
  smartPop: () => {},
  op: async () => ({_ok: false}),
  queueWhy: () => 'The phone is not connected.',
  queueItems: () => [],
  playFromItem: () => null,
  playPaths: async () => {},
  enqueue: async () => {},
  canDo: () => false,
  nowCmd: async () => ({_ok: false}),
  drawNP: () => {},
  openQueue: () => {},
  closeQueue: () => {},
  chooseApk: async () => {},
  handleFiles: async () => {},
};
''';
