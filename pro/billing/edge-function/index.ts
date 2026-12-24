// Deploy in the owner billing project only. Never expose credentials to the browser.
// Configure secrets: BILLING_CRON_SECRET, RESEND_API_KEY, BILLING_FROM (verified sender).
// No external email is sent until issuer settings are explicitly enabled.
const env = (key: string) => Deno.env.get(key) || "";
const json = (body: unknown, status=200) => new Response(JSON.stringify(body), {status,headers:{"content-type":"application/json"}});
const base = () => env("SUPABASE_URL").replace(/\/$/,"");
async function db(path: string, method="GET", body?: unknown) {
  const key=env("SUPABASE_SERVICE_ROLE_KEY");
  const response=await fetch(base()+"/rest/v1/"+path,{
    method, headers:{apikey:key,authorization:"Bearer "+key,"content-type":"application/json",Prefer:"return=representation"},
    ...(body===undefined?{}:{body:JSON.stringify(body)})
  });
  if(!response.ok) throw new Error("Database request failed: "+response.status);
  return response.status===204?null:response.json();
}
function same(a:string,b:string) {
  const x=new TextEncoder().encode(a),y=new TextEncoder().encode(b);
  let diff=x.length^y.length;
  for(let i=0;i<Math.max(x.length,y.length);i++)diff|=(x[i]||0)^(y[i]||0);
  return diff===0;
}
Deno.serve(async req=>{
  if(req.method!=="POST")return json({error:"Method not allowed"},405);
  const secret=env("BILLING_CRON_SECRET");
  if(secret.length<32||!same(req.headers.get("x-billing-secret")||"",secret))return json({error:"Unauthorized"},401);
  try{
    const cycle=await db("rpc/pt_billing_cycle","POST",{});
    if(!cycle.enabled)return json({cycle,sent:0});
    // Keep notifications queued if delivery credentials are missing.
    if(!env("RESEND_API_KEY")||!env("BILLING_FROM"))return json({cycle,sent:0,delivery:"Not configured"});
    const rows=await db("rpc/pt_claim_billing_email","POST",{p_limit:25});
    let sent=0,failed=0;
    for(const row of rows){
      try{
        const response=await fetch("https://api.resend.com/emails",{method:"POST",
          headers:{Authorization:"Bearer "+env("RESEND_API_KEY"),"Content-Type":"application/json","Idempotency-Key":"preptrack-"+row.id},
          body:JSON.stringify({from:env("BILLING_FROM"),to:[row.recipient],subject:row.subject,text:row.message}),
          signal:AbortSignal.timeout(15000)});
        if(!response.ok)throw new Error("Provider status "+response.status);
        const provider=await response.json();
        await db("pt_outbox?id=eq."+row.id+"&status=eq.Sending","PATCH",{status:"Sent",provider_id:provider.id||null,sent_at:new Date().toISOString(),lease_until:null,last_error:null});
        if(row.invoice_id)await db("pt_invoice_events","POST",{invoice_id:row.invoice_id,event:"Email accepted by provider"});
        sent++;
      }catch(err){
        // Provider idempotency keys have a finite retention window; stale uncertain sends
        // must be manually reconciled rather than blindly resent after 24 hours.
        const old=Date.now()-Date.parse(row.first_attempt_at||row.created_at)>23*60*60*1000;
        const final=row.attempts>=6||old;
        await db("pt_outbox?id=eq."+row.id+"&status=eq.Sending","PATCH",{
          status:final?"Failed":"Retry",last_error:String(err instanceof Error?err.message:err).slice(0,180),lease_until:null,
          next_attempt_at:new Date(Date.now()+Math.min(360,Math.pow(2,row.attempts)*10)*60000).toISOString()});
        failed++;
      }
    }
    return json({cycle,sent,failed});
  }catch(err){
    console.error("Billing job failed",err instanceof Error?err.message:"unknown");
    return json({error:"Billing job failed; inspect owner project logs"},500);
  }
});
