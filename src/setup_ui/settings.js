"use strict";

// The native controller owns the file and sends snapshots. Keep a small draft
// across tabs and polls so an external change cannot reset a control mid-edit.
const preferences = (() => {
  const sections = {
    general: ["General", "Choose how you focus windows and get started."],
    navigation: ["Navigation", "Adjust how you move around the workspace."],
    displays: ["Displays", "Select a screen to customize its controls."],
    appearance: ["Appearance", "Customize window borders and motion."],
    shortcuts: ["Shortcuts", "Select a shortcut to record new keys, disable it, or restore its default."],
    apps: ["App controls", "Choose how individual apps handle gestures and ⌘ Return."]
  };
  const paths = {
    displays: "M3 4h18v13H3zM8 21h8M12 17v4",
    general: "M3 6h4m4 0h10M3 18h10m4 0h4M3 12h12m4 0h2M7 4v4h4V4zM13 16v4h4v-4zM15 10v4h4v-4z",
    navigation: "M12 2v20M2 12h20M8 6l4-4 4 4M8 18l4 4 4-4M6 8l-4 4 4 4M18 8l4 4-4 4",
    appearance: "M12 21a9 9 0 1 1 9-9c0 4-3 4-5 4-1.5 0-2 .9-1.6 2.1.7 1.7-.2 2.9-2.4 2.9ZM7 12h.3M9 8h.3M14 7h.3M17 11h.3",
    shortcuts: "M4 5h16q2 0 2 2v10q0 2-2 2H4q-2 0-2-2V7q0-2 2-2ZM6 9h.2M10 9h.2M14 9h.2M18 9h.2M6 12h.2M10 12h.2M14 12h.2M18 12h.2M8 15h8",
    apps: "M3 5q0-2 2-2h14q2 0 2 2v14q0 2-2 2H5q-2 0-2-2zM3 8h18M9 8v13",
    tour: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0ZM10 8l6 4-6 4z",
    file: "M8 4H6q-1 0-1 2v3q0 3-3 3 3 0 3 3v3q0 2 1 2h2M16 4h2q1 0 1 2v3q0 3 3 3-3 0-3 3v3q0 2-1 2h-2",
    search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0Zm-2 5 6 6",
    mouse: "M5 9a7 7 0 0 1 14 0v6a7 7 0 0 1-14 0zM12 6v4",
    login: "M12 2v9M6 5a9 9 0 1 0 12 0",
    accessibility: "M14 4a2 2 0 1 1-4 0 2 2 0 1 1 4 0ZM3 8c6 1 12 1 18 0M10 9v5l-3 7M14 9v5l3 7",
    reset: "M3 4v6h6M3 10a9 9 0 1 1 2 8",
    down: "M6 9l6 6 6-6",
    next: "M9 6l6 6-6 6",
    check: "M4 12l5 5 11-11",
    plus: "M5 12h14M12 5v14",
    minus: "M5 12h14",
    lock: "M6 10h12v10H6zM8 10V7a4 4 0 0 1 8 0v3",
    app: "M3 6q0-3 3-3h12q3 0 3 3v12q0 3-3 3H6q-3 0-3-3zM3 9h18",
    outward: "M6 18 18 6H8M18 6v10"
  };
  const icon = name => `<svg aria-hidden="true" class="symbol" viewBox="0 0 24 24"><path d="${paths[name]}"/></svg>`;
  const logo = `<svg viewBox="0 0 40 40" aria-hidden="true">
    <defs><linearGradient id="tile" x2=".8" y2="1"><stop stop-color="#263761"/><stop offset="1" stop-color="#101429"/></linearGradient>
    <linearGradient id="rim" x2="1" y2="1"><stop stop-color="#61d2ff"/><stop offset="1" stop-color="#c99cff"/></linearGradient></defs>
    <rect x=".5" y=".5" width="39" height="39" rx="10" fill="url(#tile)" stroke="#ffffff28"/>
    <path d="M1 9h7v13H1M1 24h7v7H1M32 6h7v8h-7M32 16h7v14h-7M10 1h20v4H10M10 33h20v6H10" fill="#95acff44"/>
    <rect x="11" y="8" width="18" height="22" rx="3" fill="#26355c" stroke="url(#rim)" stroke-width="2.2"/>
    <path d="M12 14h16" stroke="#fff" opacity=".25"/><path d="M15 11.5h.1m3 0h.1m3 0h.1" stroke="#fff" stroke-linecap="round"/>
  </svg>`;

  // Key, title, description, fallback, and control (boolean, menu or range).
  const groups = {
    general: {
      "Window focus": [
        ["autofocus", "Window focus", "Click, hover, or focus after scrolling.", "off",
          {off:"Click to focus", "pointer-movement":"Follow pointer", "after-scroll":"After scrolling"}]],
      "Everyday controls": [
        ["mouseMode", "Mouse Mode", "⌘ + wheel to zoom. Drag with the wheel pressed to pan.", false, "mouse"],
        ["keyboardMode", "Keyboard & VoiceOver", "Reduce motion and use click focus. Open commands with ⌃⌘P.", false, "accessibility"],
        ["login", "Open at login", "Start Tana2D when you sign in. Changes immediately.", false, "login"]]
    },
    navigation: {
      "Mouse & trackpad": [
        ["gestureActivation", "Workspace gestures", "Outside the workspace view, activate gestures directly or hold Fn.", "unmodified", {unmodified:"Always", fn:"Hold Fn / Globe"}],
        ["wheelZoomDirection", "Wheel zoom direction", "Sets zoom while browsing and with Command. App scrolling stays unchanged.", "device", {device:"Automatic", follow:"Follow scrolling", reverse:"Reverse scrolling"}],
        ["invertCommandWheel", "Reverse ⌘ + wheel only", "Change Command wheel zoom without changing the browsing wheel.", false],
        ["wheelGain", "Wheel zoom speed", "Applies to ⌘ + wheel and to the wheel while browsing.", 1, [.4,3,.05]],
        ["swipeGain", "Trackpad pan speed", "", 1.15, [.4,3,.05]],
        ["pinchGain", "Pinch zoom speed", "", 1.35, [.4,3,.05]],
        ["panMomentum", "Momentum", "Let the workspace coast after you lift your fingers.", true],
        ["haptics", "Trackpad feedback", "Use haptics on supported trackpads.", true]],
      "Centering": [
        ["autoCenter", "Auto-center windows", "Center the window under the pointer at 100% wheel zoom and finish nearby pans.", true],
        ["autoCenterDistance", "Pan centering distance", "Applies when a pan approaches a window’s center.", 200, [20,400,5,"pt"]]],
      "Drag to the edge": [
        ["edgePanDelay", "Wait before moving", "Start panning after holding a drag at the screen edge.", .18, [0,.8,.01,"ms"]],
        ["edgePanSensitivity", "Edge pan speed", "Applies to windows and items dragged between apps.", 1, [.25,3,.05]]]
    },
    appearance: {
      "Window borders": [
        ["border.enabled", "Window borders", "Auto yields to other border tools.", null, {auto:"Automatic", true:"Always on", false:"Off"}]],
      "Border style": [
        ["border.width", "Thickness", "", 2, [.5,12,.5,"pt"]],
        ["border.radius", "Corner radius", "", 12, [0,40,1,"pt"]],
        ["border.active", "Focus color", "Gradient start", "#66b8ff", "color"],
        ["border.activeEnd", "Gradient end", "Use the same color for a solid line.", "#b58cff", "color"],
        ["border.inactive", "Inactive windows", "Set opacity to zero to hide.", "#ffffff24", "color"],
        ["border.travel", "Animate focus changes", "Move the border between windows.", true]],
      "Workspace": [
        ["motionStrength", "Motion", "Set to zero to reduce motion. Respects macOS Reduce Motion.", 1, [0,1,.05]],
        ["windowLabels", "Show window labels below", "Show app icons and names when zoomed out.", .6, [0,1,.05]],
        ["hud", "On-screen hints", "Show workspace controls and status messages.", true]]
    },
    shortcuts: {
      "Return and keypad Enter": [
        ["maximizeReturn", "⌘ ⇧ Return to fill the screen", "Press again to restore the focused window and its neighbors.", true],
        ["desktopTerminal", "⌘ Return over empty space", "Open a terminal on the display under the pointer.", true],
        ["autoTerminal", "⌘ Return in apps", "Open a terminal when the focused app has no matching menu shortcut. Firefox opens a terminal except in Google Docs. Set exceptions in App controls.", true]]
    },
    apps: {
      "Two-finger pinch": [["pinchApps", "Two-finger pinch", "Pinch to zoom inside specific applications.", []]],
      "Mouse Mode": [["mouseApps", "Mouse Mode exceptions", "Use middle button and Command-wheel inside specific applications.", []]],
      "Command Return": [
        ["terminalApps", "Open a terminal with ⌘ Return", "Override an app’s own shortcut, even with automatic detection off.", []],
        ["appReturnApps", "Keep ⌘ Return in the app", "Protect commands that don’t appear in the app’s menus.", []]]
    }
  };
  const commands = {
    "Essentials": {commands:"Open command palette", "select-window":"Show workspace", "select-window-alt":"Show workspace (alternate)", "spring-browse":"Hold to browse", "find-window":"Find window", previous:"Previous window", pause:"Pause or resume Tana2D"},
    "Focus & zoom": {left:"Focus left", right:"Focus right", up:"Focus above", down:"Focus below", center:"Center window", "fit-focused":"Fit focused window", "actual-size":"Return to 100%", home:"Return to origin"},
    "Arrange windows": {"move-left":"Move left", "move-right":"Move right", "move-up":"Move up", "move-down":"Move down", maximize:"Fill screen", fullscreen:"Toggle full screen", "tile-screen":"Tile windows on screen", tidy:"Tidy up windows", "preset-width":"Cycle window width", float:"Float or tile", "float-alt":"Float or tile (alternate)", undo:"Undo arrangement", redo:"Redo arrangement"},
    "Selection": {"mark-window":"Select or deselect window", "group-windows":"Group or ungroup windows", "clear-marks":"Clear selection", "tile-marked":"Tile selected windows"},
    "Saved views & history": {"view-back":"Go back", "view-forward":"Go forward", "save-view":"Save view", "recall-view":"Recall view", "return-window":"Return summoned window"},
    "Apps & system": {close:"Close window", terminal:"New terminal", browser:"Open browser", "reload-config":"Reload settings file"}
  };
  const fields = new Map();
  fields.set("desktop",{key:"desktop",section:"general",title:"macOS desktop",hint:"Wallpaper click to show desktop, dragging to edges and window tiling."});
  for (const [section, lists] of Object.entries(groups)) {
    for (const [group, list] of Object.entries(lists)) for (const [key, title, hint, fallback, type] of list)
      fields.set(key, {key, title, hint, fallback, type, group, section});
  }
  for (const [group, list] of Object.entries(commands)) for (const [action, title] of Object.entries(list)) {
    const key = "shortcut:" + action;
    fields.set(key, {key, action, title, group, section:"shortcuts"});
  }

  let state, section = "general", draft = new Map(), pending = null, closeAfterSave = false;
  let message = "", recording = null, focused = 1, appTarget = "pinchApps";
  const appInfo = new Map();
  const root = () => $("preferences");
  const search = () => $("pref-search");
  const same = (a,b) => JSON.stringify(a) === JSON.stringify(b);
  const keyboardSettings = () => state.keyboardSettings || {autofocus:"off", motionStrength:0, haptics:false};
  const keyboardShortcuts = () => state.keyboardShortcuts || {commands:"ctrl+cmd+p", close:"ctrl+shift+alt+cmd+q", float:"ctrl+shift+alt+cmd+space", "float-alt":false};
  const shortcut = key => fields.get(key).action;
  const managed = key => shortcut(key) ? Object.hasOwn(keyboardShortcuts(),shortcut(key)) : Object.hasOwn(keyboardSettings(),key);
  const preset = key => shortcut(key) ? keyboardShortcuts()[shortcut(key)] : keyboardSettings()[key];
  const inProfile = key => managed(key) && (!state.keyboardMode || same(raw(key),preset(key)));
  const locked = key => inProfile(key) && value("keyboardMode");
  function raw(key) {
    const config = state.configuration || {}, settings = config.settings || {};
    const {uuid,setting}=fields.get(key);
    if (uuid) {
      const displays=settings.displays || {};
      const actual=Object.hasOwn(displays,uuid) ? uuid : Object.keys(displays).find(id=>id.toLowerCase()===uuid.toLowerCase());
      return displays[actual]?.[setting];
    }
    if (shortcut(key)) return config.shortcuts?.[shortcut(key)];
    if (key.startsWith("border.")) return settings.border?.[key.slice(7)];
    return settings[key];
  }
  function fallback(key) {
    const {uuid,setting}=fields.get(key);
    if (uuid && setting!=="pointerHighlight") return value(setting);
    if (shortcut(key)) return state.shortcutDefaults[shortcut(key)];
    if (key==="desktopTerminal") return value("shortcut:terminal")!=="disabled";
    if (key==="autoTerminal") return value("desktopTerminal") && value("shortcut:terminal")!=="disabled";
    if (key==="maximizeReturn") return value("shortcut:maximize")!=="disabled";
    if (key === "pinchApps") return state.pinchDefaults;
    if (key === "border.activeEnd" && (draft.has("border.active") ? draft.get("border.active").value : raw("border.active")) != null)
      return value("border.active");
    return fields.get(key).fallback;
  }
  function value(key) {
    if (key === "login") return state.loginEnabled;
    if (key === "keyboardMode") return draft.get(key)?.value ?? state.keyboardMode;
    const action = shortcut(key);
    let current = raw(key);
    if (locked(key)) current = preset(key);
    else {
      if (state.keyboardMode && inProfile(key)) {
        const restore = state.configuration?.settings?.keyboardModeRestore;
        current = (action ? restore?.shortcuts?.[action] : restore?.settings?.[key]) ?? undefined;
      }
      if (draft.has(key)) current = draft.get(key).value ?? undefined;
    }
    if (action) {
      if (current===null || current===false || (typeof current==="string" && current.trim().toLowerCase()==="disabled")) return "disabled";
      return validBinding(current) ? current : fallback(key);
    }
    if (fields.get(key).section==="apps") return Array.isArray(current) ? current : fallback(key);
    const type=fields.get(key).type;
    if (Array.isArray(type) && (typeof current!=="number" || !Number.isFinite(current) || current<type[0] || current>type[1])) return fallback(key);
    if ((type===undefined || type==="mouse" || type==="accessibility") && typeof current!=="boolean") return fallback(key);
    if (key==="border.enabled" && current!==undefined && typeof current!=="boolean") return true;
    if (key==="autofocus" && current!=null) {
      const focus=typeof current==="string" ? current.trim().toLowerCase() : "";
      return ["off","pointer-movement","after-scroll"].includes(focus) ? focus : "off";
    }
    if (key==="gestureActivation" && current!=null) {
      const activation=typeof current==="string" && current.length ? current.toLowerCase() : "unmodified";
      return activation==="unmodified" ? "unmodified" : "fn";
    }
    if (type && typeof type==="object" && !Array.isArray(type) && current!=null && !Object.hasOwn(type,String(current))) return fallback(key);
    return current ?? fallback(key);
  }
  function stage(key, next, automatic=false) {
    const existing = draft.get(key);
    draft.delete(key);
    if (next === null ? raw(key) !== undefined || (managed(key) && state.keyboardMode) : !same(value(key),next)) {
      draft.set(key,{value:next, original:existing ? existing.original : raw(key) ?? null, automatic});
    }
    message = "";
  }
  function reset() {
    draft.clear(); pending = recording = state = null;
    section = "general"; message = ""; closeAfterSave = false;
    root().replaceChildren();
  }

  function build() {
    root().innerHTML = `
      <aside id="pref-side">
        <div class="brand">${logo}<div>Tana2D<small>Settings</small></div></div>
        <label class="finder">${icon("search")}<input type="search" id="pref-search" placeholder="Search settings" aria-label="Search settings and shortcuts" autocomplete="off" spellcheck="false"><span>⌘F</span></label>
        <nav aria-label="Settings">${Object.entries(sections).map(([name,[title]]) =>
          `<button data-tab="${name}">${icon(name)}${title}</button>`).join("")}</nav>
        <div class="side-tools">
          <button data-task="tour">${icon("tour")}Quick tour</button>
          <button data-task="file" title="${esc(state.configPath || "Open config.json")}">${icon("file")}Settings file${icon("outward")}</button>
          <div class="build">Tana2D ${esc(state.version)}</div>
        </div>
      </aside>
      <div id="pref-main">
        <main id="pref-scroll" aria-labelledby="pref-heading"><div id="pref-content"></div></main>
        <footer>
          <div id="pref-status" role="status" aria-live="polite"></div>
          <button class="plain" id="pref-revert" data-task="revert">Revert</button>
          <button class="primary-action" id="pref-apply" data-task="save" title="Save changes (⌘S)">Save changes</button>
        </footer>
      </div>
      <dialog id="pref-dialog" aria-labelledby="dialog-title"></dialog>`;
    root().onclick = click;
    root().oninput = input;
    root().onchange = change;
    $("pref-dialog").oncancel = () => { recording=null; send("recording",false); };
    search().addEventListener("search", () => render(true));
  }

  function selector(field) {
    const v = String(value(field.key) ?? "auto");
    return `<div class="picker"><select data-field="${field.key}" aria-label="${field.title}" ${locked(field.key) ? "disabled" : ""}>
      ${Object.entries(field.type).map(([k,title]) => `<option value="${k}" ${v===k ? "selected" : ""}>${title}</option>`).join("")}
    </select>${icon("down")}</div>`;
  }
  // A tiny interactive workspace. It never sends pan, scroll or focus events
  // to the real desktop and has no animation loop when the window is idle.
  function preview(key) {
    const field = fields.get(key);
    return `<div class="sample" data-row="${key}">
      <svg class="landscape" aria-hidden="true" viewBox="0 0 660 178" preserveAspectRatio="none">
        <defs>
          <linearGradient id="skyline" x1="0" y1="0" x2="1" y2=".24"><stop stop-color="#24264e"/><stop offset=".55" stop-color="#49469a"/><stop offset="1" stop-color="#9281ec"/></linearGradient>
          <radialGradient id="dawn"><stop stop-color="#ffd1b5"/><stop offset=".45" stop-color="#ffacd0" stop-opacity=".68"/><stop offset="1" stop-color="#ac83ff" stop-opacity="0"/></radialGradient>
          <linearGradient id="ridge" x1="0" y1="0" x2="1" y2=".35"><stop stop-color="#323269"/><stop offset="1" stop-color="#8668ce"/></linearGradient>
          <linearGradient id="near" x1="0" y1="1" x2="1" y2="0"><stop stop-color="#1c214b"/><stop offset="1" stop-color="#42409a"/></linearGradient>
        </defs>
        <path fill="url(#skyline)" d="M0 0h660v178H0z"/>
        <ellipse cx="556" cy="118" rx="335" ry="157" fill="url(#dawn)"/>
        <path fill="#e0adfa" opacity=".54" d="M200 155Q350 43 410 65T570 70Q628 48 660 52V178H200Z"/>
        <path fill="url(#ridge)" d="M0 145Q160 155 259 104T390 90T548 90T660 71V178H0Z"/>
        <path fill="#554eac" d="M0 123Q125 118 225 143T418 113T590 105L660 83V178H0Z"/>
        <path fill="url(#near)" d="M0 107C145 137 144 180 303 151S451 113 555 129Q596 134 660 94V178H0Z"/>
        <path fill="#292d70" d="M0 178H660V121C553 109 562 168 449 143S265 200 0 145Z"/>
        <path fill="#1c2054" d="M435 178C528 132 599 186 660 151V178Z"/>
        <path d="M235 34h.1M274 57h.1M320 21h.1M418 32h.1M512 21h.1M571 37h.1M631 19h.1M185 22h.1" stroke="#ffffff98" stroke-width="2" stroke-linecap="round"/>
      </svg>
      <div class="sample-caption">
        <h2>${field.title}</h2><p id="sample-hint"></p>${selector(field)}
      </div>
      <div class="mini-desktop" role="group" aria-label="Preview window focus">
        ${["Notes","Photos","Editor"].map((name,index)=>`<button class="sample-window" data-demo="${index}" aria-label="Focus ${name} preview">
          <span class="window-face"><i></i>${index===1 ?
            `<svg viewBox="0 0 156 76" preserveAspectRatio="xMidYMid slice" aria-hidden="true">
              <defs><linearGradient id="sunset" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#786dc8"/><stop offset=".63" stop-color="#ffb6a3"/><stop offset="1" stop-color="#f8ca98"/></linearGradient></defs>
              <path fill="url(#sunset)" d="M0 0h156v76H0z"/>
              <circle cx="101" cy="34" r="13" fill="#fff2c6"/>
              <path fill="#a16c99" d="M0 37l13-8 17 8 19-8 40 22 42-21 25 14v32H0z"/>
              <path fill="#55538d" d="M0 23l9-4 30 22 14-5 26 16 19-1 24-11 9 1 25-18v53H0z"/>
              <path fill="#39396e" d="M0 37l17 3 28 14 29 5 28-3 22-7 32-12v39H0z"/>
              <path fill="#f2aca5" d="M34 56H120L78 76H56z"/><path stroke="#ffe3b7" d="M77 59h23m-36 3h20m-22 5h15"/>
              <path fill="#222751" d="M0 43l23 8 24 2 30 7-26 3 29 7-14 6H0zm156-2-15 7-20 3-22 9 22 2-28 4-20 10h83z"/>
            </svg>` : "<b></b><b></b><b></b><b></b><b></b>"}
          </span></button>`).join("")}
      </div>
    </div>`;
  }
  function paintPreview() {
    const sample = root().querySelector(".sample");
    if (!sample) return;
    const show = value("border.enabled") !== false;
    const focus = value("autofocus");
    $("sample-hint").textContent = section === "appearance" ? fields.get("border.enabled").hint :
      locked("autofocus") ? "Managed by keyboard mode." :
      focus === "pointer-movement" ? "Move over a window to try it." : focus === "after-scroll" ? "Scroll over a window to try it." : "Click a window to try it.";
    for (const [name, key] of [["start","active"],["end","activeEnd"],["dim","inactive"]]) {
      const color = value("border."+key);
      if (validHex(color)) sample.style.setProperty("--"+name,color);
    }
    sample.style.setProperty("--width", (show ? Number(value("border.width")) : 0)+"px");
    sample.style.setProperty("--corner", Number(value("border.radius"))+"px");
    sample.querySelectorAll("[data-demo]").forEach((el,index) => {
      el.setAttribute("aria-pressed", index===focused);
      el.onpointerenter = () => { if (focus==="pointer-movement" && focused!==index) { focused=index; paintPreview(); } };
      el.onwheel = e => { if (focus==="after-scroll") { e.preventDefault(); focused=index; paintPreview(); } };
    });
  }

  const validHex = color => /^#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(color);
  function channels(color) {
    const raw = validHex(color) ? color.slice(1) : "ffffff";
    const hex = raw.length<=4 ? [...raw].map(c=>c+c).join("") : raw;
    return ["#"+hex.slice(0,6),parseInt(hex.slice(6) || "ff",16)];
  }
  function colorControl({key,title}) {
    const [rgb,alpha] = channels(value(key));
    return `<div class="colors">
      <input type="color" data-color="${key}" aria-label="Pick ${title}" value="${rgb}">
      <input type="text" data-hex="${key}" aria-label="${title} hex code" maxlength="9" spellcheck="false" value="${esc(value(key))}">
      <input type="range" data-alpha="${key}" min="0" max="255" value="${alpha}" aria-label="${title} opacity">
      <output>${Math.round(alpha*100/255)}%</output>
    </div>`;
  }
  function units(n, suffix) {
    if (suffix==="ms") return Math.round(n*1000)+" ms";
    return suffix ? Number(n)+" "+suffix : Math.round(n*100)+"%";
  }
  function control(field) {
    const {key,title,type} = field, v = value(key);
    if (field.action) return `<button data-record="${key}" class="binding" aria-label="Change ${title}, ${esc(v)}" ${locked(key) ? "disabled" : ""}>${keyCaps(v)}</button>`;
    if (type==="color") return colorControl(field);
    if (Array.isArray(type)) {
      const [min,max,step,suffix] = type;
      return `<div class="range"><input type="range" min="${min}" max="${max}" step="${step}" value="${esc(v)}" data-field="${key}" aria-label="${title}" aria-valuetext="${units(v,suffix)}" ${locked(key) ? "disabled" : ""}><output>${units(v,suffix)}</output></div>`;
    }
    if (typeof type==="object") return selector(field);
    return `<button data-switch="${key}" role="switch" aria-checked="${!!v}" aria-label="${title}" ${key==="invertCommandWheel" ? 'aria-describedby="command-wheel-hint"' : ""} ${locked(key) || (key==="login" && state.preview) ? "disabled" : ""}></button>`;
  }
  function commandWheelHint() {
    const direction=value("wheelZoomDirection"), invert=value("invertCommandWheel");
    if (direction==="device") return `Hold ⌘ and roll forward to zoom ${invert ? "out" : "in"}.`;
    if (direction==="reverse" && invert) return "The two reversals cancel. ⌘ + wheel follows macOS scrolling.";
    return (direction==="reverse" || invert) ? "⌘ + wheel zooms opposite to macOS scrolling." : "⌘ + wheel follows macOS scrolling.";
  }
  function updateWheelHint() {
    const hint=$("command-wheel-hint");
    if (hint) hint.textContent=commandWheelHint();
  }
  function row(field) {
    const {key,type,title} = field;
    const custom = key==="keyboardMode" && value(key) && [...fields.keys()].some(k=>managed(k) && !inProfile(k));
    const hint = custom ? "Custom profile. Your focus, motion and shortcut overrides are preserved." :
      locked(key) ? "Managed by keyboard mode" : key==="login" && state.loginNeedsApproval ? "Allow Tana2D in System Settings → Login Items." : field.hint;
    return `<div class="setting" data-row="${key}">
      ${paths[type] ? `<span class="tray">${icon(type)}</span>` : ""}
      <div class="caption"><label>${title}</label>${key==="invertCommandWheel" ? `<small id="command-wheel-hint" aria-live="polite">${commandWheelHint()}</small>` : hint ? `<small>${hint}</small>` : ""}</div>
      ${locked(key) ? icon("lock") : ""}${control(field)}
    </div>`;
  }

  const knownApps = {"com.apple.Maps":"Maps","com.apple.Preview":"Preview","com.apple.Photos":"Photos","com.apple.freeform":"Freeform","com.google.GoogleEarthPro":"Google Earth Pro","com.figma.Desktop":"Figma","com.bohemiancoding.sketch3":"Sketch","com.apple.Safari":"Safari"};
  function appList(key) {
    const pinch = key === "pinchApps", mouse = key === "mouseApps";
    const title = pinch ? "Pinch inside these apps" : mouse ? "Mouse controls inside these apps" : fields.get(key).title;
    const empty = pinch ? "Two-finger pinch zooms the workspace in every app." : mouse ? "Mouse Mode controls work in every app." : "No overrides";
    const hint = pinch ? "Three fingers always zoom the workspace." : mouse ? "At 100%, middle button and ⌘ + wheel go to these apps outside workspace browsing." : fields.get(key).hint;
    const apps = value(key).filter(id => typeof id==="string");
    const missing = apps.filter(id => !appInfo.has(id));
    if (native && missing.length && !state.preview) {
      missing.forEach(id => appInfo.set(id,{}));
      send("describeApps",missing);
    }
    return `<section data-row="${key}"><div class="section-title"><h2>${title}</h2>
      <button class="small" data-task="choose" data-app-target="${key}" ${state.preview ? "disabled" : ""}>${icon("plus")}Add app…</button></div>
      <div class="group">${apps.map((id,i) => {
        const info = appInfo.get(id);
        const name = info?.name || knownApps[id] || id.split(".").pop();
        return `<div class="setting app-line">
          ${info?.image ? `<img width="32" height="32" alt="" src="data:image/png;base64,${info.image}">` : `<span class="tray">${icon("app")}</span>`}
          <div class="caption"><label>${esc(name)}</label><small>${esc(id)}</small></div>
          <button class="remove" data-remove="${i}" data-app-target="${key}" title="Remove ${esc(name)}" aria-label="Remove ${esc(name)}">${icon("minus")}</button>
        </div>`;
      }).join("") || `<div class="empty">${empty}</div>`}</div>
      <div class="app-note"><span>${hint}</span><button class="plain" data-task="manual" data-app-target="${key}">Add by bundle ID…</button></div></section>`;
  }
  function describeApps(info) {
    for (const [id,data] of Object.entries(info)) appInfo.set(id,data);
    if (section==="apps" && !search().value) render(false);
  }
  function addApp(id) {
    id=id.trim();
    if (!id || /\s/.test(id)) return "Enter a bundle ID without spaces.";
    const list=value(appTarget).filter(item => typeof item === "string");
    const matches=item=>typeof item==="string" && item.toLowerCase()===id.toLowerCase();
    const other={terminalApps:"appReturnApps",appReturnApps:"terminalApps"}[appTarget];
    if (other && value(other).some(matches)) {
      message=`Remove this app from “${fields.get(other).title}” first.`; status(); return message;
    }
    if (other ? list.some(matches) : list.includes(id)) { message="That app is already in the list."; status(); return message; }
    stage(appTarget,[...list,id]);
    render(false);
    root().querySelector(`[data-row="${appTarget}"] .app-line:last-child`)?.scrollIntoView({block:"nearest"});
    return "";
  }

  function render(top) {
    const query = search().value.toLowerCase().trim();
    const [title,description] = sections[section];
    $("pref-content").dataset.page = query ? "search" : section;
    let html = "", count=0;
    for (const el of root().querySelectorAll("[data-tab]")) {
      if (!query && el.dataset.tab===section) el.setAttribute("aria-current","page"); else el.removeAttribute("aria-current");
    }
    if (query) {
      const parts = query.split(/\s+/);
      for (const [tab,[name]] of Object.entries(sections)) {
        const matches = [...fields.values()].filter(field => {
          if (field.section!==tab) return false;
          const apps = tab==="apps" ? value(field.key).filter(id => typeof id === "string") : [];
          const names = [...apps,...apps.map(id => appInfo.get(id)?.name || knownApps[id])];
          if (field.uuid && !state.screens.some(s=>s.uuid===field.uuid)) return false;
          const words = [name,field.setting || field.key,field.screen,field.uuid && "monitor",field.group,field.title,field.hint,field.action && value(field.key),...names].join(" ").toLowerCase();
          return parts.every(word => words.includes(word));
        });
        count+=matches.length;
        if (matches.length) html+=`<h2>${name}</h2><div class="group">${matches.map(f =>
          `<button class="match" data-jump="${f.key}">${f.title}${f.screen ? " · "+esc(f.screen) : ""}${f.action ? keyCaps(value(f.key)) : ""}${icon("next")}</button>`).join("")}</div>`;
      }
      if (!count) html='<div class="empty">No matching settings. Try “border”, “mouse” or an app name.</div>';
    } else if (section==="apps") html = ["pinchApps","mouseApps","terminalApps","appReturnApps"].map(appList).join("");
    else if (section==="displays") html=displayList();
    else {
      if (section==="general" || section==="appearance") html=preview(section==="general" ? "autofocus" : "border.enabled");
      const lists = new Map();
      for (const field of fields.values()) {
        if (field.section!==section || ["autofocus","border.enabled","desktop"].includes(field.key)) continue;
        if (!lists.has(field.group)) lists.set(field.group,[]);
        lists.get(field.group).push(row(field));
      }
      if (section==="general") lists.get("Everyday controls").push(desktopOptions());
      for (const [name,rows] of lists) html+=`<h2>${name}</h2><div class="group">${rows.join("")}</div>`;

    }
    const active = document.activeElement;
    const focusedKey = active?.closest("[data-row]")?.dataset.row;
    const focusAttribute=["field","hex","color","alpha","switch","record"].find(name=>active?.dataset?.[name]!==undefined);
    const focusValue=focusAttribute && active.dataset[focusAttribute];
    const selection=active?.type==="text" ? [active.selectionStart,active.selectionEnd] : null;
    const scroll = $("pref-scroll").scrollTop;
    $("pref-content").innerHTML = `<header><div>
        <h1 id="pref-heading" tabindex="-1">${query ? "Search results" : title}</h1>
        <p>${query ? count+" matching "+(count===1 ? "setting" : "settings") : description}</p>
      </div>${query ? "" : `<button class="plain" data-task="defaults" title="Restore defaults for ${title}">${icon("reset")}Restore defaults</button>`}</header>
      ${state.canStart || state.preview ? "" : '<button class="warning" data-task="repair">Tana2D needs attention. Open setup…</button>'}
      ${html}`;
    paintPreview();
    status();
    $("pref-scroll").scrollTop = top ? 0 : scroll;
    if (!top && focusedKey) {
      const target=focusAttribute && [...root().querySelectorAll(`[data-${focusAttribute}]`)].find(el=>el.dataset[focusAttribute]===focusValue && !el.disabled);
      if (target) {
        target.focus({preventScroll:true});
        if (selection && target.type==="text") target.setSelectionRange(...selection);
      } else focusRow(focusedKey, false);
    }
  }
  function focusRow(key, reveal=true) {
    const el = root().querySelector(`[data-row="${key}"]`);
    if (!el) return;
    if (reveal) el.scrollIntoView({block:"center"});
    const target=el.querySelector("input:enabled, select:enabled, button:enabled");
    if (target) target.focus({preventScroll:true});
    if (reveal) {
      el.classList.add("located");
      setTimeout(() => el.classList.remove("located"),1400);
    }
  }
  function navigate(tab, key) {
    search().value = "";
    section=tab;
    render(true);
    if (key) focusRow(key);
    else $("pref-heading").focus({preventScroll:true});
  }

  const modifiers = ["fn","ctrl","alt","shift","cmd"];
  const aliases = {option:"alt",command:"cmd",control:"ctrl",function:"fn",enter:"return",esc:"escape"};
  const symbols = {fn:"fn",ctrl:"⌃",alt:"⌥",shift:"⇧",cmd:"⌘",left:"←",right:"→",up:"↑",down:"↓",space:"Space",return:"↩",escape:"Esc",delete:"⌫",tab:"⇥"};
  function keys(chord) {
    const rawMod = state?.configuration?.settings?.mod;
    const configured = typeof rawMod === "string" ? rawMod.toLowerCase().split("+").map(p=>aliases[p.trim()] || p.trim()) : [];
    const mod = configured.length && configured.every(p=>["ctrl","alt","shift","cmd"].includes(p)) ? configured : ["alt","cmd"];
    const parts = String(chord).toLowerCase().split("+").flatMap(p => p.trim()==="mod" ? mod : p.trim()).map(p=>aliases[p] || p);
    return [...modifiers.filter(m=>parts.includes(m)), ...parts.filter(k=>!modifiers.includes(k))];
  }
  // macOS always tags arrow and function keys with Function, making their
  // Fn variants overlap the same unmodified physical key.
  const implicitFunctionCodes={left:123,right:124,down:125,up:126,f1:122,f2:120,f3:99,f4:118,f5:96,f6:97,f7:98,f8:100,f9:101,f10:109,f11:103,f12:111,f13:105,f14:107,f15:113,f16:106,f17:64,f18:79,f19:80,f20:90};
  const keyCodes={a:0,s:1,d:2,f:3,h:4,g:5,z:6,x:7,c:8,v:9,b:11,q:12,w:13,e:14,r:15,y:16,t:17,
    1:18,2:19,3:20,4:21,6:22,5:23,"=":24,9:25,7:26,"-":27,8:28,0:29,"]":30,o:31,u:32,"[":33,i:34,p:35,return:36,
    l:37,j:38,"'":39,k:40,";":41,"\\":42,",":43,"/":44,n:45,m:46,".":47,tab:48,space:49,delete:51,escape:53,...implicitFunctionCodes};
  function validBinding(chord) {
    if (typeof chord!=="string" || chord.split("+").some(part=>!part.trim())) return false;
    const parts=keys(chord), key=parts.pop();
    if (!parts.every(part=>modifiers.includes(part))) return false;
    if (Object.hasOwn(keyCodes,key)) return true;
    const match=/^keycode:\s*(\d+)$/.exec(key || "");
    return !!match && Number(match[1])<=127;
  }
  function bindingIdentity(chord) {
    const parts=keys(chord), key=parts.pop();
    const code=key?.startsWith("keycode:") ? Number(key.slice(8)) : keyCodes[key];
    const implicit=Object.values(implicitFunctionCodes).includes(code);
    return [...parts.filter(p=>!(implicit && p==="fn")), code===undefined ? key : code];
  }
  function keyCaps(chord) {
    if (chord==="disabled") return '<span class="muted">Disabled</span>';
    return keys(chord).map(k=>`<kbd>${esc(symbols[k] || k.toUpperCase())}</kbd>`).join("");
  }
  function matchesShortcut(e,chord) {
    if (!chord || chord==="disabled" || e.isComposing) return false;
    const parts=keys(chord), key=parts.pop();
    if (e.ctrlKey!==parts.includes("ctrl") || e.altKey!==parts.includes("alt") ||
        e.shiftKey!==parts.includes("shift") || e.metaKey!==parts.includes("cmd")) return false;
    if (!Object.hasOwn(implicitFunctionCodes,key) && e.getModifierState("Fn")!==parts.includes("fn")) return false;
    // With Option, e.key may be a composed character. Use the same physical
    // letter as the native shortcut when the browser supplies a code.
    const code=e.code || e.key;
    const named={Enter:"return",Space:"space"," ":"space",Backspace:"delete",Minus:"-",Equal:"=",
      BracketLeft:"[",BracketRight:"]",Backslash:"\\",Quote:"'",Semicolon:";",Comma:",",Period:".",Slash:"/"};
    const actual=named[code] || code.replace(/^(Key|Digit|Arrow)/,"").toLowerCase();
    return actual===key;
  }
  function dialog(title, body, buttons) {
    const modal=$("pref-dialog");
    modal.innerHTML=`<h2 id="dialog-title">${esc(title)}</h2>${body}
      <div role="alert" id="dialog-error"></div>
      <div class="dialog-buttons">${buttons.map(([task,label,style])=>`<button data-task="${task}" class="${style || "small"}">${label}</button>`).join("")}</div>`;
    modal.showModal();
  }
  function dismiss() {
    if (recording) send("recording",false);
    recording=null;
    $("pref-dialog").close();
  }
  function record(key) {
    recording=key;
    dialog(fields.get(key).title,`<p>Press a new combination. Include Control, Option or Command, or use a function key.</p>
      <div id="record-keys">${keyCaps(value(key))}</div>
      <p id="shortcut-hint" aria-live="polite"></p>
      <details><summary>Enter keys by name</summary><input id="chord" type="text" aria-label="Shortcut keys" spellcheck="false" placeholder="ctrl+alt+cmd+p"></details>`,
      [["default","Use default"],["disable","Disable"],["cancel","Cancel"],["assign","Set shortcut","primary-action"]]);
    suggest(value(key));
    $("chord").oninput=() => suggest($("chord").value);
    $("chord").onfocus=() => send("recording",false);
    $("chord").onblur=() => { if (recording) send("recording",true); };
    $("pref-dialog").querySelector('[data-task="cancel"]').focus();
    send("recording",true);
  }
  function suggest(chord) {
    $("chord").value=chord;
    $("record-keys").innerHTML=keyCaps(chord);
    const parts=keys(chord);
    const common=parts.includes("cmd") && !parts.some(k=>["ctrl","alt","fn"].includes(k));
    const desktop=recording==="shortcut:terminal" && parts.length===2 && parts.includes("cmd") &&
      ["return","keycode:36","keycode:76"].includes(parts.at(-1));
    $("shortcut-hint").textContent=desktop
      ? "⌘ Return follows your desktop and app settings. Keep the default New terminal shortcut for a separate way to open a terminal anywhere."
      : common
      ? "This shortcut will override app commands. Add Control and Option to keep the app shortcut."
      : "Shortcuts work across apps. Choose a combination you don’t use elsewhere.";
    $("dialog-error").textContent="";
  }
  function assign(task) {
    const key=recording;
    let chord=task==="default" ? fallback(key) : task==="disable" ? "disabled" : $("chord").value.toLowerCase().trim();
    const parts=keys(chord);
    if (chord!=="disabled") {
      const errors=$("dialog-error"), last=parts.at(-1);
      if (!last || (/^keycode:\d+$/.test(last) && Number(last.slice(8))>127) || !/^(?:[a-z0-9=\-'\[\];\\,./]|f(?:[1-9]|1\d|20)|left|right|up|down|return|space|escape|tab|delete|keycode:\d{1,3})$/.test(last)
          || parts.slice(0,-1).some(k=>!modifiers.includes(k)) || (!/^f\d+$/.test(last) && !parts.some(k=>["cmd","alt","ctrl","fn"].includes(k)))) {
        errors.textContent="Use one key with a modifier, or a function key."; return;
      }
      const code=bindingIdentity(chord).at(-1);
      if (code>=54 && code<=63) {
        errors.textContent="Choose a key other than a modifier."; return;
      }
      if (code>=123 && code<=126 && parts.includes("fn")) {
        errors.textContent="macOS also sends Fn with ordinary arrows. Use Control, Option or Command with the arrow instead."; return;
      }
      for (const field of fields.values()) {
        if (field.action && key!==field.key && same(bindingIdentity(chord),bindingIdentity(value(field.key)))) {
          errors.textContent=`Already assigned to “${field.title}”. Change or disable that shortcut first.`; return;
        }
      }
    }
    stage(key,task==="default" ? null : chord);
    dismiss(); render(false); focusRow(key,false);
  }
  function keydown(e) {
    if ($("pref-dialog").open) {
      if (e.key==="Escape" && !(recording && (e.ctrlKey||e.altKey||e.metaKey||e.shiftKey))) { e.preventDefault(); dismiss(); return; }
      if (e.key==="Enter" && e.target.id==="bundle") { e.preventDefault(); confirmApp(); return; }
      if (e.target.id==="chord" && e.key==="Enter") { e.preventDefault(); assign("assign"); return; }
      if (!recording || e.target.id==="chord" || (!(e.ctrlKey||e.altKey||e.metaKey) && ["Tab","Enter"," "].includes(e.key))) return;
      e.preventDefault();
      const named={ArrowLeft:"left",ArrowRight:"right",ArrowUp:"up",ArrowDown:"down",Space:"space",Enter:"return",Tab:"tab",Escape:"escape",Backspace:"delete",Minus:"-",Equal:"=",BracketLeft:"[",BracketRight:"]",Quote:"'",Semicolon:";",Comma:",",Period:".",Slash:"/",Backslash:"\\"};
      const code=e.code;
      const key = named[code] || (/^(Key[A-Z]|Digit\d|F\d{1,2})$/.test(code) ? code.replace(/^(Key|Digit)/,"").toLowerCase() : "");
      if (key) suggest([e.ctrlKey&&"ctrl",e.altKey&&"alt",e.shiftKey&&"shift",e.metaKey&&"cmd",key].filter(Boolean).join("+"));
      return;
    }
    if (pending) return;
    if (e.metaKey && !e.altKey && !e.ctrlKey) {
      if (e.code==="KeyF") { e.preventDefault(); search().focus(); search().select(); }
      if (e.code==="KeyS") { e.preventDefault(); save(); }
    }
    if (e.target===search() && ["Enter","ArrowDown"].includes(e.key)) {
      const first = root().querySelector("[data-jump]");
      if (first) { e.preventDefault(); if (e.key==="Enter") first.click(); else first.focus(); }
    }
    if (e.key==="Escape") {
      e.preventDefault();
      if (search().value) { search().value=""; render(true); search().focus(); }
      else close();
    }
  }
  function invalid() {
    return [...draft].find(([key,edit])=>fields.get(key).type==="color" && edit.value!=null && !validHex(edit.value));
  }
  function conflict() {
    return [...draft].some(([key,edit])=>!same(raw(key) ?? null,edit.original));
  }
  function status() {
    const count=draft.size;
    const problem = invalid() ? "Use a hex color like #66B8FF." : conflict() ? "Settings changed elsewhere. Revert to reload." : "";
    const label = state.preview ? "Preview only" : problem || message || (pending ? "Saving…" : count ? count+(count===1 ? " unsaved change" : " unsaved changes") : "All changes saved");
    $("pref-status").innerHTML=(!count && !message && !state.preview ? icon("check") : "")+esc(label);
    $("pref-status").classList.toggle("issue",!!problem);
    $("pref-apply").disabled=!count || !!pending || !!problem || state.preview;
    $("pref-revert").disabled=!count || !!pending;
    $("pref-scroll").inert=!!pending;
    $("pref-side").inert=!!pending;
    for (const el of root().querySelectorAll("[data-tab]"))
      el.classList.toggle("has-edits",[...draft.keys()].some(k=>fields.get(k).section===el.dataset.tab));
  }
  function save(closeWhenDone=false) {
    if (pending || !draft.size || state.preview) return;
    if (invalid()) { const key=invalid()[0]; navigate(fields.get(key).section,key); return; }
    if (conflict()) { status(); return; }
    const settings={}, shortcuts={}, originals={};
    for (const [key,edit] of draft) {
      if (shortcut(key)) shortcuts[shortcut(key)]=edit.value;
      else settings[key]=edit.value;
      originals[key]=edit.original;
    }
    pending=Date.now(); closeAfterSave=closeWhenDone; message=""; status();
    send("savePreferences",{id:pending,settings,shortcuts,originals});
  }
  function close() {
    if (pending) return;
    if ($("pref-dialog").open) { dismiss(); return; }
    if (!draft.size) { send("close"); return; }
    dialog("Save your changes?", "<p>You have unsaved changes to Tana2D settings.</p>",
      [["discard","Discard","plain"],["cancel","Keep editing"],["finish","Save changes","primary-action"]]);
    $("pref-dialog").querySelector('[data-task="cancel"]').focus();
  }
  function update(next, entering) {
    const previous=state;
    state=next;
    if (!previous || !same(previous.screens,state.screens)) registerDisplays();
    if (!previous) build();
    if (pending && next.saveResult?.id===pending) {
      pending=null;
      if (next.saveResult.ok) {
        draft.clear(); message="";
        if (closeAfterSave) { closeAfterSave=false; send("close"); return; }
      } else message=next.message || "Changes could not be saved.";
      closeAfterSave=false;
      render(false);
      return;
    }
    if (state.message && previous?.message!==state.message && state.message!=="Settings saved.") message=state.message;
    if (!previous || entering || previous.canStart!==state.canStart || previous.loginEnabled!==state.loginEnabled ||
        previous.loginNeedsApproval!==state.loginNeedsApproval || !same(previous.configuration,state.configuration) ||
        !same(previous.desktop,state.desktop) || !same(previous.screens,state.screens))
      render(entering);
    else status();
  }

  let selectedScreen="";
  const screenKeys=["pointerHighlight","wheelGain","swipeGain","pinchGain","edgePanDelay","edgePanSensitivity"];
  function registerDisplays() {
    const screens=state.screens || [];
    if (!screens.some(s=>s.uuid===selectedScreen)) selectedScreen=screens[0]?.uuid || "";
    for (const screen of screens) for (const setting of screenKeys) {
      const key="displays."+screen.uuid+"."+setting;
      const base=fields.get(setting) || {title:"Pointer highlight",hint:"A contrasting ring helps you find the arrow on this screen.",fallback:"entry",type:{entry:"On entry",moving:"While moving",off:"Off"}};
      fields.set(key,{...base,key,uuid:screen.uuid,screen:screen.name,setting,section:"displays",group:"Display settings"});
    }
  }
  function displayList() {
    const screens=state.screens || [];
    if (!screens.length) return '<div class="empty">No connected displays detected.</div>';
    const left=Math.min(...screens.map(s=>s.x)), top=Math.min(...screens.map(s=>s.y));
    const width=Math.max(...screens.map(s=>s.x+s.width))-left;
    const height=Math.max(...screens.map(s=>s.y+s.height))-top;
    const current=screens.find(s=>s.uuid===selectedScreen);
    const sel=screens.indexOf(current)+1;
    const rows=screenKeys.map(setting=>row(fields.get("displays."+selectedScreen+"."+setting))).join("");
    return `<div class="display-map">
      <div class="display-grid" style="aspect-ratio:${width}/${height};width:min(100%,${height ? 133*width/height : 100}px)">
        ${screens.map((s,i)=>`<button class="monitor" style="left:${100*(s.x-left)/width}%;top:${100*(s.y-top)/height}%;width:${100*s.width/width}%;height:${100*s.height/height}%" data-screen="${i}" aria-label="${i+1}. ${esc(s.name)}" aria-pressed="${s===current}">
          <span>${i+1}</span>${s.main ? "<i></i>" : ""}</button>`).join("")}
      </div>
    </div>
    <div class="display-actions"><button class="small" data-task="identify">Identify displays</button>
      <button class="plain" data-task="arrange">Arrange in macOS ${icon("outward")}</button></div>
    <div class="section-title"><div class="caption">
      <div class="picker display-picker"><select id="display-select" aria-label="Selected display">
        ${screens.map((s,i)=>`<option value="${i}" ${s===current ? "selected" : ""}>${i+1}. ${esc(s.name)}</option>`).join("")}
      </select>${icon("down")}</div>
      <small>${current.width} × ${current.height} pt${current.main ? " · Main display" : ""}</small>
    </div><button class="small" data-task="locate">Move pointer here</button></div>
    <div class="group" aria-label="Options for display ${sel}">${rows}</div>
    <p class="explainer">Speeds follow Navigation unless you customize them here. Restore defaults affects only this display.</p>`;
  }
  function desktopOptions() {
    const {active,changed,invalid}=state.desktop || {};
    if (invalid) return `<div class="setting" data-row="desktop"><span class="tray">${icon("displays")}</span><div class="caption"><label>macOS desktop · Preferences unavailable</label><small>Could not read saved desktop preferences. Check the records and try again.</small></div></div>`;
    const buttons=`${!active || changed ? '<button class="small" data-task="desktopApply">Apply</button>' : ""}
      ${active ? '<button class="small" data-task="desktopRestore">Restore</button>' : ""}`;
    return `<div class="setting" data-row="desktop"><span class="tray">${icon("displays")}</span>
      <div class="caption"><label>${changed ? "macOS desktop · Adjustments changed" : active ? "macOS desktop" : "macOS desktop"}</label>
      <small>${active && !changed ? "Wallpaper clicks only in Stage Manager. Edge tiling off." : "Limit wallpaper clicks and disable macOS edge tiling."}</small></div>
      ${buttons}</div>`;
  }
  function confirmApp() {
    const error=addApp($("bundle").value);
    if (error) $("dialog-error").textContent=error; else dismiss();
  }
  function restore() {
    if (section==="general" && value("keyboardMode")) stage("keyboardMode",false);
    for (const {key,uuid} of fields.values()) {
      if (fields.get(key).section!==section || (uuid && uuid!==selectedScreen) || ["login","desktop","keyboardMode"].includes(key) || locked(key)) continue;
      stage(key,null);
    }
    dismiss(); render(false);
  }
  function input(e) {
    const el=e.target;
    if (el===search()) { render(true); return; }
    const {field,color,hex,alpha}=el.dataset;
    if (field && el.type==="range") {
      stage(field,Number(el.value));
      const text=units(el.value,fields.get(field).type[3]);
      el.nextElementSibling.textContent=text;
      el.setAttribute("aria-valuetext",text);
    } else if (color || alpha || hex) {
      const holder=el.closest(".colors");
      const swatch=holder.querySelector("[data-color]"), code=holder.querySelector("[data-hex]"), opacity=holder.querySelector("[data-alpha]");
      if (hex) {
        if (validHex(code.value)) [swatch.value,opacity.value]=channels(code.value);
      } else code.value=swatch.value+(Number(opacity.value)===255 ? "" : Number(opacity.value).toString(16).padStart(2,"0"));
      code.setAttribute("aria-invalid",!validHex(code.value));
      holder.querySelector("output").textContent=Math.round(Number(opacity.value)*100/255)+"%";
      // A custom start with no end means a solid color to the runtime.
      // Preserve the displayed default gradient when customizing either stop.
      const key=color||alpha||hex, wasDefault=key==="border.active" && raw(key)==null && raw("border.activeEnd")==null;
      stage(key,code.value);
      if (wasDefault && !draft.has("border.activeEnd") && draft.has(key))
        stage("border.activeEnd",fields.get("border.activeEnd").fallback,true);
      else if (wasDefault && !draft.has(key) && draft.get("border.activeEnd")?.automatic)
        draft.delete("border.activeEnd");
    } else return;
    paintPreview(); status();
  }
  function change(e) {
    if (e.target.id==="display-select") { selectScreen(Number(e.target.value),true); return; }
    if (e.target.tagName!=="SELECT") return;
    const key=e.target.dataset.field;
    const v=e.target.value;
    stage(key,key==="border.enabled" ? (v==="auto" ? null : v==="true") : v);
    if (key==="wheelZoomDirection") updateWheelHint();
    paintPreview(); status();
  }
  function selectScreen(index, fromSelect=false) {
    if (!state.screens[index]) return;
    selectedScreen=state.screens[index].uuid;
    render(false);
    const target=fromSelect ? $("display-select") : root().querySelector(`[data-screen="${index}"]`);
    target?.focus({preventScroll:true});
  }
  function click(e) {
    const button=e.target.closest("button");
    if (!button || pending || button.disabled) return;
    const data=button.dataset;
    if (data.tab) return navigate(data.tab);
    if (data.jump) {
      const field=fields.get(data.jump);
      if (field.uuid) selectedScreen=field.uuid;
      return navigate(field.section,data.jump);
    }
    if (data.screen!==undefined) return selectScreen(Number(data.screen));
    if (data.demo!==undefined) { focused=Number(data.demo); paintPreview(); return; }
    if (data.switch) {
      const key=data.switch;
      if (key==="login") { send("login",!state.loginEnabled); return; }
      if (key==="keyboardMode" && !value(key) && [...draft.keys()].some(managed)) {
        dialog("Save your custom settings first", "<p>Keyboard mode manages some of your edits. Save or revert them before turning it on.</p>",[["cancel","Got it","primary-action"]]); return;
      }
      const auto = key==="desktopTerminal" && value("autoTerminal");
      stage(key,!value(key));
      if (key==="invertCommandWheel") updateWheelHint();
      if (key==="desktopTerminal") stage("autoTerminal",auto);
      if (key==="keyboardMode") render(false);
      else { button.setAttribute("aria-checked",value(key)); status(); }
      return;
    }
    if (data.record) return record(data.record);
    if (data.remove!==undefined) {
      const key=data.appTarget;
      stage(key,value(key).filter(id=>typeof id==="string").filter((_,i)=>i!==Number(data.remove)));
      render(false); return;
    }
    switch (data.task) {
      case "revert": draft.clear(); message=""; render(false); break;
      case "defaults":
        dialog("Restore defaults?",`<p>Reset ${section==="displays" ? "the selected display" : sections[section][0]} to the default values. Review the changes before saving.${section==="general" ? " Login and macOS preferences stay as they are." : ""}</p>`,
          [["cancel","Cancel"],["restore","Restore defaults","primary-action"]]); break;
      case "restore": restore(); break;
      case "save": save(); break;
      case "discard": draft.clear(); dismiss(); send("close"); break;
      case "finish": dismiss(); save(true); break;
      case "cancel": dismiss(); break;
      case "tour": case "repair":
        if (draft.size) { dialog("You have unsaved changes", "<p>Save or revert your changes before leaving Settings.</p>",[["cancel","Keep editing"]]); break; }
        style=state.keyboardMode ? "keyboard" : "trackpad";
        tourDone={pan:false,overview:false,jump:false}; panTotal=0;
        go(data.task==="repair" ? "next" : "tour1"); break;
      case "file": send("openConfig"); break;
      case "choose": appTarget=data.appTarget; send("chooseApp"); break;
      case "manual":
        appTarget=data.appTarget;
        dialog("Add by bundle ID",'<input id="bundle" type="text" aria-label="Bundle identifier" placeholder="com.apple.Maps" spellcheck="false">',[["cancel","Cancel"],["add","Add app","primary-action"]]); break;
      case "add": confirmApp(); break;
      case "assign": case "disable": case "default": assign(data.task); break;
      case "identify": send("identifyDisplays"); break;
      case "arrange": send("openDisplays"); break;
      case "locate": send("locatePointer",selectedScreen); break;
      case "desktopRestore": case "desktopApply": {
        const apply=data.task==="desktopApply";
        dialog(apply ? "Apply desktop adjustments?" : "Restore macOS settings?",
          apply ? "<p>Wallpaper clicks will reveal the desktop only in Stage Manager. macOS will stop tiling windows dragged to the edges or menu bar. This applies immediately across apps.</p>" :
            "<p>Restore your wallpaper click and window tiling preferences now. Any system settings you changed separately will be kept.</p>",
          [["cancel","Cancel"],[apply ? "applyNow" : "restoreNow",apply ? "Apply" : "Restore","primary-action"]]);
        break;
      }
      case "applyNow": case "restoreNow": dismiss(); send("desktopPreferences",data.task==="applyNow"); break;
    }
  }
  return {update,reset,close,keydown,addApp,describeApps,keyCaps,matchesShortcut,capture:chord=>{ if (recording) suggest(chord); }};
})();
