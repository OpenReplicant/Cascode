// The page's side of LiveView, when the chat has a page of its own. Phoenix and LiveView are the packages' own builds, each a global.
const meta = (name) => document.querySelector(`meta[name="${name}"]`).content;
new LiveView.LiveSocket(meta("cascode-socket"), Phoenix.Socket, { params: { _csrf_token: meta("csrf-token") }, hooks: window.liveHooks }).connect();
