/* Landing page behaviour: the app viewer's slideshow and the copy buttons. No network, no storage. */
(function () {
  "use strict";

  /** How long each view stays up while the slideshow runs, matching the dot's fill animation in home.css. */
  var CYCLE_MS = 3500;
  /** How long a copy button keeps its result label before it goes back to "Copy". */
  var COPY_LABEL_MS = 2000;

  /** Runs the viewer: shows one view at a time, cycles through them, and stops once the visitor picks one. */
  function Viewer(root) {
    this.views = root.querySelectorAll(".vf-view");
    this.tabs = root.querySelectorAll(".vf-tab");
    this.dots = root.querySelectorAll(".vd button");
    this.now = 0;
    this.held = false;
    this.timer = null;
  }

  /** Shows the view at `index` and brings its tab and dot in step. */
  Viewer.prototype.show = function (index) {
    this.now = index;
    for (var i = 0; i < this.views.length; i++) this.views[i].hidden = i !== index;
    this.markTabs();
    this.markDots();
  };

  /** Lights the tab of the current view. The SQL screen has no tab and keeps Map lit, as in the app. */
  Viewer.prototype.markTabs = function () {
    var lit = this.now < this.tabs.length ? this.now : 0;
    for (var i = 0; i < this.tabs.length; i++) setCurrent(this.tabs[i], i === lit, "vf-tab vf-on", "vf-tab");
  };

  /** Stretches the dot of the current view, and freezes its fill once the visitor has picked a view. */
  Viewer.prototype.markDots = function () {
    var on = this.held ? "vd-on vd-held" : "vd-on";
    for (var i = 0; i < this.dots.length; i++) setCurrent(this.dots[i], i === this.now, on, "");
  };

  /** Starts the slideshow, unless the visitor asked for reduced motion. */
  Viewer.prototype.start = function () {
    var self = this;
    if (window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    this.timer = setInterval(function () { self.show((self.now + 1) % self.views.length); }, CYCLE_MS);
  };

  /** Stops the slideshow if it is running. */
  Viewer.prototype.stop = function () {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  };

  /** Shows the view the visitor chose and stops the slideshow, so it stays put while they look. */
  Viewer.prototype.pick = function (index) {
    this.stop();
    this.held = true;
    this.show(index);
  };

  /** Wires every tab and dot to pick its view. */
  Viewer.prototype.listen = function (root) {
    var self = this;
    root.addEventListener("click", function (event) {
      var button = event.target.closest("[data-pick]");
      if (button) self.pick(Number(button.getAttribute("data-pick")));
    });
  };

  /** Sets a button's class and aria-current for whether it is the current one. */
  function setCurrent(button, isCurrent, onClass, offClass) {
    button.className = isCurrent ? onClass : offClass;
    if (isCurrent) button.setAttribute("aria-current", "true");
    else button.removeAttribute("aria-current");
  }

  /** Shows a result on a copy button, then puts "Copy" back. */
  function flagCopy(button, label) {
    clearTimeout(button.copyTimer);
    button.textContent = label;
    button.copyTimer = setTimeout(function () { button.textContent = "Copy"; }, COPY_LABEL_MS);
  }

  /** Copies the command beside a copy button, and tells the visitor to select it when the browser refuses. */
  function copyCommand(button) {
    var text = button.closest(".way").querySelector(".cmd").textContent;
    var done = function () { flagCopy(button, "Copied"); };
    var blocked = function () { flagCopy(button, "Select and copy"); };
    try { navigator.clipboard.writeText(text).then(done, blocked); } catch (e) { blocked(); }
  }

  /** Starts the viewer and wires the copy buttons. */
  function init() {
    var root = document.querySelector(".viewer");
    if (root) {
      var viewer = new Viewer(root);
      viewer.listen(root);
      viewer.start();
    }
    document.addEventListener("click", function (event) {
      var button = event.target.closest("[data-copy]");
      if (button) copyCommand(button);
    });
  }

  init();
})();
