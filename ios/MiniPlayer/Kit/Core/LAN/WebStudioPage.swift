// Single-page LAN Web Studio served at `/` (self-contained: no external
// scripts, fonts or stylesheets). Talks to the JSON API in LanRouter.swift
// and renders cleanly in the active app language (`zh`, `en`, or `ja`).

import Foundation

public enum WebStudioPage {
  /// Renders the LAN Web Studio page in the currently active app language.
  public static var html: String { html(for: L10n.resolvedLanguage) }

  /// Renders the complete LAN Web Studio HTML page localized to `language`.
  public static func html(for language: ResolvedLanguage) -> String {
    func s(_ key: L10nKey) -> String { htmlEscape(L10n.t(key, language: language)) }
    func raw(_ key: L10nKey) -> String { L10n.t(key, language: language) }

    let datalistOptions = PracticeBookmark.suggestedLabels(in: language)
      .map { "<option value=\"\(htmlEscape($0))\">" }
      .joined()

    let jsDict: [String: String] = [
      "pinWrong": raw(.webPinWrong),
      "pinForgotten": raw(.webPinForgotten),
      "statusFormat": raw(.webStatusFormat),
      "itemsCount": raw(.webItemsCount),
      "noMatches": raw(.webNoMatches),
      "libraryEmpty": raw(.webLibraryEmpty),
      "previewTitle": raw(.webPreviewTitle),
      "chipEdited": raw(.webChipEdited),
      "chipVideo": raw(.webChipVideo),
      "chipPractice": raw(.webChipPractice),
      "chipMissing": raw(.webChipMissing),
      "chipPreset": raw(.webChipPreset),
      "editMetadata": raw(.webEditMetadataTitle),
      "addToPlaylist": raw(.webAddToPlaylistTitle),
      "practiceTab": raw(.webTabPractice),
      "uploadQueued": raw(.webUploadQueued),
      "uploadUnsupported": raw(.webUploadUnsupported),
      "uploadAdded": raw(.webUploadAdded),
      "uploadSaved": raw(.webUploadSaved),
      "uploadErrorPrefix": raw(.webUploadErrorPrefix),
      "uploadNetworkError": raw(.webUploadNetworkError),
      "unknownAlbum": raw(.unknownAlbum),
      "fieldYear": raw(.metadataFieldYear),
      "fieldTrackNumber": raw(.metadataFieldTrackNumber),
      "fieldBpm": "BPM",
      "mustBeNumber": raw(.webMustBeNumber),
      "savedToast": raw(.webSavedToast),
      "resetConfirm": raw(.webResetConfirm),
      "resetToast": raw(.webResetToast),
      "searchingOnline": raw(.webSearchingOnline),
      "noCandidates": raw(.webNoCandidates),
      "apply": raw(.apply),
      "appliedToast": raw(.webAppliedToast),
      "noPlaylistsYet": raw(.webNoPlaylistsYet),
      "addedToPlaylistToast": raw(.webAddedToPlaylistToast),
      "noPlaylistsShort": raw(.webNoPlaylistsShort),
      "selectPlaylistEmpty": raw(.webSelectPlaylistEmpty),
      "rename": raw(.rename),
      "delete": raw(.delete),
      "add": raw(.add),
      "play": raw(.play),
      "remove": raw(.remove),
      "playlistItemsSummary": raw(.webPlaylistItemsSummary),
      "findTrackPlaceholder": raw(.webFindTrackPlaceholder),
      "moveUpTitle": raw(.webMoveUpTitle),
      "moveDownTitle": raw(.webMoveDownTitle),
      "copyPresetTitle": raw(.webCopyPresetTitle),
      "clearPresetTitle": raw(.webClearPresetTitle),
      "emptyPlaylist": raw(.webEmptyPlaylist),
      "deletePlaylistConfirm": raw(.webDeletePlaylistConfirm),
      "noSavedPresetToast": raw(.webNoSavedPresetToast),
      "presetCopiedToast": raw(.webPresetCopiedToast),
      "chooseTrackPlaceholder": raw(.webChooseTrackPlaceholder),
      "loopMarkerFormatError": raw(.webLoopMarkerFormatError),
      "chooseTrackFirstError": raw(.webChooseTrackFirstError),
      "loadTrackFirstError": raw(.webLoadTrackFirstError),
      "presetSavedToast": raw(.webPresetSavedToast),
      "presetClearedToast": raw(.webPresetClearedToast),
      "presetResetToast": raw(.webPresetResetToast),
      "jumpTitle": raw(.webJumpTitle),
      "useAsLoopTitle": raw(.webUseAsLoopTitle),
      "noBookmarksYet": raw(.webNoBookmarksYet),
      "defaultCueLabel": raw(.webDefaultCueLabel),
      "setLoopAFirstError": raw(.webSetLoopAFirstError),
      "offlineStatus": raw(.webOfflineStatus),
      "locale": language.htmlLang,
    ]

    let jsonStrings = encodeJSON(jsDict)

    return """
      <!doctype html>
      <html lang="\(language.htmlLang)">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
      <meta name="color-scheme" content="light dark">
      <title>\(s(.webTitle))</title>
      <style>
      :root{--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--muted:#6e6e73;--line:#e3e3e8;--accent:#0a84ff;--accent-fg:#fff;--danger:#ff3b30;--ok:#34c759;--chip:#eef3ff;--shadow:0 1px 3px rgba(0,0,0,.06),0 6px 24px rgba(0,0,0,.06);--r:14px}
      @media (prefers-color-scheme:dark){:root{--bg:#000;--card:#1c1c1e;--fg:#f5f5f7;--muted:#98989f;--line:#2c2c2e;--accent:#0a84ff;--chip:#1f2a3d;--shadow:none}}
      *{box-sizing:border-box}
      html,body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.4 -apple-system,BlinkMacSystemFont,"SF Pro Text","Segoe UI",Roboto,Helvetica,Arial,sans-serif;-webkit-font-smoothing:antialiased}
      body{padding-bottom:96px}
      header{position:sticky;top:0;z-index:20;display:flex;align-items:center;gap:12px;padding:12px 20px;background:color-mix(in srgb,var(--bg) 82%,transparent);backdrop-filter:saturate(180%) blur(20px);-webkit-backdrop-filter:saturate(180%) blur(20px);border-bottom:1px solid var(--line)}
      .logo{width:30px;height:30px;border-radius:8px;background:linear-gradient(135deg,#ff375f,#0a84ff);display:grid;place-items:center;color:#fff;font-weight:700}
      h1{font-size:17px;margin:0;font-weight:600}
      .sub{color:var(--muted);font-size:13px}
      .grow{flex:1}
      nav.tabs{display:flex;gap:4px;background:var(--line);padding:3px;border-radius:10px}
      nav.tabs button{border:0;background:transparent;color:var(--fg);padding:6px 14px;border-radius:8px;font:inherit;font-size:14px;cursor:pointer}
      nav.tabs button.on{background:var(--card);box-shadow:0 1px 2px rgba(0,0,0,.12);font-weight:600}
      main{max-width:1180px;margin:0 auto;padding:20px}
      .card{background:var(--card);border-radius:var(--r);box-shadow:var(--shadow);padding:16px;margin-bottom:16px;border:1px solid var(--line)}
      .row{display:flex;gap:10px;align-items:center;flex-wrap:wrap}
      input,select,textarea{font:inherit;color:var(--fg);background:var(--bg);border:1px solid var(--line);border-radius:10px;padding:8px 10px;min-width:0}
      input:focus,select:focus{outline:2px solid var(--accent);outline-offset:-1px}
      button.btn{font:inherit;font-size:14px;border:0;border-radius:10px;padding:8px 14px;background:var(--accent);color:var(--accent-fg);cursor:pointer;white-space:nowrap}
      button.btn.sec{background:var(--line);color:var(--fg)}
      button.btn.danger{background:transparent;color:var(--danger);border:1px solid var(--danger)}
      button.btn:disabled{opacity:.5;cursor:default}
      button.icon{border:0;background:transparent;color:var(--fg);cursor:pointer;font-size:15px;padding:4px 7px;border-radius:8px}
      button.icon:hover{background:var(--line)}
      .drop{border:2px dashed var(--line);border-radius:var(--r);padding:22px;text-align:center;color:var(--muted);transition:.15s}
      .drop.over{border-color:var(--accent);background:var(--chip);color:var(--fg)}
      .drop b{color:var(--fg)}
      .uploads{margin-top:10px;display:grid;gap:6px}
      .up{display:grid;grid-template-columns:1fr 90px;gap:8px;align-items:center;font-size:13px}
      .bar{height:6px;background:var(--line);border-radius:3px;overflow:hidden}
      .bar i{display:block;height:100%;width:0;background:var(--accent);transition:width .1s}
      .up.done .bar i{background:var(--ok)}.up.err .bar i{background:var(--danger)}
      table{width:100%;border-collapse:collapse}
      th{font-size:12px;text-transform:uppercase;letter-spacing:.04em;color:var(--muted);text-align:left;padding:8px;border-bottom:1px solid var(--line);cursor:pointer;user-select:none;white-space:nowrap}
      th.nosort{cursor:default}
      th .arrow{color:var(--accent)}
      td{padding:6px 8px;border-bottom:1px solid var(--line);vertical-align:middle}
      tr.playing td{background:var(--chip)}
      .cover{width:40px;height:40px;border-radius:6px;object-fit:cover;background:var(--line);display:grid;place-items:center;color:var(--muted);font-size:18px}
      .t1{font-weight:500}.t2{color:var(--muted);font-size:13px}
      .num{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
      .chip{display:inline-block;font-size:11px;padding:2px 7px;border-radius:999px;background:var(--chip);color:var(--accent);margin-left:6px;vertical-align:middle}
      .empty{color:var(--muted);text-align:center;padding:30px}
      .split{display:grid;grid-template-columns:280px 1fr;gap:16px}
      .plist{list-style:none;margin:0;padding:0}
      .plist li{padding:10px;border-radius:10px;cursor:pointer;display:flex;justify-content:space-between;gap:8px}
      .plist li.on{background:var(--chip)}
      .plist li:hover{background:var(--line)}
      .field{display:grid;gap:4px;margin-bottom:10px}
      .field label{font-size:12px;color:var(--muted)}
      .grid2{display:grid;grid-template-columns:1fr 1fr;gap:10px}
      .grid3{display:grid;grid-template-columns:repeat(3,1fr);gap:10px}
      .player{position:fixed;left:0;right:0;bottom:0;z-index:30;background:color-mix(in srgb,var(--card) 90%,transparent);backdrop-filter:blur(20px);-webkit-backdrop-filter:blur(20px);border-top:1px solid var(--line);padding:10px 20px;display:flex;gap:14px;align-items:center}
      .player audio{flex:1;min-width:0;height:36px}
      .player .now{max-width:34%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
      .overlay{position:fixed;inset:0;background:rgba(0,0,0,.4);display:none;align-items:center;justify-content:center;z-index:50;padding:16px}
      .overlay.on{display:flex}
      .modal{background:var(--card);border-radius:18px;max-width:560px;width:100%;max-height:90vh;overflow:auto;padding:20px;box-shadow:0 20px 60px rgba(0,0,0,.3)}
      .modal h2{margin:0 0 12px;font-size:18px}
      .cand{display:flex;gap:10px;align-items:center;padding:8px;border-radius:10px;border:1px solid var(--line);margin-bottom:6px}
      .cand img{width:44px;height:44px;border-radius:6px;object-fit:cover;background:var(--line)}
      .toast{position:fixed;left:50%;bottom:90px;transform:translateX(-50%);background:var(--fg);color:var(--bg);padding:10px 16px;border-radius:12px;opacity:0;transition:.2s;z-index:60;pointer-events:none;max-width:90vw}
      .toast.on{opacity:.95}
      .hide{display:none!important}
      .kv{font-variant-numeric:tabular-nums}
      input[type=range]{padding:0;accent-color:var(--accent)}
      @media (max-width:760px){
       header{flex-wrap:wrap;padding:10px 12px}
       nav.tabs{order:3;width:100%}nav.tabs button{flex:1}
       main{padding:12px}
       .split{grid-template-columns:1fr}
       .hide-sm{display:none}
       .grid3{grid-template-columns:1fr 1fr}
       .player{padding:8px 12px}.player .now{max-width:40%}
      }
      </style>
      </head>
      <body>
      <header>
       <div class="logo">▶</div>
       <div><h1>\(s(.webTitle))</h1><div class="sub" id="status">\(s(.webStatusConnecting))</div></div>
       <div class="grow"></div>
       <nav class="tabs" id="tabs">
        <button data-tab="tracks" class="on">\(s(.webTabTracks))</button>
        <button data-tab="playlists">\(s(.webTabPlaylists))</button>
        <button data-tab="practice">\(s(.webTabPractice))</button>
       </nav>
       <button class="icon hide" id="lockBtn" title="\(s(.webForgetPinTitle))">🔒</button>
      </header>

      <main>
      <section id="tab-tracks">
       <div class="card">
        <div class="drop" id="drop">
         <div style="font-size:28px">⬆︎</div>
         <div><b>\(s(.webDropLead))</b> \(s(.webDropOr)) <button class="btn sec" id="pickBtn">\(s(.webChooseFiles))</button></div>
         <div class="sub">mp3 · m4a · aac · wav · aiff · caf · flac · mp4 · m4v · mov</div>
         <input type="file" id="fileInput" multiple class="hide" accept=".mp3,.m4a,.aac,.wav,.aif,.aiff,.caf,.flac,.mp4,.m4v,.mov,audio/*,video/*">
        </div>
        <div class="uploads" id="uploads"></div>
       </div>
       <div class="card">
        <div class="row" style="margin-bottom:10px">
         <input id="q" type="search" placeholder="\(s(.webSearchPlaceholder))" style="flex:1;min-width:180px">
         <select id="kind"><option value="">\(s(.webFilterAll))</option><option value="audio">\(s(.webFilterAudio))</option><option value="video">\(s(.webFilterVideo))</option></select>
         <span class="sub" id="count"></span>
        </div>
        <div style="overflow-x:auto">
        <table>
         <thead><tr>
          <th class="nosort" style="width:48px"></th>
          <th class="nosort" style="width:36px"></th>
          <th data-sort="title">\(s(.webColTitle))</th>
          <th data-sort="album" class="hide-sm">\(s(.webColAlbum))</th>
          <th data-sort="duration" class="num">\(s(.webColTime))</th>
          <th data-sort="bpm" class="num hide-sm">BPM</th>
          <th data-sort="recentlyAdded" class="hide-sm">\(s(.webColAdded))</th>
          <th class="nosort"></th>
         </tr></thead>
         <tbody id="trackBody"></tbody>
        </table>
        </div>
       </div>
      </section>

      <section id="tab-playlists" class="hide">
       <div class="split">
        <div class="card">
         <div class="row" style="margin-bottom:10px">
          <input id="newPlName" placeholder="\(s(.webNewPlaylistPlaceholder))" style="flex:1">
          <button class="btn" id="newPlBtn">\(s(.add))</button>
         </div>
         <label class="row sub" style="margin-bottom:10px"><input type="checkbox" id="newPlPractice"> \(s(.webPracticePlaylistCheckbox))</label>
         <ul class="plist" id="plList"></ul>
        </div>
        <div class="card" id="plDetail"><div class="empty">\(s(.webSelectPlaylistEmpty))</div></div>
       </div>
      </section>

      <section id="tab-practice" class="hide">
       <div class="card">
        <div class="row">
         <input id="prSearch" type="search" placeholder="\(s(.webFilterTracksPlaceholder))" style="flex:1;min-width:160px">
         <select id="prTrack" style="flex:2;min-width:200px"></select>
         <button class="btn sec" id="prLoad">\(s(.webLoadInPlayer))</button>
        </div>
       </div>
       <div class="split">
        <div class="card">
         <h3 style="margin-top:0">\(s(.webPresetHeading))</h3>
         <div class="field"><label>\(s(.webSpeedLabel)) <span class="kv" id="spdV">1.00×</span></label>
          <input type="range" id="spd" min="0.25" max="2.5" step="0.05" value="1"></div>
         <div class="field"><label>\(s(.webPitchLabel)) <span class="kv" id="pitV">0 st</span></label>
          <input type="range" id="pit" min="-12" max="12" step="1" value="0"></div>
         <div class="grid2">
          <div class="field"><label>\(s(.webLoopA))</label><div class="row"><input id="la" placeholder="0:00.000" style="flex:1"><button class="btn sec" id="setA">\(s(.webSetA))</button></div></div>
          <div class="field"><label>\(s(.webLoopB))</label><div class="row"><input id="lb" placeholder="0:00.000" style="flex:1"><button class="btn sec" id="setB">\(s(.webSetB))</button></div></div>
         </div>
         <div class="grid2">
          <label class="row"><input type="checkbox" id="le"> \(s(.webLoopEnabled))</label>
          <div class="field"><label>\(s(.webTargetRepeats))</label><input type="number" id="tr" min="0" max="999" value="0"></div>
         </div>
         <div class="row">
          <button class="btn" id="prSave">\(s(.webSavePreset))</button>
          <button class="btn sec" id="prReset">\(s(.reset))</button>
          <span class="sub">\(s(.webBrowserPreviewNote))</span>
         </div>
        </div>
        <div class="card">
         <h3 style="margin-top:0">\(s(.webBookmarksHeading))</h3>
         <div class="row" style="margin-bottom:10px">
          <input id="bmLabel" list="bmSuggest" placeholder="\(s(.webBookmarkPlaceholder))" style="flex:1;min-width:120px">
          <datalist id="bmSuggest">\(datalistOptions)</datalist>
          <button class="btn" id="bmAdd">\(s(.webAddAtAb))</button>
          <button class="btn sec" id="bmAddNow">\(s(.webAddAtPlayhead))</button>
         </div>
         <table><tbody id="bmBody"></tbody></table>
        </div>
       </div>
      </section>
      </main>

      <div class="player">
       <div class="now"><div class="t1" id="nowTitle">\(s(.webNothingPlaying))</div><div class="t2" id="nowArtist"></div></div>
       <audio id="player" controls preload="none"></audio>
      </div>

      <div class="overlay" id="pinOverlay"><div class="modal" style="max-width:340px;text-align:center">
       <h2>\(s(.webPinTitle))</h2>
       <p class="sub">\(s(.webPinSubtitle))</p>
       <form id="pinForm"><input id="pinInput" inputmode="numeric" autocomplete="one-time-code" style="width:100%;text-align:center;font-size:22px;letter-spacing:.3em" autofocus>
       <div class="sub" id="pinErr" style="color:var(--danger);min-height:20px"></div>
       <button class="btn" style="width:100%">\(s(.webPinUnlock))</button></form>
      </div></div>

      <div class="overlay" id="editOverlay"><div class="modal">
       <h2>\(s(.webEditMetadataTitle))</h2>
       <div class="sub" id="edFile" style="margin-bottom:10px"></div>
       <div class="field"><label>\(s(.metadataFieldTitle))</label><input id="edTitle"></div>
       <div class="grid2">
        <div class="field"><label>\(s(.metadataFieldArtist))</label><input id="edArtist"></div>
        <div class="field"><label>\(s(.metadataFieldAlbumArtist))</label><input id="edAlbumArtist"></div>
       </div>
       <div class="field"><label>\(s(.metadataFieldAlbum))</label><input id="edAlbum"></div>
       <div class="grid3">
        <div class="field"><label>\(s(.metadataFieldYear))</label><input id="edYear" inputmode="numeric"></div>
        <div class="field"><label>\(s(.metadataFieldTrackNumber))</label><input id="edTrackNo" inputmode="numeric"></div>
        <div class="field"><label>BPM</label><input id="edBpm" inputmode="decimal"></div>
       </div>
       <div class="field"><label>\(s(.metadataFieldGenre))</label><input id="edGenre"></div>
       <div class="row" style="justify-content:space-between;margin-top:6px">
        <div class="row"><button class="btn sec" id="edFind">🔎 \(s(.webFindOnline))</button><button class="btn danger" id="edReset">\(s(.webResetToTags))</button></div>
        <div class="row"><button class="btn sec" data-close>\(s(.cancel))</button><button class="btn" id="edSave">\(s(.save))</button></div>
       </div>
       <div id="edCands" style="margin-top:12px"></div>
      </div></div>

      <div class="overlay" id="addOverlay"><div class="modal" style="max-width:380px">
       <h2>\(s(.webAddToPlaylistTitle))</h2>
       <div class="sub" id="addTrackName" style="margin-bottom:10px"></div>
       <div id="addList"></div>
       <div class="row" style="justify-content:flex-end;margin-top:10px"><button class="btn sec" data-close>\(s(.close))</button></div>
      </div></div>

      <div class="toast" id="toast"></div>

      <script>
      (function(){
      'use strict';
      const I=\(jsonStrings);
      const $=s=>document.querySelector(s);
      const S={pin:localStorage.getItem('studioPin')||'',tracks:[],playlists:[],sort:'title',q:'',kind:'',plSel:null,prTrack:null,prBookmarks:[],nowId:null,editId:null,loop:null,pinWait:null};
      const esc=v=>String(v==null?'':v).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
      const tpl=(str,vars)=>str.replace(/\\{(\\w+)\\}/g,(_,k)=>vars[k]==null?'':String(vars[k]));
      const fmt=ms=>{if(ms==null||isNaN(ms))return '';ms=Math.max(0,Math.round(ms));const s=Math.floor(ms/1000),m=Math.floor(s/60),h=Math.floor(m/60);const ss=String(s%60).padStart(2,'0');return h?`${h}:${String(m%60).padStart(2,'0')}:${ss}`:`${m}:${ss}`};
      const fmtMs=ms=>{if(ms==null)return '';const t=Math.max(0,Math.round(ms));const m=Math.floor(t/60000),s=Math.floor(t/1000)%60,r=t%1000;return `${m}:${String(s).padStart(2,'0')}.${String(r).padStart(3,'0')}`};
      const parseMs=v=>{v=String(v||'').trim();if(!v)return null;if(/^\\d+$/.test(v))return parseInt(v,10);const p=v.split(':');let sec=0;for(const x of p){const n=parseFloat(x);if(isNaN(n))return NaN;sec=sec*60+n}return Math.round(sec*1000)};
      const pinQ=()=>S.pin?`?pin=${encodeURIComponent(S.pin)}`:'';
      const streamURL=id=>`/api/stream/${encodeURIComponent(id)}${pinQ()}`;
      const artURL=id=>`/api/artwork/${encodeURIComponent(id)}${pinQ()}`;
      let toastT;
      function toast(msg){const t=$('#toast');t.textContent=msg;t.classList.add('on');clearTimeout(toastT);toastT=setTimeout(()=>t.classList.remove('on'),2600)}

      function askPin(bad){
       if(S.pinWait)return S.pinWait;
       $('#pinErr').textContent=bad?I.pinWrong:'';
       $('#pinInput').value='';
       $('#pinOverlay').classList.add('on');
       setTimeout(()=>$('#pinInput').focus(),50);
       S.pinWait=new Promise(res=>{
        $('#pinForm').onsubmit=e=>{e.preventDefault();S.pin=$('#pinInput').value.trim();localStorage.setItem('studioPin',S.pin);$('#pinOverlay').classList.remove('on');S.pinWait=null;$('#lockBtn').classList.remove('hide');res()};
       });
       return S.pinWait;
      }

      async function api(method,path,body,tries){
       tries=tries||0;
       const opt={method,headers:{}};
       if(S.pin)opt.headers['X-Studio-Pin']=S.pin;
       if(body!==undefined){opt.headers['Content-Type']='application/json';opt.body=JSON.stringify(body)}
       const r=await fetch(path,opt);
       if(r.status===401&&tries<5){await askPin(tries>0||!!S.pin);return api(method,path,body,tries+1)}
       const txt=await r.text();let data=null;try{data=txt?JSON.parse(txt):null}catch(e){}
       if(!r.ok)throw new Error((data&&data.error)||`HTTP ${r.status}`);
       return data;
      }
      const run=fn=>async(...a)=>{try{await fn(...a)}catch(e){toast(e.message||String(e))}};

      /* ---------- tabs ---------- */
      document.querySelectorAll('#tabs button').forEach(b=>b.onclick=()=>showTab(b.dataset.tab));
      function showTab(name){
       document.querySelectorAll('#tabs button').forEach(b=>b.classList.toggle('on',b.dataset.tab===name));
       ['tracks','playlists','practice'].forEach(t=>$('#tab-'+t).classList.toggle('hide',t!==name));
       if(name==='playlists')loadPlaylists().catch(e=>toast(e.message));
       if(name==='practice')fillPracticeSelect();
      }
      $('#lockBtn').onclick=()=>{localStorage.removeItem('studioPin');S.pin='';toast(I.pinForgotten);$('#lockBtn').classList.add('hide')};

      /* ---------- status ---------- */
      async function loadStatus(){
       const s=await api('GET','/api/status');
       $('#status').textContent=tpl(I.statusFormat,{platform:s.platform,version:s.version,tracks:s.trackCount,playlists:s.playlistCount});
       if(s.pinRequired&&S.pin)$('#lockBtn').classList.remove('hide');
      }

      /* ---------- tracks ---------- */
      async function loadTracks(){
       const p=new URLSearchParams();if(S.q)p.set('q',S.q);if(S.sort)p.set('sort',S.sort);if(S.kind)p.set('kind',S.kind);
       S.tracks=await api('GET','/api/tracks?'+p.toString());
       renderTracks();
      }
      function trackById(id){return S.tracks.find(t=>t.id===id)}
      function renderTracks(){
       document.querySelectorAll('th[data-sort]').forEach(th=>{const on=th.dataset.sort===S.sort;th.innerHTML=th.textContent.replace(/ [▲▼]$/,'')+(on?' <span class="arrow">▼</span>':'')});
       $('#count').textContent=tpl(I.itemsCount,{n:S.tracks.length});
       const tb=$('#trackBody');
       if(!S.tracks.length){tb.innerHTML=`<tr><td colspan="8" class="empty">${esc(S.q?I.noMatches:I.libraryEmpty)}</td></tr>`;return}
       tb.innerHTML=S.tracks.map(t=>`<tr data-id="${esc(t.id)}" class="${t.id===S.nowId?'playing':''}">
        <td>${t.hasArtwork?`<img class="cover" loading="lazy" src="${esc(artURL(t.id))}" alt="">`:`<div class="cover">${t.kind==='video'?'🎬':'♪'}</div>`}</td>
        <td><button class="icon" data-act="play" title="${esc(I.previewTitle)}">${t.id===S.nowId&&!$('#player').paused?'⏸':'▶'}</button></td>
        <td><div class="t1">${esc(t.title)}${t.overridden?`<span class="chip">${esc(I.chipEdited)}</span>`:''}${t.kind==='video'?`<span class="chip">${esc(I.chipVideo)}</span>`:''}</div><div class="t2">${esc(t.artist)}</div></td>
        <td class="hide-sm"><div>${esc(t.album)}</div><div class="t2">${t.year?esc(t.year):''}${t.genre?(t.year?' · ':'')+esc(t.genre):''}</div></td>
        <td class="num">${fmt(t.durationMs)}</td>
        <td class="num hide-sm">${t.bpm?Math.round(t.bpm*10)/10:''}</td>
        <td class="t2 hide-sm">${t.addedAt?esc(new Date(t.addedAt).toLocaleDateString(I.locale)):''}</td>
        <td class="num"><button class="icon" data-act="edit" title="${esc(I.editMetadata)}">✎</button><button class="icon" data-act="add" title="${esc(I.addToPlaylist)}">＋</button><button class="icon" data-act="practice" title="${esc(I.practiceTab)}">🎯</button></td>
       </tr>`).join('');
      }
      $('#trackBody').onclick=run(async e=>{
       const b=e.target.closest('button[data-act]');if(!b)return;
       const id=b.closest('tr').dataset.id;const t=trackById(id);
       switch(b.dataset.act){
        case 'play':togglePlay(t);break;
        case 'edit':openEditor(t);break;
        case 'add':openAddToPlaylist(t);break;
        case 'practice':showTab('practice');selectPracticeTrack(id);break;
       }
      });
      document.querySelectorAll('th[data-sort]').forEach(th=>th.onclick=run(async()=>{S.sort=th.dataset.sort;await loadTracks()}));
      let qT;$('#q').oninput=()=>{clearTimeout(qT);qT=setTimeout(run(async()=>{S.q=$('#q').value.trim();await loadTracks()}),220)};
      $('#kind').onchange=run(async()=>{S.kind=$('#kind').value;await loadTracks()});

      /* ---------- player ---------- */
      const player=$('#player');
      function playTrack(t,startMs){
       if(!t)return;
       if(S.nowId!==t.id){player.src=streamURL(t.id);S.nowId=t.id;$('#nowTitle').textContent=t.title;$('#nowArtist').textContent=t.artist}
       if(startMs!=null){const seek=()=>{player.currentTime=startMs/1000};if(player.readyState>=1)seek();else player.addEventListener('loadedmetadata',seek,{once:true})}
       player.play().catch(()=>{});
       applyPreview();renderTracks();
      }
      function togglePlay(t){if(S.nowId===t.id&&!player.paused){player.pause();renderTracks()}else playTrack(t)}
      player.addEventListener('play',()=>renderTracks());
      player.addEventListener('pause',()=>renderTracks());
      player.addEventListener('timeupdate',()=>{
       const L=S.loop;if(!L||L.trackId!==S.nowId||!L.enabled||L.a==null||L.b==null)return;
       if(player.currentTime*1000>=L.b){player.currentTime=L.a/1000}
      });
      function applyPreview(){
       const L=S.loop;
       if(L&&L.trackId===S.nowId){player.playbackRate=L.speed||1;if('preservesPitch' in player)player.preservesPitch=true}else player.playbackRate=1;
      }

      /* ---------- uploads ---------- */
      const drop=$('#drop'),fileInput=$('#fileInput');
      $('#pickBtn').onclick=e=>{e.preventDefault();fileInput.click()};
      fileInput.onchange=()=>{enqueue([...fileInput.files]);fileInput.value=''};
      ['dragenter','dragover'].forEach(ev=>document.addEventListener(ev,e=>{if(e.dataTransfer&&[...e.dataTransfer.types].includes('Files')){e.preventDefault();drop.classList.add('over')}}));
      ['dragleave','drop'].forEach(ev=>document.addEventListener(ev,e=>{if(ev==='dragleave'&&e.relatedTarget)return;drop.classList.remove('over')}));
      document.addEventListener('drop',e=>{if(e.dataTransfer&&e.dataTransfer.files.length){e.preventDefault();showTab('tracks');enqueue([...e.dataTransfer.files])}});
      const okExt=/\\.(mp3|m4a|aac|wav|aif|aiff|caf|flac|mp4|m4v|mov)$/i;
      const queue=[];let active=0,uploadedAny=false;
      function enqueue(files){
       for(const f of files){
        const row=document.createElement('div');row.className='up';
        row.innerHTML=`<div><div>${esc(f.name)} <span class="t2">${(f.size/1048576).toFixed(1)} MB</span></div><div class="bar"><i></i></div></div><div class="t2 st">${esc(I.uploadQueued)}</div>`;
        $('#uploads').prepend(row);
        if(!okExt.test(f.name)){row.classList.add('err');row.querySelector('.st').textContent=I.uploadUnsupported;continue}
        queue.push({f,row});
       }
       pump();
      }
      function pump(){
       while(active<2&&queue.length){const job=queue.shift();active++;upload(job).finally(()=>{active--;if(!queue.length&&!active&&uploadedAny){uploadedAny=false;loadTracks().catch(()=>{});loadStatus().catch(()=>{})}pump()})}
      }
      function upload({f,row}){
       return new Promise(res=>{
        const xhr=new XMLHttpRequest();const bar=row.querySelector('.bar i'),st=row.querySelector('.st');
        xhr.open('POST','/api/upload?name='+encodeURIComponent(f.name));
        if(S.pin)xhr.setRequestHeader('X-Studio-Pin',S.pin);
        xhr.setRequestHeader('Content-Type',f.type||'application/octet-stream');
        xhr.upload.onprogress=e=>{if(e.lengthComputable){const p=Math.round(e.loaded/e.total*100);bar.style.width=p+'%';st.textContent=p+'%'}};
        xhr.onload=async()=>{
         if(xhr.status===401){await askPin(!!S.pin);queue.unshift({f,row});st.textContent=I.uploadQueued;return res()}
         let d=null;try{d=JSON.parse(xhr.responseText)}catch(e){}
         if(xhr.status>=200&&xhr.status<300){bar.style.width='100%';row.classList.add('done');st.textContent='✓ '+(d&&d.track?I.uploadAdded:I.uploadSaved);uploadedAny=true}
         else{row.classList.add('err');st.textContent=(d&&d.error)||(I.uploadErrorPrefix+xhr.status)}
         res();
        };
        xhr.onerror=()=>{row.classList.add('err');st.textContent=I.uploadNetworkError;res()};
        st.textContent='0%';xhr.send(f);
       });
      }

      /* ---------- modals ---------- */
      document.querySelectorAll('.overlay').forEach(o=>o.addEventListener('click',e=>{if(e.target===o&&o.id!=='pinOverlay')o.classList.remove('on');if(e.target.closest('[data-close]'))o.classList.remove('on')}));
      document.addEventListener('keydown',e=>{if(e.key==='Escape')document.querySelectorAll('.overlay.on').forEach(o=>{if(o.id!=='pinOverlay')o.classList.remove('on')})});

      function openEditor(t){
       S.editId=t.id;
       $('#edFile').textContent=(t.folder?t.folder+'/':'')+t.fileName;
       $('#edTitle').value=t.title||'';$('#edArtist').value=t.artist||'';
       $('#edAlbum').value=(t.album===I.unknownAlbum||t.album==='Unknown Album')?'':(t.album||'');
       $('#edAlbumArtist').value=t.albumArtist||'';$('#edYear').value=t.year||'';$('#edTrackNo').value=t.trackNumber||'';
       $('#edBpm').value=t.bpm||'';$('#edGenre').value=t.genre||'';$('#edCands').innerHTML='';
       $('#editOverlay').classList.add('on');setTimeout(()=>$('#edTitle').focus(),30);
      }
      async function afterTrackChange(updated){
       const i=S.tracks.findIndex(x=>x.id===updated.id);if(i>=0)S.tracks[i]=updated;renderTracks();
      }
      $('#edSave').onclick=run(async()=>{
       const n=v=>{v=v.trim();return v===''?null:Number(v)};
       const body={title:$('#edTitle').value,artist:$('#edArtist').value,album:$('#edAlbum').value,albumArtist:$('#edAlbumArtist').value,genre:$('#edGenre').value,year:n($('#edYear').value),trackNumber:n($('#edTrackNo').value),bpm:n($('#edBpm').value)};
       const fieldLabels={year:I.fieldYear,trackNumber:I.fieldTrackNumber,bpm:I.fieldBpm};
       for(const k of ['year','trackNumber','bpm'])if(body[k]!==null&&isNaN(body[k]))throw new Error(tpl(I.mustBeNumber,{field:fieldLabels[k]}));
       const t=await api('POST',`/api/tracks/${encodeURIComponent(S.editId)}/metadata`,body);
       $('#editOverlay').classList.remove('on');toast(I.savedToast);await afterTrackChange(t);
      });
      $('#edReset').onclick=run(async()=>{
       if(!confirm(I.resetConfirm))return;
       const t=await api('POST',`/api/tracks/${encodeURIComponent(S.editId)}/metadata/reset`,{});
       $('#editOverlay').classList.remove('on');toast(I.resetToast);await afterTrackChange(t);
      });
      $('#edFind').onclick=run(async()=>{
       const box=$('#edCands');box.innerHTML=`<div class="sub">${esc(I.searchingOnline)}</div>`;
       let list;try{list=await api('GET',`/api/tracks/${encodeURIComponent(S.editId)}/candidates`)}catch(e){box.innerHTML=`<div class="sub">${esc(e.message)}</div>`;return}
       if(!list||!list.length){box.innerHTML=`<div class="sub">${esc(I.noCandidates)}</div>`;return}
       box.innerHTML=list.map((c,i)=>`<div class="cand">${c.coverURL?`<img src="${esc(c.coverURL)}" alt="" referrerpolicy="no-referrer" loading="lazy">`:'<div class="cover">♪</div>'}
        <div style="flex:1;min-width:0"><div class="t1">${esc(c.title)}</div><div class="t2">${esc(c.artist)}${c.album?' — '+esc(c.album):''}${c.year?' ('+esc(c.year)+')':''}</div><div class="t2">${esc(c.source)}${c.durationMs?' · '+fmt(c.durationMs):''}</div></div>
        <button class="btn sec" data-i="${i}">${esc(I.apply)}</button></div>`).join('');
       box.onclick=run(async e=>{const b=e.target.closest('button[data-i]');if(!b)return;
        const t=await api('POST',`/api/tracks/${encodeURIComponent(S.editId)}/candidates/apply`,list[+b.dataset.i]);
        $('#editOverlay').classList.remove('on');toast(I.appliedToast);await afterTrackChange(t)});
      });

      async function openAddToPlaylist(t){
       S.playlists=await api('GET','/api/playlists');
       $('#addTrackName').textContent=t.title+' — '+t.artist;
       const box=$('#addList');
       box.innerHTML=S.playlists.length?S.playlists.map(p=>`<button class="btn sec" style="width:100%;margin-bottom:6px;text-align:left" data-id="${esc(p.id)}">${esc(p.name)}${p.isPractice?` <span class="chip">${esc(I.chipPractice)}</span>`:''} <span class="t2">(${p.items.length})</span></button>`).join(''):`<div class="sub">${esc(I.noPlaylistsYet)}</div>`;
       box.onclick=run(async e=>{const b=e.target.closest('button[data-id]');if(!b)return;
        await api('POST',`/api/playlists/${b.dataset.id}/items`,{trackID:t.id});$('#addOverlay').classList.remove('on');toast(I.addedToPlaylistToast)});
       $('#addOverlay').classList.add('on');
      }

      /* ---------- playlists ---------- */
      async function loadPlaylists(){S.playlists=await api('GET','/api/playlists');renderPlaylists()}
      function renderPlaylists(){
       const ul=$('#plList');
       ul.innerHTML=S.playlists.length?S.playlists.map(p=>`<li data-id="${esc(p.id)}" class="${p.id===S.plSel?'on':''}"><span>${esc(p.name)}${p.isPractice?`<span class="chip">${esc(I.chipPractice)}</span>`:''}</span><span class="t2">${p.items.length}</span></li>`).join(''):`<li class="sub" style="cursor:default">${esc(I.noPlaylistsShort)}</li>`;
       renderPlaylistDetail();
      }
      $('#plList').onclick=e=>{const li=e.target.closest('li[data-id]');if(!li)return;S.plSel=li.dataset.id;renderPlaylists()};
      $('#newPlBtn').onclick=run(async()=>{
       const p=await api('POST','/api/playlists',{name:$('#newPlName').value,isPractice:$('#newPlPractice').checked});
       $('#newPlName').value='';S.plSel=p.id;await loadPlaylists();
      });
      $('#newPlName').onkeydown=e=>{if(e.key==='Enter')$('#newPlBtn').click()};
      function replacePlaylist(p){const i=S.playlists.findIndex(x=>x.id===p.id);if(i>=0)S.playlists[i]=p;else S.playlists.push(p);renderPlaylists()}
      function renderPlaylistDetail(){
       const box=$('#plDetail');const p=S.playlists.find(x=>x.id===S.plSel);
       if(!p){box.innerHTML=`<div class="empty">${esc(I.selectPlaylistEmpty)}</div>`;return}
       const total=p.items.reduce((a,i)=>a+(i.durationMs||0),0);
       box.innerHTML=`<div class="row" style="margin-bottom:10px">
         <input id="plName" value="${esc(p.name)}" style="flex:1;min-width:140px;font-weight:600">
         <button class="btn sec" id="plRename">${esc(I.rename)}</button>
         <label class="row"><input type="checkbox" id="plPractice" ${p.isPractice?'checked':''}> ${esc(I.practiceTab)}</label>
         <button class="btn danger" id="plDelete">${esc(I.delete)}</button></div>
        <div class="sub" style="margin-bottom:8px">${esc(tpl(I.playlistItemsSummary,{n:p.items.length,duration:fmt(total)}))}</div>
        <div class="row" style="margin-bottom:10px">
         <input id="plAddQ" type="search" placeholder="${esc(I.findTrackPlaceholder)}" style="flex:1;min-width:140px">
         <select id="plAddSel" style="flex:2;min-width:160px"></select><button class="btn" id="plAddBtn">${esc(I.add)}</button></div>
        <table><tbody>${p.items.length?p.items.map((it,i)=>`<tr data-item="${esc(it.id)}" data-track="${esc(it.trackID)}">
         <td class="t2 num" style="width:28px">${i+1}</td>
         <td><div class="t1">${esc(it.title)}${it.missing?`<span class="chip">${esc(I.chipMissing)}</span>`:''}${it.preset?`<span class="chip">${esc(I.chipPreset)}</span>`:''}</div><div class="t2">${esc(it.artist)}</div></td>
         <td class="num">${fmt(it.durationMs)}</td>
         <td class="num" style="white-space:nowrap">
          <button class="icon" data-act="play" title="${esc(I.play)}">▶</button>
          <button class="icon" data-act="up" title="${esc(I.moveUpTitle)}" ${i===0?'disabled':''}>▲</button>
          <button class="icon" data-act="down" title="${esc(I.moveDownTitle)}" ${i===p.items.length-1?'disabled':''}>▼</button>
          ${p.isPractice?`<button class="icon" data-act="preset" title="${esc(I.copyPresetTitle)}">🎯</button>${it.preset?`<button class="icon" data-act="clearpreset" title="${esc(I.clearPresetTitle)}">⊘</button>`:''}`:''}
          <button class="icon" data-act="remove" title="${esc(I.remove)}">✕</button></td></tr>`).join(''):`<tr><td class="empty">${esc(I.emptyPlaylist)}</td></tr>`}</tbody></table>`;
       const fill=()=>{const q=$('#plAddQ').value.trim().toLowerCase();const opts=S.tracks.filter(t=>!q||(t.title+' '+t.artist+' '+t.album).toLowerCase().includes(q)).slice(0,300);
        $('#plAddSel').innerHTML=opts.map(t=>`<option value="${esc(t.id)}">${esc(t.title)} — ${esc(t.artist)}</option>`).join('')};
       fill();$('#plAddQ').oninput=fill;
       $('#plAddBtn').onclick=run(async()=>{const id=$('#plAddSel').value;if(!id)return;await api('POST',`/api/playlists/${p.id}/items`,{trackID:id});replacePlaylist(await api('GET',`/api/playlists/${p.id}`))});
       $('#plRename').onclick=run(async()=>replacePlaylist(await api('POST',`/api/playlists/${p.id}/rename`,{name:$('#plName').value})));
       $('#plPractice').onchange=run(async()=>replacePlaylist(await api('POST',`/api/playlists/${p.id}/practice-mode`,{isPractice:$('#plPractice').checked})));
       $('#plDelete').onclick=run(async()=>{if(!confirm(tpl(I.deletePlaylistConfirm,{name:p.name})))return;await api('DELETE',`/api/playlists/${p.id}`);S.plSel=null;await loadPlaylists()});
       box.querySelector('tbody').onclick=run(async e=>{
        const b=e.target.closest('button[data-act]');if(!b)return;const tr=b.closest('tr');const itemID=tr.dataset.item;
        const ids=p.items.map(x=>x.id);const i=ids.indexOf(itemID);
        switch(b.dataset.act){
         case 'play':{let t=trackById(tr.dataset.track);if(!t){t=await api('GET',`/api/tracks/${encodeURIComponent(tr.dataset.track)}`)}playTrack(t);break}
         case 'up':if(i>0){[ids[i-1],ids[i]]=[ids[i],ids[i-1]];replacePlaylist(await api('POST',`/api/playlists/${p.id}/reorder`,{itemIDs:ids}))}break;
         case 'down':if(i<ids.length-1){[ids[i+1],ids[i]]=[ids[i],ids[i+1]];replacePlaylist(await api('POST',`/api/playlists/${p.id}/reorder`,{itemIDs:ids}))}break;
         case 'remove':replacePlaylist(await api('DELETE',`/api/playlists/${p.id}/items/${itemID}`));break;
         case 'preset':{const pr=await api('GET',`/api/practice/${encodeURIComponent(tr.dataset.track)}`);if(!pr.preset){toast(I.noSavedPresetToast);break}
          replacePlaylist(await api('POST',`/api/playlists/${p.id}/items/${itemID}/preset`,pr.preset));toast(I.presetCopiedToast);break}
         case 'clearpreset':replacePlaylist(await api('POST',`/api/playlists/${p.id}/items/${itemID}/preset`,null));break;
        }
       });
      }

      /* ---------- practice ---------- */
      function fillPracticeSelect(){
       const q=$('#prSearch').value.trim().toLowerCase();
       const list=S.tracks.filter(t=>!q||(t.title+' '+t.artist+' '+t.album).toLowerCase().includes(q)).slice(0,500);
       const sel=$('#prTrack');
       sel.innerHTML=`<option value="">${esc(I.chooseTrackPlaceholder)}</option>`+list.map(t=>`<option value="${esc(t.id)}" ${t.id===S.prTrack?'selected':''}>${esc(t.title)} — ${esc(t.artist)}</option>`).join('');
      }
      $('#prSearch').oninput=fillPracticeSelect;
      $('#prTrack').onchange=run(async()=>{await selectPracticeTrack($('#prTrack').value)});
      async function selectPracticeTrack(id){
       S.prTrack=id||null;fillPracticeSelect();
       if(!id){S.loop=null;$('#bmBody').innerHTML='';return}
       const d=await api('GET',`/api/practice/${encodeURIComponent(id)}`);
       const p=d.preset||{speed:1,pitchSemitones:0,loopAMs:null,loopBMs:null,loopEnabled:false,targetRepeats:0};
       $('#spd').value=p.speed;$('#pit').value=p.pitchSemitones;$('#la').value=fmtMs(p.loopAMs);$('#lb').value=fmtMs(p.loopBMs);
       $('#le').checked=!!p.loopEnabled;$('#tr').value=p.targetRepeats||0;
       S.prBookmarks=d.bookmarks||[];renderBookmarks();syncLabels();
      }
      function readPreset(){
       const a=parseMs($('#la').value),b=parseMs($('#lb').value);
       if(Number.isNaN(a)||Number.isNaN(b))throw new Error(I.loopMarkerFormatError);
       return {speed:parseFloat($('#spd').value),pitchSemitones:parseFloat($('#pit').value),loopAMs:a,loopBMs:b,loopEnabled:$('#le').checked,targetRepeats:parseInt($('#tr').value||'0',10)};
      }
      function syncLabels(){
       $('#spdV').textContent=parseFloat($('#spd').value).toFixed(2)+'×';
       const pv=parseFloat($('#pit').value);$('#pitV').textContent=(pv>0?'+':'')+pv+' st';
       if(!S.prTrack){S.loop=null;return}
       let p;try{p=readPreset()}catch(e){return}
       S.loop={trackId:S.prTrack,speed:p.speed,a:p.loopAMs,b:p.loopBMs,enabled:p.loopEnabled};applyPreview();
      }
      ['spd','pit','la','lb','le'].forEach(id=>$('#'+id).addEventListener('input',syncLabels));
      const needTrack=()=>{if(!S.prTrack)throw new Error(I.chooseTrackFirstError);return trackById(S.prTrack)};
      $('#prLoad').onclick=run(async()=>{const t=needTrack();playTrack(t||await api('GET',`/api/tracks/${encodeURIComponent(S.prTrack)}`))});
      function playheadMs(){if(S.nowId!==S.prTrack)throw new Error(I.loadTrackFirstError);return Math.round(player.currentTime*1000)}
      $('#setA').onclick=run(async()=>{needTrack();$('#la').value=fmtMs(playheadMs());syncLabels()});
      $('#setB').onclick=run(async()=>{needTrack();$('#lb').value=fmtMs(playheadMs());syncLabels()});
      $('#prSave').onclick=run(async()=>{needTrack();const d=await api('POST',`/api/practice/${encodeURIComponent(S.prTrack)}`,readPreset());toast(d.preset?I.presetSavedToast:I.presetClearedToast)});
      $('#prReset').onclick=run(async()=>{needTrack();await api('POST',`/api/practice/${encodeURIComponent(S.prTrack)}`,{speed:1,pitchSemitones:0,loopAMs:null,loopBMs:null,loopEnabled:false,targetRepeats:0});await selectPracticeTrack(S.prTrack);toast(I.presetResetToast)});
      function renderBookmarks(){
       const tb=$('#bmBody');
       tb.innerHTML=S.prBookmarks.length?S.prBookmarks.map(b=>`<tr data-id="${esc(b.id)}"><td class="t1">${esc(b.label)}</td><td class="kv t2">${fmtMs(b.aMs)}${b.bMs!=null?' → '+fmtMs(b.bMs):''}</td>
        <td class="num"><button class="icon" data-act="jump" title="${esc(I.jumpTitle)}">▶</button><button class="icon" data-act="loop" title="${esc(I.useAsLoopTitle)}" ${b.bMs==null?'disabled':''}>⟲</button><button class="icon" data-act="del" title="${esc(I.delete)}">✕</button></td></tr>`).join(''):`<tr><td class="empty">${esc(I.noBookmarksYet)}</td></tr>`;
      }
      $('#bmBody').onclick=run(async e=>{
       const btn=e.target.closest('button[data-act]');if(!btn)return;const id=btn.closest('tr').dataset.id;const b=S.prBookmarks.find(x=>x.id===id);
       if(btn.dataset.act==='jump'){const t=needTrack()||await api('GET',`/api/tracks/${encodeURIComponent(S.prTrack)}`);playTrack(t,b.aMs)}
       if(btn.dataset.act==='loop'){$('#la').value=fmtMs(b.aMs);$('#lb').value=fmtMs(b.bMs);$('#le').checked=true;syncLabels()}
       if(btn.dataset.act==='del'){await api('DELETE',`/api/practice/${encodeURIComponent(S.prTrack)}/bookmarks/${id}`);S.prBookmarks=S.prBookmarks.filter(x=>x.id!==id);renderBookmarks()}
      });
      async function addBookmark(aMs,bMs){
       needTrack();
       const bm=await api('POST',`/api/practice/${encodeURIComponent(S.prTrack)}/bookmarks`,{label:$('#bmLabel').value||I.defaultCueLabel,aMs,bMs});
       S.prBookmarks.push(bm);S.prBookmarks.sort((x,y)=>x.aMs-y.aMs);renderBookmarks();$('#bmLabel').value='';
      }
      $('#bmAdd').onclick=run(async()=>{const p=readPreset();if(p.loopAMs==null)throw new Error(I.setLoopAFirstError);await addBookmark(p.loopAMs,p.loopBMs)});
      $('#bmAddNow').onclick=run(async()=>{needTrack();await addBookmark(playheadMs(),null)});

      /* ---------- boot ---------- */
      (async()=>{
       try{await loadStatus();await loadTracks()}catch(e){toast(e.message);$('#status').textContent=I.offlineStatus}
       setInterval(()=>loadStatus().catch(()=>{}),15000);
      })();
      })();
      </script>
      </body>
      </html>
      """
  }

  private static func htmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "'", with: "&#39;")
  }

  private static func encodeJSON(_ dict: [String: String]) -> String {
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: dict, options: [.sortedKeys]),
      let raw = String(data: data, encoding: .utf8)
    else { return "{}" }
    // Guard against accidental `</script>` termination inside inline `<script>`.
    return raw.replacingOccurrences(of: "</", with: "<\\/")
  }
}
