// The hooks of the chat, for the LiveSocket of whatever page it is on.
window.liveHooks = {
  ...window.liveHooks,
  // Enter sends, Shift+Enter is a new line, Escape stops what the assistant is doing
  CascodeWrite: {
    mounted() {
      // in another page it does not take the place of what somebody is typing there
      if (!document.activeElement?.matches("input, textarea, select")) this.el.focus();
      this.el.addEventListener("keydown", (e) => {
        if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); this.el.form.requestSubmit(); }
        if (e.key === "Escape") document.getElementById("stop")?.click();
      });
    },
  },
  // keeps to the newest, unless you have scrolled up
  CascodeFollow: {
    mounted() { this.el.scrollTop = this.el.scrollHeight; },
    reconnected() { this.mounted(); },
    beforeUpdate() { this.atEnd = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 60; },
    updated() { if (this.atEnd) this.el.scrollTop = this.el.scrollHeight; },
  },
};
