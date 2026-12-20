import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {setTimeout as delay} from 'node:timers/promises';

const port = process.env.PORT || '18080';
const child = spawn(process.execPath, ['server.mjs'], {cwd:new URL('.', import.meta.url), env:{...process.env, PORT:port},stdio:'inherit'});
const url = 'http://127.0.0.1:'+port;
try {
  let response;
  for(let i=0;i<50 && child.exitCode===null;i++) {
    try { response=await fetch(url+'/health'); break; }
    catch { await delay(100); }
  }
  assert.equal(child.exitCode,null);
  assert.equal(response?.status,200);
  assert.deepEqual(await response.json(),{status:'ok'});
  assert.equal((await (await fetch(url)).json()).service,'CloudWalker');
  assert.equal((await fetch(url+'/missing')).status,404);
  assert.equal((await fetch(url,{method:'POST'})).status,405);
} finally {
  child.kill();
}
