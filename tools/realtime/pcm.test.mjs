import test from 'node:test';
import assert from 'node:assert/strict';
import {createMicrophoneCapture} from '../../frontend/web/features/asr/capture.js';

test('PCM arrives before stop and consumers cannot alter saved samples', async () => {
  const processor={connect(){},disconnect(){}};
  class AudioContext {
    sampleRate=48000;
    resume(){}
    createMediaStreamSource(){return {connect(){},disconnect(){}};}
    createScriptProcessor(){return processor;}
    createGain(){return {gain:{},connect(){},disconnect(){}};}
    close(){}
  }
  const observed=[];
  const capture=createMicrophoneCapture({AudioContext,
    mediaDevices:{getUserMedia:async()=>({getTracks:()=>[]})},
    onPCM(chunk,hz){observed.push([chunk[0],hz]);chunk[0]=0;}});
  await capture.start();
  processor.onaudioprocess({inputBuffer:{getChannelData:()=>new Float32Array([.5])}});
  assert.deepEqual(observed,[[.5,48000]]);
  const {blob}=await capture.stop();
  assert.equal(new DataView(await blob.arrayBuffer()).getInt16(44,true),16383);
  assert.equal(processor.onaudioprocess,null);
});
