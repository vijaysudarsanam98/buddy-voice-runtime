import test from "node:test";
import assert from "node:assert/strict";
import { build } from "./server.ts";
test("closed schema, verified freshness and duplicate prevention",async()=>{
  let calls = 0;
  const app = build(":memory:",async()=>{
    calls++;
    return Response.json({current:{temperature_2m:25,time:Math.floor(Date.now()/1000)}});
  });
  try {
    const payload = {operation:"pune",turn:crypto.randomUUID()};
    const post = (body:object)=>app.inject({method:"POST",url:"/public",payload:body});
    assert.equal((await post({...payload,transcript:"private"})).statusCode,400);
    assert.equal((await post(payload)).json().costINR,0);
    assert.equal((await post(payload)).statusCode,409);
    assert.equal(calls,1);
  } finally { await app.close(); }
});

test("timeout consumes the pending reservation and never resubmits a turn", async()=>{
  const app = build(":memory:",async()=>{ throw Error("timeout") });
  const turn = crypto.randomUUID();
  try {
    for (const status of [502,409]) {
      const result = await app.inject({method:"POST",url:"/public",payload:{turn,operation:"delhi"}});
      assert.equal(result.statusCode,status);
    }
  } finally { await app.close(); }
});

test("stale weather is rejected",async()=>{
  const app = build(":memory:",async()=>Response.json({current:{time:1,temperature_2m:30}}));
  try {
    const response = await app.inject({method:"POST",url:"/public",payload:{turn:crypto.randomUUID(),operation:"pune"}});
    assert.equal(response.statusCode,502);
  } finally { await app.close(); }
});

test("unknown billing remains reserved across 99 failed reasoning operations",async()=>{
  const previous = process.env.SARVAM_API_KEY;
  process.env.SARVAM_API_KEY = "unit-test-only";
  let attempts = 0;
  const app = build(":memory:",async()=>{ attempts++; return new Response("",{status:503}) });
  try {
    for(let i=0;i<100;i++) {
      const r = await app.inject({method:"POST",url:"/public",payload:{turn:crypto.randomUUID(),operation:"solar"}});
      assert.equal(r.statusCode,i===99?429:502);
    }
    assert.equal(attempts,99);
  } finally {
    if(previous===undefined) delete process.env.SARVAM_API_KEY;
    else process.env.SARVAM_API_KEY = previous;
    await app.close();
  }
});

test("reported cached and uncached usage determines cost",async()=>{
  const previous = process.env.SARVAM_API_KEY;
  process.env.SARVAM_API_KEY = "unit-test-only";
  const app = build(":memory:",async()=>Response.json({
    choices:[{message:{content:"A public comparison."}}],
    usage:{prompt_tokens:30,completion_tokens:20,prompt_tokens_details:{cached_tokens:10}}
  }));
  try {
    const r = await app.inject({method:"POST",url:"/public",payload:{turn:crypto.randomUUID(),operation:"memory"}});
    assert.equal(r.json().costINR,0.0007025);
    assert.ok(Number.isFinite(r.json().latencyMs) && r.json().latencyMs >= 0);
    assert.deepEqual(r.json().usage,{input:30,cached:10,output:20});
  } finally {
    if(previous===undefined) delete process.env.SARVAM_API_KEY;
    else process.env.SARVAM_API_KEY = previous;
    await app.close();
  }
});

test("failed calls report elapsed time and distinguish free from unconfirmed charges",async()=>{
  const previous=process.env.SARVAM_API_KEY;
  process.env.SARVAM_API_KEY="unit-test-only";
  const app=build(":memory:",async()=>{throw Error("timeout")});
  try {
    for (const operation of ["pune","solar"]) {
      const turn=crypto.randomUUID();
      const response=await app.inject({method:"POST",url:"/public",payload:{turn,operation}});
      assert.equal(response.statusCode,502);
      const body=response.json();
      assert.equal(body.turn,turn);
      assert.ok(body.latencyMs>=0);
      assert.equal(body.costINR,operation==="pune" ? 0 : null);
    }
  } finally {
    if(previous===undefined) delete process.env.SARVAM_API_KEY;
    else process.env.SARVAM_API_KEY=previous;
    await app.close();
  }
});
