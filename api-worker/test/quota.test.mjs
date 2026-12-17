import test from 'node:test';
import assert from 'node:assert/strict';
import worker, {wavSeconds,versionIsOlder} from '../src/index.js';

function wav(seconds=2) {
  const b=new ArrayBuffer(44+seconds*32000), v=new DataView(b);
  const tag=(p,s)=>[...s].forEach((c,i)=>v.setUint8(p+i,c.charCodeAt(0)));
  tag(0,'RIFF');v.setUint32(4,b.byteLength-8,true);tag(8,'WAVE');tag(12,'fmt ');
  v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);
  v.setUint32(24,16000,true);v.setUint32(28,32000,true);v.setUint16(32,2,true);
  v.setUint16(34,16,true);tag(36,'data');v.setUint32(40,b.byteLength-44,true);
  return b;
}
const env={SUPABASE_URL:'https://db.test',SUPABASE_ANON_KEY:'public',SUPABASE_SERVICE_ROLE_KEY:'secret',
  ROUTE_LIMITER:{limit:async()=>({success:true})}};
const context={waitUntil:p=>p.catch(()=>{})};
function req(path,body,type='application/json') {
  return new Request('https://api.test/v1/'+path,{method:'POST',headers:{Authorization:'Bearer session',
    'Content-Type':type,'Idempotency-Key':'one-action'},body:type==='application/json'?JSON.stringify(body):body});
}
async function run(request,allowance,extraEnv={},config=[]) {
  const original=globalThis.fetch, calls=[];
  globalThis.fetch=async(input,init={})=>{
    const u=new URL(input), p=u.pathname;
    calls.push({p,host:u.hostname,body:init.body});
    if(p==='/auth/v1/user') return Response.json({id:'11111111-2222-4333-8444-555555555555'});
    if(p==='/rest/v1/app_config') return Response.json(config);
    if(p==='/rest/v1/rpc/consume_usage_once') return Response.json(allowance);
    if(p==='/v1/listen') return Response.json({metadata:{duration:99},results:{channels:[{alternatives:[{transcript:'hello'}]}]}});
    if(p==='/rest/v1/request_log') return new Response(null,{status:201});
    if(p==='/v1/messages') return Response.json({content:[{type:'text',text:'ok'}]});
    if(p==='/api/v1/chat/completions') {
      if (extraEnv.mockOpenRouterResponse) return extraEnv.mockOpenRouterResponse;
      if (extraEnv.mockOpenRouterStatus) return new Response(null, {status:extraEnv.mockOpenRouterStatus});
      return Response.json({choices:[{message:{content:'{"version":1,"action":"no_change"}'},finish_reason:'stop'}]});
    }
    throw Error('unexpected '+p);
  };
  try {return {response:await worker.fetch(request,{...env,...extraEnv},context),calls};}
  finally {globalThis.fetch=original;}
}
test('valid PCM duration and forged WAV headers',()=>{
  assert.equal(wavSeconds(wav(2)),2);
  const forged=wav();new DataView(forged).setUint32(28,1,true);
  assert.equal(wavSeconds(forged),null);
  assert.equal(wavSeconds(new ArrayBuffer(44)),null);
  assert.equal(wavSeconds(wav(601)),null);
});
test('minimum version compares numeric components and handles invalid config safely',()=>{
  assert.equal(versionIsOlder('0.1.0','0.1.0'),false);
  assert.equal(versionIsOlder('0.1.0','1.0.0'),true);
  assert.equal(versionIsOlder('1.10.0','1.9.9'),false);
  assert.equal(versionIsOlder('invalid','1.0.0'),true);
  assert.equal(versionIsOlder('0.1.0',null),false);
});
test('audio is reserved in full before provider work',async()=>{
  const {response,calls}=await run(req('transcribe',wav(),'audio/wav'),{allowed:true});
  assert.equal(response.status,200);
  assert.equal((await response.json()).duration_seconds,2);
  const index=calls.findIndex(c=>c.p.includes('consume_usage_once'));
  assert.equal(JSON.parse(calls[index].body).p_amount,2);
  assert.equal(JSON.parse(calls[index].body).p_request_key,'/v1/transcribe:one-action');
  assert.ok(index<calls.findIndex(c=>c.p==='/v1/listen'));
  assert.equal(calls.filter(c=>c.p.includes('consume_usage_once')).length,1);
});
test('insufficient audio allowance calls no provider',async()=>{
  const {response,calls}=await run(req('transcribe',wav(),'audio/wav'),{allowed:false,used:9,limit:10});
  assert.equal(response.status,429);assert.ok(!calls.some(c=>c.p==='/v1/listen'));
});
test('duplicate delivery does not repeat paid provider work',async()=>{
  const {response,calls}=await run(req('transcribe',wav(),'audio/wav'),{allowed:true,duplicate:true});
  assert.equal(response.status,409);assert.ok(!calls.some(c=>c.p==='/v1/listen'));
});
test('router enforces monthly cap before provider work',async()=>{
  const {response,calls}=await run(req('route',{system:'route',messages:[{role:'user',content:'hello'}]}),{allowed:false,limit:500});
  assert.equal(response.status,429);
  assert.equal((await response.json()).counter,'route_calls');
  assert.ok(!calls.some(c=>c.p==='/v1/messages'));
});
test('malformed chat and forged audio fail before quota consumption',async()=>{
  for(const request of [req('chat',null),req('transcribe',new ArrayBuffer(44),'audio/wav')]) {
    const {response,calls}=await run(request,{allowed:true});
    assert.equal(response.status,400);assert.ok(!calls.some(c=>c.p.includes('consume_usage')));
  }
});
test('account deletion fails closed without billing coordination',async()=>{
  const request=new Request('https://api.test/v1/account',{method:'DELETE',headers:{Authorization:'Bearer session'}});
  const {response,calls}=await run(request,{allowed:true});
  assert.equal(response.status,503);
  assert.ok(!calls.some(c=>c.p.startsWith('/auth/v1/admin')));
});
test('account deletion forwards authenticated identity to billing without deleting directly',async()=>{
  let forwarded=false;
  const BILLING={fetch:async request=>{
    forwarded=true;assert.equal(request.method,'DELETE');
    assert.equal(request.headers.get('Authorization'),'Bearer session');
    return Response.json({deleted:true});
  }};
  const request=new Request('https://api.test/v1/account',{method:'DELETE',headers:{Authorization:'Bearer session'}});
  const {response,calls}=await run(request,{allowed:true},{BILLING});
  assert.equal(response.status,200);assert.equal(forwarded,true);
  assert.ok(!calls.some(c=>c.p.startsWith('/auth/v1/admin')));
});
test('outdated app receives a friendly update response before any paid work',async()=>{
  const {response,calls}=await run(req('chat',{mode:'ask',messages:[{role:'user',content:'hi'}]}),{allowed:true},{},
    [{key:'min_app_version',value:'0.2.0'}]);
  assert.equal(response.status,426);assert.deepEqual(await response.json(),{error:'update_required'});
  assert.ok(!calls.some(c=>c.p.includes('consume_usage')));
});
test('ledger maintenance deletes only old replay records, never usage counters',async()=>{
  const original=globalThis.fetch;let pending,called=false;
  globalThis.fetch=async(input,init)=>{
    const url=new URL(input);called=true;
    assert.equal(url.pathname,'/rest/v1/usage_requests');assert.equal(init.method,'DELETE');
    const cutoff=Date.parse(url.searchParams.get('created_at').slice(3));
    assert.ok(cutoff<Date.now()-59*86400000);assert.ok(cutoff>Date.now()-61*86400000);
    return new Response(null,{status:204});
  };
  try {await worker.scheduled({},env,{waitUntil:p=>pending=p});await pending;assert.equal(called,true);}
  finally {globalThis.fetch=original;}
});


const codingRequest = {
  mode: 'coding',
  system: 'Return an edit proposal.',
  messages: [{role:'user', content:'Review this sample.'}],
  max_tokens: 9999
};

test('coding reserves one deep task and sends a bounded request to the pinned OpenRouter model', async () => {
  const {response,calls} = await run(req('chat',codingRequest), {allowed:true});
  assert.equal(response.status,200);
  const metering = calls.findIndex(call => call.p.includes('consume_usage_once'));
  const provider = calls.findIndex(call => call.host === 'openrouter.ai');
  assert.ok(metering >= 0 && provider > metering);
  const usage = JSON.parse(calls[metering].body);
  assert.equal(usage.p_counter,'deep_tasks');
  assert.equal(usage.p_amount,1);
  assert.deepEqual(JSON.parse(calls[provider].body), {
    model:'anthropic/claude-sonnet-5.5',
    messages:[{role:'system',content:codingRequest.system}, ...codingRequest.messages],
    stream:false,
    max_tokens:600,
    provider:{data_collection:'deny'},
    reasoning:{effort:'low'}
  });
  assert.equal((await response.json()).content[0].text,'{"version":1,"action":"no_change"}');
});

test('coding rejects tools and respects quota before reaching OpenRouter', async () => {
  const invalid = await run(req('chat',{...codingRequest,tools:[]}), {allowed:true});
  assert.equal(invalid.response.status,400);
  assert.ok(!invalid.calls.some(call => call.p.includes('consume_usage_once')));
  const limited = await run(req('chat',codingRequest), {allowed:false,limit:0});
  assert.equal(limited.response.status,429);
  assert.ok(!limited.calls.some(call => call.host === 'openrouter.ai'));
});

test('coding does not start a fallback provider request on upstream failure', async () => {
  const {response,calls} = await run(req('chat',codingRequest), {allowed:true}, {mockOpenRouterStatus:503});
  assert.ok(response.status >= 500);
  assert.equal(calls.filter(call => call.host === 'openrouter.ai').length,1);
  assert.ok(!calls.some(call => call.p === '/v1/messages'));
});

const searchRequest = {
  mode: 'search',
  messages: [{role:'user', content:'Find primary sources for this topic.'}],
  stream: true
};
const answerDelta = {choices:[{delta:{content:'A source-backed answer.'},finish_reason:null}]};
const searchStop = {choices:[{delta:{},finish_reason:'stop'}]};
const citation = (url, title) => ({type:'url_citation',url_citation:{url,title,content:'Unneeded provider excerpt'}});

function providerStream(entries) {
  const eventData = entries.map(entry => `data: ${typeof entry === 'string' ? entry : JSON.stringify(entry)}\r\n\r\n`).join('');
  const bytes = new TextEncoder().encode(`: provider heartbeat\r\n\r\n${eventData}`);
  return new Response(new ReadableStream({
    start(controller) {
      for (let index = 0; index < bytes.length; index += 7) {
        controller.enqueue(bytes.slice(index, index + 7));
      }
      controller.close();
    }
  }), {headers:{'Content-Type':'text/event-stream'}});
}

async function searchEvents(entries, request = searchRequest) {
  const {response} = await run(req('chat',request),{allowed:true},{mockOpenRouterResponse:providerStream(entries)});
  assert.equal(response.status,200);
  return (await response.text()).split('\n')
    .filter(line => line.startsWith('data: '))
    .map(line => JSON.parse(line.slice(6)));
}

test('search preserves bounded provider citations across SSE chunks before the terminal events', async () => {
  const first = citation('https://sources.example/primary','Café research');
  const second = citation('https://sources.example/second','');
  const events = await searchEvents([
    answerDelta,
    {choices:[{delta:{annotations:[first, citation('http://unsafe.example/','Insecure'),
      citation('https://user:password@unsafe.example/','Userinfo')]}}]},
    {choices:[{message:{annotations:[first, second]}}]},
    searchStop,
    '[DONE]'
  ]);
  const deltas = events.filter(event => event.delta?.type === 'citations_delta');
  assert.deepEqual(deltas.map(event => event.delta.citation), [
    {type:'web_search_result_location',url:'https://sources.example/primary',title:'Café research'},
    {type:'web_search_result_location',url:'https://sources.example/second',title:'sources.example'}
  ]);
  assert.ok(deltas.every(event => event.index === events.find(event => event.delta?.type === 'text_delta').index));
  assert.equal(events.at(-2).delta.stop_reason,'end_turn');
  assert.equal(events.at(-1).type,'message_stop');
});

test('search never reports success when EOF arrives without a full provider terminator', async () => {
  for (const incomplete of [[answerDelta], [answerDelta, searchStop], [answerDelta, '[DONE]']]) {
    const events = await searchEvents(incomplete);
    assert.equal(events.at(-1).type,'error');
    assert.ok(events.every(event => event.type !== 'message_stop' && event.type !== 'message_delta'));
  }
});

test('search surfaces OpenRouter mid-stream errors and invalid JSON as errors', async () => {
  for (const error of [
    {error:{code:502,message:'provider details'},choices:[{delta:{},finish_reason:'error'}]},
    {choices:[{delta:{},finish_reason:'error'}]},
    '{"incomplete":'
  ]) {
    const events = await searchEvents([answerDelta, error, searchStop, '[DONE]']);
    assert.equal(events.at(-1).type,'error');
    assert.ok(!JSON.stringify(events).includes('provider details'));
    assert.ok(events.every(event => event.type !== 'message_stop'));
  }
});

test('search retains a length limit and ordinary chat retains its existing completion behavior', async () => {
  const limited = await searchEvents([answerDelta, {choices:[{delta:{},finish_reason:'length'}]}, '[DONE]']);
  assert.equal(limited.at(-2).delta.stop_reason,'max_tokens');
  const chat = await searchEvents([answerDelta], {...searchRequest, mode:'ask'});
  assert.equal(chat.at(-1).type,'message_stop');
});

test('nonstreaming search carries provider citations and rejects an error completion', async () => {
  const request = () => req('chat',{...searchRequest,stream:false});
  const annotation = citation('https://sources.example/primary','Primary source');
  const success = await run(request(),{allowed:true},{mockOpenRouterResponse:Response.json({
    choices:[{message:{content:'A source-backed answer.',annotations:[annotation]},finish_reason:'stop'}]
  })});
  assert.deepEqual((await success.response.json()).content[0], {
    type:'text',text:'A source-backed answer.',
    citations:[{type:'web_search_result_location',url:'https://sources.example/primary',title:'Primary source'}]
  });
  const failure = await run(request(),{allowed:true},{mockOpenRouterResponse:Response.json({
    choices:[{message:{content:'A fragment.'},finish_reason:'error'}]
  })});
  assert.equal(failure.response.status,502);
});
