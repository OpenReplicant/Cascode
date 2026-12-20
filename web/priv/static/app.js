// The page's side of LiveView. Phoenix and LiveView are the packages' own builds, each a global.
const Hooks = {
  // Enter sends, Shift+Enter is a new line, Escape stops what the assistant is doing
  Write: {
    mounted() {
      this.el.focus();
      this.el.addEventListener("keydown", (e) => {
        if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); this.el.form.requestSubmit(); }
        if (e.key === "Escape") document.getElementById("stop")?.click();
      });
    },
  },
  // keeps to the newest, unless you have scrolled up
  Follow: {
    mounted() { this.el.scrollTop = this.el.scrollHeight; },
    beforeUpdate() { this.atEnd = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 60; },
    updated() { if (this.atEnd) this.el.scrollTop = this.el.scrollHeight; },
  },
};
const meta = (name) => document.querySelector(`meta[name="${name}"]`).content;
new LiveView.LiveSocket(meta("cascode-socket"), Phoenix.Socket, { params: { _csrf_token: meta("csrf-token") }, hooks: Hooks }).connect();
