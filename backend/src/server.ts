import Fastify from "fastify";
import { z } from "zod";
import { DatabaseSync } from "node:sqlite";
import { pathToFileURL } from "node:url";

const cities = { chennai: [13.08,80.27], delhi: [28.61,77.21], pune: [18.52,73.86] } as const;
const topics = { solar: "solar and wind power", memory: "RAM and solid state storage" } as const;
const request = z.strictObject({
  turn: z.uuid(),
  operation: z.enum(["chennai","delhi","pune","solar","memory"])
});
const usage = z.object({
  prompt_tokens:z.number().int().nonnegative(),
  completion_tokens:z.number().int().nonnegative(),
  prompt_tokens_details:z.object({cached_tokens:z.number().int().nonnegative()}).optional()
});
export function build(file:string, transport:typeof fetch = fetch) {
  const app = Fastify({ logger:false, bodyLimit:512 });
  const db = new DatabaseSync(file);
  db.exec("CREATE TABLE IF NOT EXISTS ledger(turn TEXT PRIMARY KEY, model TEXT, reserved INTEGER, actual INTEGER, input INTEGER, cached INTEGER, output INTEGER)");
  const columns = db.prepare("PRAGMA table_info(ledger)").all().map(row=>row.name);
  if (!columns.includes("latency_ms")) db.exec("ALTER TABLE ledger ADD COLUMN latency_ms REAL");
  if (!columns.includes("status")) db.exec("ALTER TABLE ledger ADD COLUMN status TEXT");
  app.addHook("onClose",async()=>db.close());
  app.get("/health",async()=>({ok:true}));
  app.post("/public",async(req, reply)=>{
    const valid = request.safeParse(req.body);
    if (!valid.success) return reply.code(400).send({error:"Invalid public operation"});
    const {turn,operation} = valid.data;
    if (db.prepare("SELECT turn FROM ledger WHERE turn=?").get(turn)) return reply.code(409).send({error:"Duplicate turn"});
    const weather = operation in cities;
    if (!weather && !process.env.SARVAM_API_KEY) return reply.code(503).send({error:"Provider unavailable"});
    const reserved = weather ? 0 : 10000; // micro-rupees, fixed public prompt and 128 output tokens
    const spent = Number(db.prepare("SELECT COALESCE(SUM(COALESCE(actual,reserved)),0) AS n FROM ledger").get()?.n);
    if (spent+reserved >= 1000000) return reply.code(429).send({error:"Budget reached"});
    db.prepare("INSERT INTO ledger(turn,model,reserved) VALUES(?,?,?)").run(turn,weather?"open-meteo":"sarvam-105b",reserved);
    const started = performance.now();
    const finish = (status:string) => {
      const latencyMs = performance.now()-started;
      db.prepare("UPDATE ledger SET latency_ms=?, status=? WHERE turn=?").run(latencyMs,status,turn);
      return latencyMs;
    };
    let tokens: {input:number,cached:number,output:number}|undefined;
    try {
      const signal = AbortSignal.timeout(8000);
      let text:string, source:string, actual:number;
      if (weather) {
        const [lat,lon] = cities[operation as keyof typeof cities];
        const url = new URL("https://api.open-meteo.com/v1/forecast");
        url.search = new URLSearchParams({latitude:String(lat),longitude:String(lon),current:"temperature_2m",timeformat:"unixtime"}).toString();
        const res = await transport(url,{signal,redirect:"error"});
        if (!res.ok) throw Error();
        const {current} = z.object({current:z.object({temperature_2m:z.number().min(-90).max(65),time:z.number()})}).parse(await res.json());
        if (Math.abs(Date.now()/1000-current.time)>3600) throw Error();
        text = operation + " is " + current.temperature_2m + " degrees Celsius.";
        source = "Open-Meteo · " + new Date(current.time*1000).toISOString();
        actual = 0;
      } else {
        const res = await transport("https://api.sarvam.ai/v2/chat/completions",{
          method:"POST",signal,redirect:"error",headers:{"Content-Type":"application/json","api-subscription-key":process.env.SARVAM_API_KEY!},
          body:JSON.stringify({model:"sarvam-105b",messages:[{role:"user",content:"Briefly compare "+topics[operation as keyof typeof topics]+"."}],max_tokens:128,reasoning_effort:null})
        });
        if (!res.ok) throw Error();
        const result = z.object({usage,choices:z.array(z.object({message:z.object({content:z.string()})})).nonempty()}).parse(await res.json());
        const u = result.usage, cached = u.prompt_tokens_details?.cached_tokens ?? 0;
        if (cached>u.prompt_tokens) throw Error();
        tokens = {input:u.prompt_tokens,cached,output:u.completion_tokens};
        actual = 10*(u.prompt_tokens-cached)+0.25*cached+25*u.completion_tokens;
        db.prepare("UPDATE ledger SET input=?,cached=?,output=?,actual=? WHERE turn=?").run(u.prompt_tokens,cached,u.completion_tokens,actual,turn);
        text = result.choices[0].message.content.trim();
        if (!text) throw Error();
        source = "Sarvam 105B";
      }
      db.prepare("UPDATE ledger SET actual=? WHERE turn=?").run(actual,turn);
      return {turn,text,source,costINR:actual/1000000,usage:tokens,latencyMs:finish("complete")};
    } catch {
      if (weather) db.prepare("UPDATE ledger SET actual=0 WHERE turn=?").run(turn);
      const billed = db.prepare("SELECT actual FROM ledger WHERE turn=?").get(turn)?.actual;
      return reply.code(502).send({error:"Public result unavailable",turn,latencyMs:finish("failed"),
        usage:tokens,costINR:typeof billed === "number" ? billed/1000000 : null});
    }
  });
  return app;
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await build(process.env.LEDGER_PATH ?? "billing.sqlite").listen({host:"127.0.0.1",port:8787});
}
