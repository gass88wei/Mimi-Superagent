import {mountPointerOverlay} from './shared/browser_runtime/pointer-beam.js';
import {createMicrophoneCapture} from './features/asr/capture.js';

const el = id => document.getElementById(id);
const overlay = mountPointerOverlay({root:el('stage'), img:el('frame')});
const ws = new WebSocket('ws://' + location.host + '/stream');
const emit = (op, args = {}) => {
  if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({op,...args}));
};
let nonce, paused=false, voice=false, rate=0, timer;
let speechMs=0, silenceMs=0;
let audioTiming='';
const capture=createMicrophoneCapture({
  onPCM(samples, hz) {
    if (ws.readyState !== WebSocket.OPEN || ws.bufferedAmount > 256*1024) return interrupt();
    rate=hz;
    const packet=new ArrayBuffer(4+samples.byteLength);
    new DataView(packet).setUint32(0,hz,true);
    new Float32Array(packet,4).set(samples);
    ws.send(packet);
    if (el('vad').checked) {
      const rms=Math.sqrt(samples.reduce((sum,x)=>sum+x*x,0)/samples.length);
      const ms=1000*samples.length/hz;
      if (rms>0.012) {speechMs+=ms;silenceMs=0;}
      else silenceMs+=ms;
      if(speechMs>=160 && silenceMs>=650)finish();
    }
  },
  onInterrupted:interrupt,
});
function hideAction(){
  nonce=null;
  el('proposal').hidden=true;
}
function clearMic(){
  clearTimeout(timer);
  void capture.cancel();
  el('mic').textContent='语音';
}
function interrupt(){
  clearMic();
  hideAction();
  overlay.clear('paused');
  emit('stop');
}
function controls(){
  el('run').disabled=paused || capture.state!=='idle';
  el('mic').disabled=paused || !voice;
  el('stop').textContent=paused?'恢复控制':'接管 · Esc';
}
function finish(){
  clearMic();
  if (rate) emit('end',{rate});
  else interrupt();
  controls();
}
el('mic').onclick=async()=>{
  if (capture.state==='recording') return finish();
  hideAction();
  rate=0;speechMs=0;silenceMs=0;
  emit('mic');
  el('mic').disabled=true;
  el('run').disabled=true;
  try{
    await capture.start();
    el('mic').textContent='结束并执行';
    timer=setTimeout(finish,29500);
  } catch {interrupt();}
  controls();
};
el('stop').onclick=()=>paused?emit('resume'):interrupt();
window.addEventListener('keydown',e=>{if(e.key==='Escape')interrupt();});
document.querySelector('form').onsubmit=e=>{
  e.preventDefault();
  if(paused || capture.state!=='idle')return;
  hideAction();
  audioTiming='';
  emit('goal',{text:el('goal').value});
};
el('approve').onclick=()=>{
  if (nonce)emit('approve',{nonce});
  hideAction();
};
ws.onmessage=e=>{
  const {kind,data}=JSON.parse(e.data);
  switch(kind){
    case 'mode':
      voice=data.voice;
      el('vadOption').hidden=!voice;
      el('mode').textContent=data.name;
      if(voice)el('hint').textContent='中间结果可能修订，定稿后执行 · 每次最长 30 秒';
      break;
    case 'frame':
      el('frame').src=data;
      if(!paused && el('status').textContent==='正在连接')el('status').textContent='就绪';
      controls();
      break;
    case 'pointer': overlay.ingestEvents(data); break;
    case 'status': el('status').textContent=data;break;
    case 'transcript':
      el('goal').value=data.text;
      el('status').textContent=data.final?'语音已定稿':'正在转写';
      break;
    case 'listening': el('status').textContent='正在听取指令';break;
    case 'paused':
      paused=data;
      if(paused){clearMic();hideAction();overlay.clear('paused');}
      controls();
      el('status').textContent=paused?'已接管，旧指令已取消':'就绪';
      break;
    case 'error':
      hideAction();
      el('status').textContent='操作中止 · '+data;
      break;
    case 'proposal':
      nonce=data.nonce;
      el('action').textContent=JSON.stringify(data.action);
      el('proposal').hidden=false;
      el('status').textContent='等待确认';
      break;
    case 'score': el('score').textContent='命中 '+data.hits+' / '+data.attempts;break;
    case 'timing': {
      const line=Object.entries(data).filter(([k])=>k.endsWith('_ms'))
        .map(([k,v])=>({ttft_ms:'首字',action_ready_ms:'动作就绪',execution_ms:'执行',
          visible_feedback_ms:'画面反馈',first_partial_ms:'语音首字',asr_final_ms:'语音定稿',end_to_final_ms:'结束后等待'}[k]+' '+v+' ms')).join('　');
      if ('asr_final_ms' in data) {
        audioTiming=line;
        el('timing').textContent=line;
      } else {
        el('timing').textContent=[audioTiming,line].filter(Boolean).join('　');
      }
      break;
    }
  }
};
ws.onclose=()=>{
  clearMic();hideAction();overlay.destroy();
  for(const button of document.querySelectorAll('button'))button.disabled=true;
  el('status').textContent='连接已关闭，请检查服务或其他标签页';
};
window.addEventListener('pagehide',()=>{interrupt();ws.close();});
