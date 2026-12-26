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
      // Escape closes the Settings first, wherever in the chat it is pressed, and then does nothing else
      const chat = this.el.closest(".cascode");
      this.shut = (e) => {
        const open = chat.querySelector("details.settings[open]");
        if (e.key !== "Escape" || !open || !(e.target === document.body || chat.contains(e.target))) return;
        e.stopPropagation();
        open.open = false;
        open.querySelector("summary").focus();
      };
      document.addEventListener("keydown", this.shut, true);
    },
    destroyed() { document.removeEventListener("keydown", this.shut, true); },
  },
  // keeps to the newest, unless you have scrolled up
  CascodeFollow: {
    mounted() { this.el.scrollTop = this.el.scrollHeight; },
    reconnected() { this.mounted(); },
    beforeUpdate() { this.atEnd = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 60; },
    updated() { if (this.atEnd) this.el.scrollTop = this.el.scrollHeight; },
  },
  // a map (CascodeWeb.Map). What draws it is only fetched by a page that has one; without it the list of its parts still works
  CascodeMap: {
    async mounted() {
      const { assets } = this.el.dataset;
      const fetched = (file) => (window.cascodeFetched ??= {})[file] ??= new Promise((done, failed) => {
        document.head.append(Object.assign(document.createElement("script"), { src: `${assets}/${file}`, onload: done, onerror: failed }));
      });
      this.handleEvent("cascode-map", ({ map, live }) => { if (map === this.el.id) this.map?.pulse(live); });
      try { await fetched("g6/g6-5.1.1.min.js"); await fetched("map.js"); } catch { this.el.hidden = true; return; }
      if (this.gone) return;
      this.shown = this.el.dataset.map;
      this.map = window.cascodeMap(this.el, JSON.parse(this.shown), { pick: (part) => this.pushEvent(this.el.dataset.pick, { part }) });
      this.map.select(this.el.dataset.selected);
    },
    updated() {
      if (!this.map) return;
      if (this.el.dataset.map !== this.shown) this.map.show(JSON.parse(this.shown = this.el.dataset.map));
      this.map.select(this.el.dataset.selected);
    },
    destroyed() { this.gone = true; this.map?.close(); },
  },
};
