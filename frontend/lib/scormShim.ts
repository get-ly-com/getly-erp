// Server only: the script put at the top of every HTML page of a SCORM course.
//
// Course pages are served sandboxed (opaque origin), so they can't reach window.API on the launch page
// any more. This script gives each course page its own window.API (SCORM 1.2) backed by a copy of the
// cmi values kept in the page, so the synchronous LMSGetValue / LMSSetValue calls still answer at once,
// and tells the launch page about every change with postMessage. The launch page does the saving.
//
//  - First values: the launch page puts them, with a one-time code for this session, in the address
//    fragment (#cmi=<base64url json {n, v, d}>). The script reads that before any course script runs.
//  - Pages a course frame moves on to: a plain link to another page of the course gets the fragment
//    added as it is clicked, so the next page starts with the current values. A page reached any
//    other way (location = ..., a reload) asks for them ("ready") and gets them a moment later.
//  - Frames inside the course: their src gets the same fragment added as they are created. A frame
//    that still starts without values asks for them ("ready") and gets them a moment later.
//  - Every message goes to the launch page: { source: 'getly-scorm', nonce, type, key?, value? } with
//    type ready | initialize | set | commit | terminate. The launch page answers "ready" with
//    { source: 'getly-scorm-host', type: 'init', nonce, version, data }.
//  - window.API_1484_11 (SCORM 2004 names, mapped onto the same values) is only defined when the
//    package says it is SCORM 2004, so a 1.2 course that looks for both keeps talking 1.2.
//  - localStorage, sessionStorage and document.cookie throw in a sandboxed page; they are replaced by
//    in-memory stand-ins so courses that touch them don't stop.
//
// Plain ES5, ASCII only, no "</script" and no "]]>" inside.
export const SCORM_SHIM = String.raw`(function(){
if(window.__getlyScorm)return;window.__getlyScorm=1;
var TAG='getly-scorm',HOST='getly-scorm-host';
function dec(s){try{return JSON.parse(decodeURIComponent(escape(atob(String(s).replace(/-/g,'+').replace(/_/g,'/')))))}catch(e){return null}}
function enc(o){return btoa(unescape(encodeURIComponent(JSON.stringify(o)))).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'')}
function mem(){var s={};function own(k){return Object.prototype.hasOwnProperty.call(s,k)}
var o={getItem:function(k){k=String(k);return own(k)?s[k]:null},setItem:function(k,v){s[String(k)]=String(v)},removeItem:function(k){delete s[String(k)]},clear:function(){s={}},key:function(i){var a=[];for(var k in s)if(own(k))a.push(k);return i<a.length?a[i]:null}};
try{Object.defineProperty(o,'length',{get:function(){var n=0;for(var k in s)if(own(k))n++;return n}})}catch(e){}return o}
function shield(name){var bad=false;try{window[name].getItem('getly')}catch(e){bad=true}if(bad){try{Object.defineProperty(window,name,{value:mem(),configurable:true})}catch(e2){}}}
shield('localStorage');shield('sessionStorage');
try{var probe=document.cookie}catch(e){try{Object.defineProperty(document,'cookie',{get:function(){return''},set:function(){},configurable:true})}catch(e2){}}

var DEF={'cmi._version':'3.4','cmi.core.student_id':'','cmi.core.student_name':'','cmi.core.lesson_location':'','cmi.core.credit':'no-credit','cmi.core.lesson_status':'not attempted','cmi.core.entry':'ab-initio','cmi.core.score.raw':'','cmi.core.score.min':'','cmi.core.score.max':'','cmi.core.total_time':'0000:00:00.00','cmi.core.lesson_mode':'browse','cmi.core.exit':'','cmi.core.session_time':'','cmi.suspend_data':'','cmi.launch_data':'','cmi.comments':'','cmi.comments_from_lms':'','cmi.student_data.mastery_score':'','cmi.student_data.max_time_allowed':'','cmi.student_data.time_limit_action':'continue,no message','cmi.student_preference.audio':'0','cmi.student_preference.language':'','cmi.student_preference.speed':'0','cmi.student_preference.text':'0','cmi.objectives._count':'0','cmi.interactions._count':'0'};
function fill(d){d=d&&typeof d==='object'?d:{};for(var k in DEF)if(!(k in d))d[k]=DEF[k];return d}

var hash=String(location.hash||''),hm=/[#&]cmi=([A-Za-z0-9_-]+)/.exec(hash),got=hm?dec(hm[1]):null;
if(got&&typeof got.n!=='string')got=null;
var st={n:got?got.n:'',v:got&&got.v?String(got.v):'',d:fill(got&&got.d)};
if(hm){try{var rest=hash.replace(hm[0],'');if(rest&&rest.charAt(0)!=='#')rest='#'+rest.slice(1);history.replaceState(history.state,'',location.pathname+location.search+rest)}catch(e){}}

var org=location.origin&&location.origin!=='null'?location.origin:'*';
var cands=[];
try{var w=window,hops=0;while(w&&hops++<6){var t=w.top;if(t&&t!==window&&cands.indexOf(t)<0)cands.push(t);w=t&&t.opener}}catch(e){}
var host=window.top!==window?window.top:(cands[0]||null);
var queue=[],mine={};
function send(m){m.source=TAG;m.nonce=st.n;try{host.postMessage(m,org)}catch(e){}}
function post(type,key,value){var m={type:type};if(key!==undefined){m.key=key;m.value=value}if(!st.n||!host){if(queue.length<5000)queue.push(m);return}send(m)}

var E={'0':'No error','101':'General exception','201':'Invalid argument error','202':'Element cannot have children','203':'Element not an array - cannot have count','301':'Not initialized','401':'Not implemented error','402':'Invalid set value, element is a keyword','403':'Element is read only','404':'Element is write only','405':'Incorrect data type'};
var CH={'cmi.core._children':'student_id,student_name,lesson_location,credit,lesson_status,entry,score,total_time,lesson_mode,exit,session_time','cmi.core.score._children':'raw,min,max','cmi.objectives._children':'id,score,status','cmi.interactions._children':'id,objectives,time,type,correct_responses,weighting,student_response,result,latency','cmi.student_data._children':'mastery_score,max_time_allowed,time_limit_action','cmi.student_preference._children':'audio,language,speed,text'};
var RO=' cmi.core.student_id cmi.core.student_name cmi.core.credit cmi.core.entry cmi.core.total_time cmi.core.lesson_mode cmi.launch_data cmi.comments_from_lms cmi.student_data.mastery_score cmi.student_data.max_time_allowed cmi.student_data.time_limit_action cmi._version cmi.objectives._count cmi.interactions._count ';
var WO=' cmi.core.exit cmi.core.session_time ';
var STS=' passed completed failed incomplete browsed ';
var LIST=/^cmi\.(objectives|interactions)\.(\d+)\./;
function inList(list,k){return list.indexOf(' '+k+' ')>=0}
function ends(s,x){return s.length>=x.length&&s.slice(s.length-x.length)===x}
function isTime(v){return /^(\d{2,4}):(\d{2}):(\d{2})(\.\d{1,2})?$/.test(String(v).replace(/^\s+|\s+$/g,''))}
function isScore(v){return v===''||(/^-?\d+(\.\d+)?$/.test(v)&&Number(v)>=0&&Number(v)<=100)}
var init=false,done=false,le='0';
function ok(){le='0';return'true'}
function er(c,r){le=c;return r===undefined?'false':r}
function arg(a){return a===undefined?'':a}
var A={
LMSInitialize:function(a){if(arg(a)!=='')return er('201');if(init)return er('101');init=true;done=false;
if(st.d['cmi.core.lesson_status']==='not attempted')st.d['cmi.core.lesson_status']='incomplete';post('initialize');return ok()},
LMSFinish:function(a){if(arg(a)!=='')return er('201');if(!init)return er('301');init=false;done=true;post('terminate');return ok()},
LMSGetValue:function(k){if(!init)return er('301','');k=String(k||'');
if(CH[k]){le='0';return CH[k]}
if(ends(k,'._children'))return er('202','');
if(inList(WO,k))return er('404','');
if(Object.prototype.hasOwnProperty.call(st.d,k)){le='0';return String(st.d[k])}
if(LIST.test(k)){le='0';return''}
return er('401','')},
LMSSetValue:function(k,v){if(!init)return er('301');k=String(k||'');v=v==null?'':String(v);
if(ends(k,'._children')||ends(k,'._count'))return er('402');
if(inList(RO,k))return er('403');
if(k==='cmi.core.lesson_status'){if(!inList(STS,v))return er('405')}
else if(k.indexOf('cmi.core.score.')===0){if(!isScore(v))return er('405')}
else if(k==='cmi.core.session_time'){if(!isTime(v))return er('405')}
else if(k==='cmi.core.exit'){if(v!==''&&v!=='time-out'&&v!=='suspend'&&v!=='logout')return er('405')}
else if(k==='cmi.suspend_data'){if(v.length>16384)return er('405')}
else if(k==='cmi.core.lesson_location'){if(v.length>255)return er('405')}
else if(LIST.test(k)){var lm=LIST.exec(k),ck='cmi.'+lm[1]+'._count';st.d[ck]=String(Math.max(Number(st.d[ck])||0,Number(lm[2])+1));mine[ck]=1}
else if(!Object.prototype.hasOwnProperty.call(st.d,k))return er('401');
st.d[k]=v;mine[k]=1;post('set',k,v);return ok()},
LMSCommit:function(a){if(arg(a)!=='')return er('201');if(!init&&!done)return er('301');post('commit');return ok()},
LMSGetLastError:function(){return le},
LMSGetErrorString:function(c){return E[String(c)]||''},
LMSGetDiagnostic:function(c){return E[String(c||le)]||''}
};
window.API=A;

var M4={'cmi.location':'cmi.core.lesson_location','cmi.score.raw':'cmi.core.score.raw','cmi.score.min':'cmi.core.score.min','cmi.score.max':'cmi.core.score.max','cmi.learner_id':'cmi.core.student_id','cmi.learner_name':'cmi.core.student_name','cmi.exit':'cmi.core.exit','cmi.entry':'cmi.core.entry','cmi.mode':'cmi.core.lesson_mode','cmi.credit':'cmi.core.credit','cmi.session_time':'cmi.core.session_time','cmi.max_time_allowed':'cmi.student_data.max_time_allowed','cmi.time_limit_action':'cmi.student_data.time_limit_action'};
var E4={'0':'No error','101':'General exception','103':'Already initialized','112':'Termination before initialization','122':'Retrieve data before initialization','132':'Store data before initialization','142':'Commit before initialization','201':'General argument error','351':'General set failure','401':'Undefined data model element','404':'Data model element is read only','405':'Data model element is write only','406':'Data model element type mismatch','407':'Data model element value out of range'};
var x4={},e4='0',autoRaw=false;
function pad(n,l){n=String(n);while(n.length<l)n='0'+n;return n}
function iso(v){var m=/^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?$/.exec(String(v));if(!m||v==='P')return null;
var s=Math.floor((+m[1]||0)*86400+(+m[2]||0)*3600+(+m[3]||0)*60+(+m[4]||0));return pad(Math.min(9999,Math.floor(s/3600)),4)+':'+pad(Math.floor(s%3600/60),2)+':'+pad(s%60,2)}
function status4(){var s=x4.s==='passed'?'passed':x4.s==='failed'?'failed':x4.c==='completed'?'completed':x4.c==='incomplete'?'incomplete':'';if(s)A.LMSSetValue('cmi.core.lesson_status',s);e4='0';return'true'}
var A4={
Initialize:function(a){var r=A.LMSInitialize(arg(a));e4=r==='true'?'0':le==='101'?'103':'201';return r},
Terminate:function(a){var r=A.LMSFinish(arg(a));e4=r==='true'?'0':le==='301'?'112':'201';return r},
GetValue:function(k){k=String(k||'');if(!init){e4='122';return''}e4='0';
var s=st.d['cmi.core.lesson_status'],raw=st.d['cmi.core.score.raw'],ms=st.d['cmi.student_data.mastery_score'];
if(k==='cmi._version')return'1.0';
if(k==='cmi.completion_status')return x4.c||(s==='passed'||s==='completed'||s==='failed'?'completed':s==='not attempted'?'not attempted':'incomplete');
if(k==='cmi.success_status')return x4.s||(s==='passed'?'passed':s==='failed'?'failed':'unknown');
if(k==='cmi.exit'||k==='cmi.session_time'){e4='405';return''}
if(k==='cmi.total_time'){var tm=/^(\d+):(\d+):(\d+)/.exec(st.d['cmi.core.total_time']||'');return'PT'+(tm?(+tm[1])*3600+(+tm[2])*60+(+tm[3]):0)+'S'}
if(k==='cmi.score.scaled')return x4[k]!==undefined?x4[k]:(raw===''||raw==null?'':String(Number(raw)/100));
if(k==='cmi.scaled_passing_score')return ms===''||ms==null?'':String(Number(ms)/100);
var r=A.LMSGetValue(M4[k]||k);if(le==='0')return r;
if(Object.prototype.hasOwnProperty.call(x4,k))return x4[k];
e4='401';return''},
SetValue:function(k,v){k=String(k||'');v=v==null?'':String(v);if(!init){e4='132';return'false'}e4='0';
if(k==='cmi.completion_status'){if(!inList(' completed incomplete not attempted unknown ',v)){e4='406';return'false'}x4.c=v;return status4()}
if(k==='cmi.success_status'){if(!inList(' passed failed unknown ',v)){e4='406';return'false'}x4.s=v;return status4()}
if(k==='cmi.session_time'){var t=iso(v);if(t===null){e4='406';return'false'}v=t}
if(k==='cmi.exit'&&v==='normal')v='';
if(k==='cmi.score.scaled'){var n=parseFloat(v);if(isNaN(n)){e4='406';return'false'}if(n<-1||n>1){e4='407';return'false'}x4[k]=v;
if(st.d['cmi.core.score.raw']===''||autoRaw){autoRaw=true;A.LMSSetValue('cmi.core.score.raw',String(Math.max(0,Math.round(n*10000)/100)))}e4='0';return'true'}
if(k==='cmi.score.raw')autoRaw=false;
var r=A.LMSSetValue(M4[k]||k,v);if(r==='true')return r;
if(le==='401'){x4[k]=v;return'true'}
e4=le==='403'?'404':le==='405'?'406':'351';return'false'},
Commit:function(a){var r=A.LMSCommit(arg(a));e4=r==='true'?'0':le==='301'?'142':'201';return r},
GetLastError:function(){return e4},
GetErrorString:function(c){return E4[String(c)]||''},
GetDiagnostic:function(c){return E4[String(c||e4)]||''}
};
function versioned(){if(/2004|1\.3/.test(st.v)&&!window.API_1484_11)window.API_1484_11=A4}
versioned();

function ask(){for(var i=0;i<cands.length;i++){try{cands[i].postMessage({source:TAG,type:'ready',nonce:st.n},org)}catch(e){}}}
window.addEventListener('message',function(ev){var m=ev.data;
if(!m||m.source!==HOST||m.type!=='init'||typeof m.nonce!=='string'||!m.nonce||cands.indexOf(ev.source)<0)return;
if(org!=='*'&&ev.origin!==org)return;
if(st.n&&st.n!==m.nonce)return;
host=ev.source;st.n=m.nonce;if(!st.v&&m.version)st.v=String(m.version);
var d=m.data||{};for(var k in d){if(Object.prototype.hasOwnProperty.call(d,k)&&!mine[k])st.d[k]=String(d[k])}
if(init&&st.d['cmi.core.lesson_status']==='not attempted')st.d['cmi.core.lesson_status']='incomplete';
versioned();
var q=queue;queue=[];for(var i=0;i<q.length;i++)send(q[i])},false);
ask();

function carry(){return'cmi='+enc({n:st.n,v:st.v,d:st.d})}
function tagFrame(el){try{if(!st.n||!el||!el.tagName)return;var tn=String(el.tagName).toUpperCase();if(tn!=='IFRAME'&&tn!=='FRAME')return;
var s=el.getAttribute('src');if(!s||/^(?:[a-z][a-z0-9+.\-]*:|\/\/)/i.test(s)||s.indexOf('cmi=')>=0)return;
el.setAttribute('src',s+(s.indexOf('#')>=0?'&':'#')+carry())}catch(e){}}
function tagAll(n){tagFrame(n);if(n.getElementsByTagName){var a=n.getElementsByTagName('iframe'),b=n.getElementsByTagName('frame'),i;for(i=0;i<a.length;i++)tagFrame(a[i]);for(i=0;i<b.length;i++)tagFrame(b[i])}}
try{if(window.MutationObserver){new MutationObserver(function(list){for(var i=0;i<list.length;i++){var r=list[i];
if(r.type==='attributes')tagFrame(r.target);else for(var j=0;j<r.addedNodes.length;j++){if(r.addedNodes[j].nodeType===1)tagAll(r.addedNodes[j])}}}).observe(document,{childList:true,subtree:true,attributes:true,attributeFilter:['src']})}}catch(e){}
document.addEventListener('click',function(ev){try{if(!st.n)return;var a=ev.target;while(a&&a.nodeType===1&&String(a.tagName).toUpperCase()!=='A')a=a.parentNode;
if(!a||a.nodeType!==1)return;var h=a.getAttribute('href'),tg=String(a.getAttribute('target')||'').toLowerCase();
if(!h||h.charAt(0)==='#'||(tg&&tg!=='_self')||a.hasAttribute('download')||/^(?:[a-z][a-z0-9+.\-]*:|\/\/)/i.test(h)||h.indexOf('cmi=')>=0)return;
a.setAttribute('href',h+(h.indexOf('#')>=0?'&':'#')+carry())}catch(e){}},true);
})();`;

const OPEN = '<script data-getly-scorm="1">';
const HTML_TAG = Buffer.from(`${OPEN}${SCORM_SHIM}</script>`, 'latin1');
const XHTML_TAG = Buffer.from(`${OPEN}//<![CDATA[\n${SCORM_SHIM}\n//]]></script>`, 'latin1');

// Puts the script right after <head> (or <html>, or the doctype; else at the very top) so it runs
// before any script of the course. The page's bytes are left exactly as they were, whatever its
// character set: the script is plain ASCII. UTF-16 pages are left alone.
export function injectShim(page: Buffer, xhtml = false): Buffer {
  if (page.length >= 2 && ((page[0] === 0xff && page[1] === 0xfe) || (page[0] === 0xfe && page[1] === 0xff))) return page;
  const start = page.subarray(0, 65536).toString('latin1');
  const tag = xhtml ? XHTML_TAG : HTML_TAG;
  const found = /<head(?:\s[^>]*)?>/i.exec(start) || /<html(?:\s[^>]*)?>/i.exec(start) || /<!doctype[^>]*>/i.exec(start);
  let at = found ? found.index + found[0].length : 0;
  // A byte order mark stays first
  if (!found && page.length >= 3 && page[0] === 0xef && page[1] === 0xbb && page[2] === 0xbf) at = 3;
  return Buffer.concat([page.subarray(0, at), tag, page.subarray(at)]);
}
