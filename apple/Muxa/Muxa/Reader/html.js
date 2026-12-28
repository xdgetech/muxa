// Shows one HTML document in the sandboxed frame. The app calls show() again
// with the whole text when the file changes; the document then starts over.
function show(text) {
  frameArrows = "muxa:no-arrows";
  // After the doctype: a script before it would put the document in quirks mode.
  const doctype = /^\uFEFF?\s*(?:<\?xml[^>]*>\s*)?(?:<!--[\s\S]*?-->\s*)*<!doctype[^>]*>/i.exec(text);
  const at = doctype ? doctype[0].length : 0;
  document.getElementById("doc").srcdoc = text.slice(0, at) + watcher + text.slice(at);
}

// What the document last said of itself. It can only claim the arrows: the app
// moves to another file on the user's key press alone, never on a message.
let frameArrows = "muxa:no-arrows";
window.addEventListener("message", (event) => {
  if (event.source === document.getElementById("doc").contentWindow) frameArrows = event.data;
});

// The app asks at a key press, and moves to another file on false. Without a click
// the document has no focus and gets no keys, so the arrows are the app's.
// `inputsOnly`: iOS gives a page no keys outside an input, so a listener gets none.
function ownsArrows(inputsOnly) {
  if (document.activeElement !== document.getElementById("doc")) return false;
  return frameArrows === "muxa:input-arrows" || (!inputsOnly && frameArrows === "muxa:listener-arrows");
}

// Runs in the frame before the document's own scripts. The document takes the arrows
// while the focus is in an input, or in anything that listens for keys, as slides do.
function watchArrows(takesArrows) {
  const listening = new Set();
  let said = "muxa:no-arrows";
  function focused() {
    let element = document.activeElement;
    while (element && element.shadowRoot && element.shadowRoot.activeElement) element = element.shadowRoot.activeElement;
    return element;
  }
  function listens(element) {
    if (listening.has(window) || window.onkeydown || window.onkeyup) return true;
    for (let node = element || document.body; node; node = node.parentNode || node.host) {
      if (listening.has(node) || node.onkeydown || node.onkeyup) return true;
    }
    return false;
  }
  function say() {
    const element = focused();
    const now = takesArrows(element) ? "muxa:input-arrows" : listens(element) ? "muxa:listener-arrows" : "muxa:no-arrows";
    if (now !== said) window.parent.postMessage(now, "*");
    said = now;
  }
  const add = EventTarget.prototype.addEventListener;
  EventTarget.prototype.addEventListener = function addEventListener(type) {
    // A bare addEventListener() is the window's.
    const target = this || window;
    if (type === "keydown" || type === "keyup" || type === "keypress") {
      listening.add(target);
      say();
    }
    return add.apply(target, arguments);
  };
  for (const type of ["focusin", "focusout", "pointerup", "load"]) {
    // A moment later, when the focus is where it goes.
    add.call(window, type, () => setTimeout(say), true);
  }
  document.currentScript.remove();
}

const watcher = `<script>(${watchArrows})(${takesArrows})</script>`;
