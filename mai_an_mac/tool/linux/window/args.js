/// The page a start asks for. GTK hands over the whole command line, so the
/// program's own name comes first; taken for the page, the window stays empty.
export const pageIn = args => args.find(a => /^https?:\/\//.test(a)) || null;
