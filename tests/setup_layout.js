// In an offscreen WebKit view at the minimum native size. Only render
// setup steps. No privilege, power, login or preference actions are sent.
(() => {
  const saved=st, panel=$("panel"), details=$("details");
  const check=(condition,why) => { if (!condition) throw Error(st.arch+" "+screen+": "+why); };
  const transition=panel.style.transition;
  panel.style.transition="none";
  try {
    for (const arch of ["arm64","x86_64"]) for (const stress of [false,true]) {
      st={...saved,startup:true,arch,step:"ready",desktop:{},
        otherManager:stress ? "A & B "+"LongName".repeat(10) : "Tana", message:stress ? "Could not open "+"file".repeat(350) : ""};
      for (const name of Object.keys(screens())) {
        const count=name==="rec" ? recSteps().length : 1;
        for (recIndex=0;recIndex<count;recIndex++) {
          show(name,{soft:true});
          const frame=panel.getBoundingClientRect();
          check(frame.top>=27 && frame.right<=innerWidth && frame.bottom<=innerHeight,"panel clipped");
          check(panel.scrollWidth<=panel.clientWidth+1 && details.scrollWidth<=details.clientWidth+1,"horizontal overflow");
          for (const button of panel.querySelectorAll(".actions button")) {
            const b=button.getBoundingClientRect();
            check(b.left>=frame.left && b.top>=frame.top && b.right<=frame.right && b.bottom<=frame.bottom,"action clipped");
          }
          if(stress) {
            check(details.tabIndex===0 && details.scrollHeight>details.clientHeight,"long errors need keyboard scrolling");
            details.scrollTop=details.scrollHeight;
            check($("msg").getBoundingClientRect().bottom<=details.getBoundingClientRect().bottom+1,"last line unreachable");
          }
          if(name==="style") {
            const button=document.querySelector('[data-style="keyboard"]');
            check(button.getBoundingClientRect().bottom<frame.top,"choice obscured by message");
            button.focus(); show(name,{soft:true});
            check(document.activeElement===button,"poll dropped keyboard focus");
          }
          if (name==="otherManager") check($("title").textContent.includes(st.otherManager),"app name shown incorrectly");
          if (["recReady","restart","otherManager"].includes(name)) {
            const action=panel.querySelector(".primary");
            let fired=false;
            action.onclick=()=>{ fired=true; };
            $("title").focus();
            window.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",cancelable:true}));
            check(!fired,"Return on a heading triggered a power or quit action");
            action.focus();
            const repeat=new KeyboardEvent("keydown",{key:"Enter",repeat:true,cancelable:true,bubbles:true});
            action.dispatchEvent(repeat);
            check(!fired && repeat.defaultPrevented, "key repeat allowed to activate the focused button");
          }
        }
        recIndex=0;
      }
    }
    return true;
  } finally {
    st=saved; recIndex=0;
    panel.style.transition=transition;
    show("settings",{soft:true});
  }
})();
