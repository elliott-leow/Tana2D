// In an offscreen WebKit view at the minimum native size. Only render
// setup steps. No privilege, power, login or preference actions are sent.
(() => {
  const saved=st, savedStyle=style, oldAction=mock.act, panel=$("panel"), details=$("details");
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
    const requests=[];
    mock.act=(action,value,id)=>requests.push({action,value,id});
    const respond=(request,ok)=>window.tanaUpdate({...st,choiceResult:{...request,ok},message:ok ? "" : "Cannot save this choice."});
    st={...saved,step:"ready",startup:true,preview:false,busy:false,missing:[],message:"",choiceResult:{}};
    style="trackpad";
    show("style",{soft:true});
    const pick=()=>document.querySelector('[data-style="keyboard"]').click();
    pick(); pick();
    check(screen==="style" && requests.length===1 && style==="trackpad","double click or optimistic style change");
    respond({...requests[0],id:requests[0].id-1},true);
    check(screen==="style" && pendingChoice,"an older reply completed a newer request");
    respond(requests[0],false);
    check(screen==="style" && !pendingChoice && $("msg").textContent.includes("Cannot save") &&
      $("actions").textContent.includes("Keep Current"),"failed choice advanced or hid the error");
    pick(); respond(requests[1],true);
    check(screen==="login" && style==="keyboard","did not continue after successful retry");
    show("login",{soft:true});
    $("actions").querySelector(".primary").click();
    check(screen==="login" && requests[2].value===true,"login advanced without confirmation");
    respond(requests[2],false);
    check(screen==="login" && $("msg").textContent.includes("Cannot save"),"login failure hidden");
    $("actions").querySelector(".secondary").click();
    check(requests[3].value===false && screen==="login","login skip sent the wrong choice");
    respond(requests[3],true);
    check(screen==="tour1" && !pendingChoice,"login response did not advance");
    return true;
  } finally {
    st=saved; recIndex=0; mock.act=oldAction; pendingChoice=null; style=savedStyle;
    panel.style.transition=transition;
    show("settings",{soft:true});
  }
})();
