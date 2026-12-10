const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const zlib = require('node:zlib');
const os = require('node:os');
const { spawnSync } = require('node:child_process');
const root = process.cwd();
const index = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
const parts = [0,1,2,3].map(i => fs.readFileSync(path.join(root, 'payload', 'part-' + i + '.txt'), 'utf8').trim());
const html = zlib.gunzipSync(Buffer.from(parts.join(''), 'base64')).toString('utf8');
if (!html.startsWith('<!doctype html>') || !html.includes('</html>')) throw new Error('Compressed planner payload failed integrity checks.');
const declaration = "let s=structuredClone(DEF),me=localStorage.getItem('tt-name')||'Katie',db=null,shared=false,writing=false,saveT;";
const mergeOld = "function merge(d){s={...structuredClone(DEF),...(d||{}),flights:{...DEF.flights,...(d?.flights||{})}};for(const p of N)s.flights[p]={...DEF.flights[p],...(s.flights[p]||{}),out:{...(s.flights[p]?.out||{})},back:{...(s.flights[p]?.back||{})}}}";
const persistOld = "function persist(){localStorage.setItem('tt-local',JSON.stringify(s));if(!shared)return;clearTimeout(saveT);saveT=setTimeout(async()=>{writing=true;const{error}=await db.from('trip_data').upsert({id:1,data:s,updated_at:new Date().toISOString()});writing=false;if(error)status('Sync error · saved locally',false);else status('Shared sync connected',true)},350)}";
const initOld = "async function init(){try{db=createClient(URL,KEY);const{data,error}=await db.from('trip_data').select('data').eq('id',1).maybeSingle();if(error)throw error;if(data?.data&&Object.keys(data.data).length)merge(data.data);else{const{error:e}=await db.from('trip_data').upsert({id:1,data:s});if(e)throw e}shared=true;";
for (const [name, anchor] of [['state declaration',declaration],['merge function',mergeOld],['legacy persist function',persistOld],['initialization function',initOld]]) {
  if (!html.includes(anchor)) throw new Error('Verified patch point missing: ' + name);
}
const outerScripts = [...index.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)].map(m => m[1]);
if (!outerScripts.length) throw new Error('No loader script found in index.html.');
for (const marker of ['together-together-tour-theme','Late Night Talking','ttAlbumCard','flightCards']) { if (!index.includes(marker)) throw new Error('Existing planner customization was lost: ' + marker); }
for (const source of outerScripts) new vm.Script(source, { filename: 'index.html loader' });
const innerScripts = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)].map(m => m[1]);
if (!innerScripts.length) throw new Error('No application script found in decompressed planner.');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'tt-module-'));
for (const [i, source] of innerScripts.entries()) {
  // Validate both the upstream module and the exact runtime-patched module.
  const file = path.join(temp, 'planner-' + i + '.mjs');
  fs.writeFileSync(file, source);
  let check = spawnSync(process.execPath, ['--check', file], { encoding: 'utf8' });
  if (check.status !== 0) throw new Error('Original planner module syntax failed: ' + (check.stderr || check.stdout));
  let patched = source;
  const stateNew = declaration.replace(';const $=', ';let lastSynced=structuredClone(DEF),syncQueue=Promise.resolve();const $=');
  if (!patched.includes(declaration) || !patched.includes(';const $=')) throw new Error('State patch anchor changed.');
  patched = patched.replace(declaration, stateNew);
  if (!patched.includes(mergeOld)) throw new Error('Merge patch anchor changed.');
  patched = patched.replace(mergeOld, mergeOld.slice(0, -1) + ';lastSynced=structuredClone(s)}');
  const persistNew = "function persist(){localStorage.setItem('tt-local',JSON.stringify(s));if(!shared||!db)return;clearTimeout(saveT);saveT=setTimeout(()=>{syncQueue=syncQueue.then(async()=>{writing=true;const cur=structuredClone(s),prev=structuredClone(lastSynced),maps=['dateVotes','stayVotes','lookVotes'];for(const key of maps){for(const person of N){if(JSON.stringify(cur[key]?.[person]??null)!==JSON.stringify(prev[key]?.[person]??null)){const value=cur[key]?.[person]??null;const{error}=await db.rpc('tt_set_person_value',{p_bucket:key,p_person:person,p_value:value});if(error)throw error;lastSynced[key]??={};lastSynced[key][person]=value}}}for(const key of ['days','stays','check','notes','lookNotes']){if(JSON.stringify(cur[key])!==JSON.stringify(prev[key])){const{error}=await db.rpc('tt_set_trip_value',{p_key:key,p_value:cur[key]});if(error)throw error;lastSynced[key]=structuredClone(cur[key])}}for(const person of N){if(JSON.stringify(cur.flights[person])!==JSON.stringify(prev.flights[person])){const{error}=await db.rpc('tt_update_traveler_flight',{p_person:person,p_flight:cur.flights[person]});if(error)throw error;lastSynced.flights[person]=structuredClone(cur.flights[person])}}status('Shared changes saved',true);writing=false}).catch(e=>{writing=false;console.warn('Atomic shared save failed',e);status('Local save only · apply the companion SQL migration',false)})},300)}";
  if (!patched.includes(persistOld)) throw new Error('Persist patch anchor changed.');
  patched = patched.replace(persistOld, persistNew);
  if (!patched.includes(initOld)) throw new Error('Init patch anchor changed.');
  patched = patched.replace(initOld, initOld.replace("else{const{error:e}=await db.from('trip_data').upsert({id:1,data:s});if(e)throw e}", "else throw new Error('Shared trip record is not initialized; no existing data was overwritten.');"));
  fs.writeFileSync(file, patched);
  check = spawnSync(process.execPath, ['--check', file], { encoding: 'utf8' });
  if (check.status !== 0) throw new Error('Runtime-patched planner module syntax failed: ' + (check.stderr || check.stdout));
}
const sql = fs.readFileSync(path.join(root, 'supabase/migrations/20261209_atomic_trip_updates.sql'), 'utf8');
for (const fn of ['tt_set_person_value','tt_set_trip_value','tt_update_traveler_flight','tt_add_moodboard_item','tt_remove_moodboard_item']) {
  if (!sql.includes('function public.' + fn + '(')) throw new Error('Missing SQL RPC: ' + fn);
}
if (!sql.includes('Wicker Park shopping crawl')) throw new Error('Activity vote allowlist missing.');
if (!sql.includes("'{flights}',case when jsonb_typeof(data->'flights')='object' then data->'flights' else '{}'::jsonb end")) throw new Error('Flight update must initialize the flights parent object before setting a traveler.');
if (!sql.includes("array['days','stays','check','notes','lookNotes']")) throw new Error('Generic planner RPC must be limited to legacy editable fields.');
if (sql.includes("array['days','stays','check','notes','lookNotes','activityPreferences','moodboardItems']")) throw new Error('Generic planner RPC must not bypass dedicated activity or moodboard validation.');
console.log('Planner payload integrity, loader syntax, original and runtime-patched app syntax, patch anchors, and RPC presence: PASS');
