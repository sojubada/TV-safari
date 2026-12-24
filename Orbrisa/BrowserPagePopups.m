#import "BrowserPagePopups.h"

NSString * const BrowserBackClosesPopupsDefaultsKey = @"BackClosesPopups";
NSString * const BrowserHidePromptsDefaultsKey = @"HideAppPrompts";

static BOOL BrowserSwitchIsOn(NSString *key) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return value == nil ? YES : value.boolValue;
}

BOOL BrowserBackClosesPopupsWanted(void) {
    return BrowserSwitchIsOn(BrowserBackClosesPopupsDefaultsKey);
}

BOOL BrowserHidePromptsWanted(void) {
    return BrowserSwitchIsOn(BrowserHidePromptsDefaultsKey);
}

// A pop-up is a fixed layer (or a dialog) over the middle of the screen, or one named like a pop-up over at least
// a fifth of it. Bars along the top and pages that live inside a fixed box are not. A close link that leads to
// another address is not pressed: adverts dress their link up that way.
NSString *BrowserClosePopupScript(BOOL mayHide) {
    return [NSString stringWithFormat:@"window.__tvMayHide=%d;%@", mayHide,
    @"(function(){\n"
    @"try{\n"
    @"var d=document,W=innerWidth,H=innerHeight,b=d.body,root=d.documentElement;\n"
    @"if(!b){return 'none';}\n"
    @"var NAME=/cookie|consent|gdpr|onetrust|popup|pop-up|pop_|modal|dialog|layer|toast|overlay|banner|notice/i;\n"
    @"function label(e){return ((e.id||'')+' '+(typeof e.className==='string'?e.className:'')+' '+(e.getAttribute('role')||'')+' '+e.tagName);}\n"
    @"function layerOf(p){var found=null;\n"
    @" for(var e=p;e&&e!==b&&e!==root;e=e.parentElement||(e.getRootNode&&e.getRootNode().host)){\n"
    @"  var s=getComputedStyle(e);\n"
    @"  if(s.position==='fixed'||e.tagName==='DIALOG'||((e.getAttribute('role')==='dialog'||e.getAttribute('aria-modal')==='true')&&s.position==='absolute')){found=e;}\n"
    @" }return found;}\n"
    @"function sample(){var seen=[],hits=[],mid=null;\n"
    @" for(var y=0;y<5;y++){for(var x=0;x<5;x++){\n"
    @"  var p=d.elementFromPoint((x+.5)*W/5,(y+.5)*H/5),l=p&&layerOf(p);\n"
    @"  if(!l){continue;}var i=seen.indexOf(l);if(i<0){i=seen.push(l)-1;hits.push(0);}hits[i]++;if(x===2&&y===2){mid=l;}\n"
    @" }}\n"
    @" var best=mid||null;\n"
    @" if(!best){var n=0;seen.forEach(function(l,i){if(hits[i]>n&&hits[i]>=5&&NAME.test(label(l))){n=hits[i];best=l;}});}\n"
    @" return best;}\n"
    @"function isPage(l){\n"
    @" if(l.tagName==='DIALOG'||l.getAttribute('role')==='dialog'||l.getAttribute('aria-modal')==='true'){return false;}\n"
    @" var r=l.getBoundingClientRect(),all=(b.innerText||'').length,own=(l.innerText||'').length;\n"
    @" if(r.top<=0&&r.height<H*.25){return true;}\n"
    @" return all-own<200&&own>600;}\n"
    @"function shown(e){var r=e.getBoundingClientRect(),s=getComputedStyle(e);return r.width>2&&r.height>2&&s.visibility!=='hidden'&&s.display!=='none';}\n"
    @"function hide(l){try{if(l.tagName==='DIALOG'&&l.open){l.close();}}catch(e){}l.style.setProperty('display','none','important');}\n"
    // Many pages hold the page still with body{position:fixed;top:-1200px}: released, it must not jump to the top.
    @"function unlock(){var y=0;[root,b].forEach(function(e){var s=getComputedStyle(e);\n"
    @" if(s.overflowY==='hidden'||s.overflowY==='clip'){e.style.setProperty('overflow-y','auto','important');}\n"
    @" if(s.position==='fixed'){y=y||-(parseFloat(s.top)||0);e.style.setProperty('position','static','important');}});\n"
    @" if(y>0){scrollTo(0,y);}}\n"
    @"function dropShades(){for(var k=0;k<3;k++){var l=layerOf(d.elementFromPoint(W/2,H/2)||b);\n"
    @" if(!l){return;}var r=l.getBoundingClientRect();\n"
    @" if(r.width<W*.9||r.height<H*.9||(l.innerText||'').trim().length>20||l.querySelector('img,video,iframe,canvas,input')){return;}hide(l);}}\n"
    @"var layer=sample();\n"
    @"if(!layer||isPage(layer)){return 'none';}\n"
    @"var NEVER=/(보지|열지|띄우지)\\s*않|그만\\s*보기|안\\s*보기|don.t show/i;\n"
    @"var CLOSE=/^(창\\s*|팝업\\s*|레이어\\s*|모달\\s*)?(닫기|닫음)|^(close|dismiss|no,? thanks|not now|maybe later|skip)\\b|^(×|✕|✖|x|나중에|다음에|괜찮|웹으로)/i;\n"
    @"var AVOID=/동의|수락|허용|결제|구매|설치|로그인|가입|accept|agree|allow|install|buy|sign|log ?in/i;\n"
    @"var CLASS=/(^|[-_ ])(btn)?[-_]?(close|dismiss)([-_ ]|$|btn|button)/i;\n"
    @"function text(e){return ((e.innerText||e.value||'').trim()||e.getAttribute('aria-label')||e.title||(e.querySelector&&e.querySelector('img[alt]')||{}).alt||'').trim().replace(/\\s+/g,' ');}\n"
    @"function stays(e){var a=e.closest&&e.closest('a[href]');if(!a){return true;}var h=a.getAttribute('href')||'';return h===''||h.charAt(0)==='#'||/^javascript:/i.test(h);}\n"
    @"var never=null,close=null;\n"
    @"[].slice.call(layer.querySelectorAll('button,a,label,[role=\"button\"],input[type=\"button\"],input[type=\"checkbox\"],[class*=\"close\" i],[aria-label]')).forEach(function(e){\n"
    @" if(!stays(e)||(!shown(e)&&e.type!=='checkbox')){return;}var t=text(e);\n"
    @" if(t.length<40&&NEVER.test(t)&&!never){never=e;return;}\n"
    @" if(close||t.length>=40||AVOID.test(t)){return;}\n"
    @" if(CLOSE.test(t)||(t.length<3&&CLASS.test(label(e)))){close=e;}});\n"
    @"function gone(){return !layer.isConnected||!shown(layer);}\n"
    // Hiding a sign-in, a one-time code or a payment half way loses the viewer's work: only its own button closes it.
    @"var guarded=!!layer.querySelector('input[type=\"password\"],input[autocomplete=\"one-time-code\"]')||\n"
    @" [].slice.call(layer.querySelectorAll('iframe')).concat(layer.tagName==='IFRAME'?[layer]:[]).some(function(f){\n"
    @"  return /pay|checkout|3ds|auth|verif|captcha|identity|terms|inicis|kcp|nice|toss/i.test(f.src||'');});\n"
    @"var may=window.__tvMayHide&&!guarded,own=!never&&!close;\n"
    // Nothing closes it and there is no page behind it: a site that draws itself in a fixed box.
    @"var r0=layer.getBoundingClientRect();\n"
    @"if(own&&(!may||(r0.width>=W*.95&&r0.height>=H*.95&&(b.innerText||'').length-(layer.innerText||'').length<200))){return 'none';}\n"
    @"window.__tvPopupResult='';\n"
    @"var target=d.activeElement||b;\n"
    @"['keydown','keyup'].forEach(function(t){var k=new KeyboardEvent(t,{key:'Escape',code:'Escape',bubbles:true,cancelable:true,composed:true});\n"
    @" ['keyCode','which'].forEach(function(n){Object.defineProperty(k,n,{value:27});});target.dispatchEvent(k);});\n"
    @"setTimeout(function(){try{\n"
    // Some pages only take the box away and leave its shade, or bring the box straight back.
    @" if(gone()){window.__tvPopupResult='escape';dropShades();unlock();setTimeout(function(){try{var l=sample();if(!l||!may||isPage(l)){return;}\n"
    @"  var r=l.getBoundingClientRect();if(Math.abs(r0.width-r.width)<9&&Math.abs(r0.height-r.height)<9){window.__tvPopupResult='escape, hidden';hide(l);unlock();}}catch(e){}},400);return;}\n"
    @" if(never){never.click();}if(close&&shown(close)){close.click();}\n"
    @" setTimeout(function(){try{var how=close?'button':'never';if(!gone()){how=may?'hidden':'kept';if(may){hide(layer);}}\n"
    @"  window.__tvPopupResult=how;if(how!=='kept'){dropShades();unlock();}}catch(e){}},own?0:350);\n"
    @"}catch(e){}},100);\n"
    @"return close?'button':(never?'never':'hidden');\n"
    @"}catch(e){return 'none';}\n"
    @"})()\n"];
}

NSString *BrowserHidePromptsScript(void) {
    return
        @"(function(){try{var s=document.createElement('style');"
        @"s.textContent='#credential_picker_container,#credential_picker_iframe,#google_one_tap,.appinstall_layer,.smartbanner,.smart-app-banner{display:none !important}';"
        @"(document.head||document.documentElement).appendChild(s);}catch(e){}})();";
}
