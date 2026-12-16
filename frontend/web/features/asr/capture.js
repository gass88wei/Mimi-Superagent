// Capture PCM directly. No WebM/AAC renaming or server-side derived-material grant.
export function encodeWav(chunks, sampleRate) {
  const count=chunks.reduce((n,c)=>n+c.length,0);
  if(!count||!Number.isInteger(sampleRate)||sampleRate<8000||sampleRate>192000)throw Error('audio_empty_or_invalid');
  const buffer=new ArrayBuffer(44+count*2), v=new DataView(buffer);
  const text=(offset,s)=>{for(let i=0;i<s.length;i++)v.setUint8(offset+i,s.charCodeAt(i));};
  text(0,'RIFF');v.setUint32(4,36+count*2,true);text(8,'WAVE');text(12,'fmt ');
  v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);
  v.setUint32(24,sampleRate,true);v.setUint32(28,sampleRate*2,true);v.setUint16(32,2,true);v.setUint16(34,16,true);
  text(36,'data');v.setUint32(40,count*2,true);
  let offset=44;for(const chunk of chunks)for(const sample of chunk){const s=Math.max(-1,Math.min(1,sample));v.setInt16(offset,s<0?s*32768:s*32767,true);offset+=2;}
  return new Blob([buffer],{type:'audio/wav'});
}

export function createMicrophoneCapture({mediaDevices=globalThis.navigator?.mediaDevices,
  AudioContext=globalThis.AudioContext??globalThis.webkitAudioContext,maxSeconds=30,onPCM=null,onInterrupted=()=>{}}={}) {
  let audio,stream,source,processor,mute,chunks=[],state='idle',generation=0,frames=0;
  async function release() {
    if(processor)processor.onaudioprocess=null;
    stream?.getTracks().forEach(track=>track.stop());stream=null;
    for(const node of [source,processor,mute])node?.disconnect();source=processor=mute=null;
    const old=audio;audio=null;if(old&&old.state!=='closed')await old.close();
  }
  async function start() {
    if(state!=='idle')throw Error('recording_busy');
    if(!mediaDevices?.getUserMedia||!AudioContext)throw Error('microphone_api_unavailable');
    const token=++generation;state='starting';chunks=[];frames=0;
    try {
      // Create/resume in the user activation before waiting for permission.
      audio=new AudioContext();const resumed=audio.resume();
      const granted=await mediaDevices.getUserMedia({audio:{channelCount:1},video:false});
      if(token!==generation){granted.getTracks().forEach(t=>t.stop());throw Error('recording_cancelled');}
      stream=granted;await resumed;
      if(token!==generation)throw Error('recording_cancelled');
      source=audio.createMediaStreamSource(stream);
      // Supported by current Safari/Chromium; this captures PCM, never recorder MIME guesses.
      processor=audio.createScriptProcessor(4096,1,1);mute=audio.createGain();mute.gain.value=0;
      processor.onaudioprocess=event=>{
        if(state!=='recording')return;
        const samples=event.inputBuffer.getChannelData(0),remaining=Math.max(0,Math.floor(audio.sampleRate*maxSeconds)-frames);
        if(remaining){
          const copy=new Float32Array(samples.subarray(0,remaining));
          chunks.push(copy);frames+=copy.length;
          if(onPCM)onPCM(copy.slice(),audio.sampleRate);
        }
      };
      source.connect(processor);processor.connect(mute);mute.connect(audio.destination);state='recording';
      stream.getTracks().forEach(t=>t.addEventListener?.('ended',()=>{if(state==='recording'){void cancel();onInterrupted();}},{once:true}));
    } catch(error){if(token===generation){state='idle';await release();}throw error;}
  }
  async function stop() {
    if(state!=='recording')throw Error('not_recording');
    state='stopping';const rate=audio.sampleRate,saved=chunks;chunks=[];
    // Tracks stop before encoding/upload/ASR work.
    try {await release();return {blob:encodeWav(saved,rate),duration_s:frames/rate,sample_rate:rate};}
    finally {state='idle';}
  }
  async function cancel(){++generation;state='idle';chunks=[];await release();}
  return {start,stop,cancel,get state(){return state;}};
}
