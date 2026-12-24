#import "BrowserMediaGate.h"

NSString * const BrowserMediaGateDefaultsKey = @"VideosStartOnClickOnly";

BOOL BrowserMediaGateWanted(void) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:BrowserMediaGateDefaultsKey];
    return value == nil ? YES : value.boolValue;
}

// Blocking play() alone is not enough: a preload of "metadata" already fetches the file. navigator.userActivation
// cannot tell a click either, since WebKit counts every script the app runs as one; the app's own click does.
// A refused play() answers NotAllowedError, as Safari does, which players handle by showing their play button.
NSString *BrowserMediaGateScript(void) {
    return
    @"(function(){try{\n"
    @"if(window.__tvClick||!window.HTMLMediaElement){return;}\n"
    @"var P=HTMLMediaElement.prototype,E=Element.prototype,play=P.play,load=P.load,at=0,open=false,held=new WeakSet(),owed=new WeakSet();\n"
    @"var preload=Object.getOwnPropertyDescriptor(P,'preload'),auto=Object.getOwnPropertyDescriptor(P,'autoplay');\n"
    @"function clicked(){return Date.now()-at<5000;}\n"
    @"function tell(){for(var i=0;i<window.frames.length;i++){try{window.frames[i].postMessage('__tvClick','*');}catch(e){}}}\n"
    @"Object.defineProperty(window,'__tvClick',{value:function(){at=Date.now();tell();}});\n"
    @"window.addEventListener('message',function(e){if(e.data==='__tvClick'){at=Date.now();e.stopImmediatePropagation();tell();}},true);\n"
    @"function hold(m){if(open){return;}try{if(auto.get.call(m)){auto.set.call(m,false);held.add(m);}\n"
    @" if(preload.get.call(m)!=='none'){preload.set.call(m,'none');}}catch(e){}}\n"
    // Once the viewer has started one video the page is left alone: the real video often follows an advert.
    @"P.play=function(){if(!open&&clicked()){open=true;}\n"
    @" if(open){if(owed.has(this)){owed.delete(this);load.call(this);}return play.call(this);}\n"
    @" hold(this);held.add(this);return Promise.reject(new DOMException('The request is not allowed by the user agent or the platform in the current context, possibly because the user denied permission.','NotAllowedError'));};\n"
    // load() fetches whatever preload says; it is made up for when the video is started.
    @"P.load=function(){if(open){return load.call(this);}hold(this);owed.add(this);};\n"
    @"['src','srcObject'].forEach(function(k){var d=Object.getOwnPropertyDescriptor(P,k);if(!d||!d.set){return;}\n"
    @" Object.defineProperty(P,k,{get:d.get,set:function(v){hold(this);d.set.call(this,v);},configurable:true,enumerable:d.enumerable});});\n"
    @"Object.defineProperty(P,'preload',{get:preload.get,set:function(v){preload.set.call(this,open?v:'none');},configurable:true,enumerable:true});\n"
    @"Object.defineProperty(P,'autoplay',{get:auto.get,set:function(v){if(v&&!open){held.add(this);return;}auto.set.call(this,v);},configurable:true,enumerable:true});\n"
    // Not even for a moment: with preload at "metadata", or gone, the engine starts to fetch at once.
    @"P.setAttribute=function(n,v){if(!open){if(/^autoplay$/i.test(n)){held.add(this);return;}if(/^preload$/i.test(n)){v='none';}\n"
    @" else if(/^src$/i.test(n)){hold(this);}}return E.setAttribute.call(this,n,v);};\n"
    @"P.removeAttribute=function(n){if(!open&&/^preload$/i.test(n)){return;}return E.removeAttribute.call(this,n);};\n"
    // The parser's own elements: the observer runs before the engine picks their file.
    @"var lists=[document.getElementsByTagName('video'),document.getElementsByTagName('audio')],seen=new WeakSet();\n"
    @"var watch=new MutationObserver(function(){if(open){watch.disconnect();return;}\n"
    @" lists.forEach(function(l){for(var i=0;i<l.length;i++){if(!seen.has(l[i])){seen.add(l[i]);hold(l[i]);}}});});\n"
    @"watch.observe(document,{childList:true,subtree:true});\n"
    // Neither of these ever shows up in the document: new Audio(url) fetches at once, and players live in shadow roots.
    @"var NativeAudio=window.Audio;\n"
    @"window.Audio=function Audio(u){if(open){return u===undefined?new NativeAudio():new NativeAudio(u);}\n"
    @" var a=new NativeAudio();if(u!==undefined){a.src=u;}return a;};window.Audio.prototype=NativeAudio.prototype;\n"
    @"var attach=E.attachShadow;\n"
    @"if(attach){E.attachShadow=function(o){var r=attach.call(this,o);if(!open){new MutationObserver(function(_,m){if(open){m.disconnect();return;}\n"
    @" r.querySelectorAll('video,audio').forEach(function(v){if(!seen.has(v)){seen.add(v);hold(v);}});}).observe(r,{childList:true,subtree:true});}return r;};}\n"
    // A video that was meant to start by itself has no play button of its own: a click on it starts it.
    @"document.addEventListener('click',function(e){if(!clicked()){return;}\n"
    @" var v=document.elementsFromPoint(e.clientX,e.clientY).filter(function(x){return held.has(x);})[0];\n"
    @" if(v){setTimeout(function(){if(v.paused&&v.isConnected){var p=v.play();if(p&&p.catch){p.catch(function(){});}}},300);}},true);\n"
    @"}catch(e){}})();";
}
