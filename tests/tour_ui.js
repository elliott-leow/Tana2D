// Drive the real WebKit preview with an explicit frame clock. A held drag
// must follow only the pointer, including when the display refreshes faster.
(() => {
  const verify = (ok, label) => { if (!ok) throw Error(label); };
  const request = window.requestAnimationFrame, cancel = window.cancelAnimationFrame;
  const el = document.createElement("div");
  el.style.cssText = "position:fixed;inset:0;width:760px;height:560px";
  document.body.appendChild(el);
  // Synthetic WebKit events cannot establish a system pointer capture.
  el.setPointerCapture = () => {};
  const frames = new Map();
  let next = 0, p;
  const tick = offset => {
    const callbacks = [...frames.values()]; frames.clear();
    callbacks.forEach(fn => fn(performance.now() + offset));
  };
  const pointer = (type, x, y, pointerId=1) => el.dispatchEvent(
    new PointerEvent(type, {pointerId, clientX:x, clientY:y, button:0, buttons:type==="pointerup"?0:1}));
  try {
    window.requestAnimationFrame = cb => { frames.set(++next, cb); return next; };
    window.cancelAnimationFrame = id => frames.delete(id);
    p = new Plane(el);
    tick(0);
    const initial = {...p.cam};
    pointer("pointerdown", 30, 30);
    pointer("pointermove", 50, 40);
    const held = {...p.cam};
    verify(Math.abs(held.x-initial.x+20/held.z)<1e-6, "preview pan must follow the pointer exactly");
    tick(16); tick(33); tick(50);
    verify(p.cam.x===held.x && p.cam.y===held.y, "preview drifts while a drag is held");
    verify(!frames.size, "stationary preview still requests display ticks");
    pointer("pointermove",90,60,2);
    verify(p.cam.x===held.x && p.cam.y===held.y, "unrelated pointer displaced preview");
    pointer("pointercancel",50,40);
    pointer("pointermove",90,80);
    tick(80);
    verify(p.cam.x===held.x && p.cam.y===held.y && !el.classList.contains("dragging"), "cancelled drag is still active");
    pointer("pointerdown",30,30);
    pointer("pointermove",45,30);
    pointer("lostpointercapture",45,30);
    const stopped = p.cam.x;
    tick(110);
    verify(p.cam.x===stopped && !el.classList.contains("dragging"), "lost capture flings preview");
    pointer("pointerdown",30,30);
    pointer("pointermove",50,30);
    pointer("pointerup",50,30);
    tick(130);
    const after = {...p.cam};
    el.dispatchEvent(new WheelEvent("wheel",{deltaY:25, cancelable:true}));
    tick(160);
    verify(p.cam.x===after.x && p.cam.z===after.z && Math.abs(p.cam.y-after.y-25/after.z)<1e-6,
      "plain scroll should pan without residual fling or zoom");
    verify(!frames.size, "idle preview loop");
    p.flyTo(p.overviewCam(), 50);
    tick(300);
    verify(p.isOverview() && !frames.size, "overview should settle and sleep");
    const menu = new MouseEvent("contextmenu", {cancelable:true, button:2});
    el.dispatchEvent(menu);
    tick(1400);
    verify(menu.defaultPrevented && !p.isOverview(), "right click should return to the focused preview");
    p.flyTo(p.overviewCam());
    p.destroy();
    verify(!frames.size, "removed preview still has a pending tick");
    // Returning before the outgoing scene fades must bind the new preview.
    const mode = style;
    style = "keyboard";
    show("tour1", {soft:true});
    const outgoing = plane;
    const saved = st;
    st = {...st, step:"ready", startup:true, desktop:{initialized:false}, tourShortcuts:{
      right:"ctrl+alt+l", left:"disabled", commands:"ctrl+cmd+k", "select-window-alt":"disabled", "select-window":"ctrl+j"}};
    show("done", {soft:true});
    verify(document.getElementById("body").textContent.includes("macOS desktop"), "explain desktop changes before starting");
    const sheet=document.getElementById("extra").textContent;
    verify(sheet.includes("⌃⌘K") && sheet.includes("Disabled") && sheet.includes("⌃⌥L"),"saved shortcuts on final screen");
    show("tour3", {soft:true});
    verify(plane.el !== outgoing.el && plane.el.closest(".scene")===document.querySelector("#stage").lastElementChild,
      "tour remounted on an outgoing scene");
    tick(1200);
    const previous = plane.focus;
    window.dispatchEvent(new KeyboardEvent("keydown", {key:"ArrowRight", ctrlKey:true, altKey:true, metaKey:true}));
    verify(plane.focus===previous && document.getElementById("body").textContent.includes("⌃⌥L"),"remapped direction must ignore old key");
    const oldReturn=new KeyboardEvent("keydown",{key:"Enter",metaKey:true,cancelable:true});
    window.dispatchEvent(oldReturn);
    verify(screen==="tour3" && !oldReturn.defaultPrevented, "modified return must not continue setup");
    window.dispatchEvent(new KeyboardEvent("keydown",{key:"¬", code:"KeyL",ctrlKey:true,altKey:true}));
    verify(plane.focus !== previous && tourDone.jump && document.getElementById("tour-feedback").textContent.includes(APPS[plane.focus].t),
      "keyboard navigation should announce and complete the last task");
    st=saved;
    const afterCustom=plane.focus;
    window.dispatchEvent(new KeyboardEvent("keydown", {key:"ArrowLeft", ctrlKey:true, altKey:true, metaKey:true}));
    verify(plane.focus!==afterCustom,"default direction did not resume");
    show("settings", {soft:true}); style = mode;
    verify(!frames.size && !document.getElementById("tour-feedback").textContent,"leaving the tour must clear its pending work");
    return true;
  } finally {
    if (p) p.destroy();
    el.remove();
    window.requestAnimationFrame = request;
    window.cancelAnimationFrame = cancel;
  }
})();
